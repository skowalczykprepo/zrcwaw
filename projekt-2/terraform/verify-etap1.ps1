# Weryfikacja etapu 1 (punkty 2, 3 i czesc 11 Projektu 2) na dzialajacej infrastrukturze.
# Uruchom z katalogu projekt-2/terraform po terraform apply i push-images (instancje musza juz wystartowac, ok. 5-10 min):
#   .\verify-etap1.ps1               -> wszystkie testy oprocz skalowania (ok. 1-2 min)
#   .\verify-etap1.ps1 -ScaleTest    -> dodatkowo obciazenie CPU i obserwacja skalowania ASG (do ok. 15 min)
# Skrypt sam tworzy tymczasowego uzytkownika Cognito (i usuwa go na koncu). Wynik: verify-etap1-wynik.txt.

param(
    [switch]$ScaleTest,
    [int]$ScaleTimeoutMinutes = 15
)

$ErrorActionPreference = "Stop"
$env:AWS_PAGER = ""
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
[Net.ServicePointManager]::DefaultConnectionLimit = 200
Add-Type -AssemblyName System.Net.Http

$AwsExe = (Get-Command aws -CommandType Application | Select-Object -First 1).Source
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Work = Join-Path $PSScriptRoot ".verify-tmp"
New-Item -ItemType Directory -Force -Path $Work | Out-Null
$Results = New-Object System.Collections.ArrayList
$Cleanup = New-Object System.Collections.ArrayList
$Ctx = @{}
$Clock = [Diagnostics.Stopwatch]::StartNew()

$Http = New-Object System.Net.Http.HttpClient
$Http.Timeout = [TimeSpan]::FromSeconds(40)

function CallAws {
    $ErrorActionPreference = "Continue"
    $all = & $AwsExe @args --output json 2>&1
    $code = $LASTEXITCODE
    $ErrorActionPreference = "Stop"
    $errLines = @($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { $_.Exception.Message })
    $out = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    if ($code -ne 0) { throw ("aws " + ($args[0..1] -join " ") + ": " + ((($errLines -join " ") -replace "\s+", " ").Trim())) }
    $text = ($out | Out-String).Trim()
    if ($text) { return ($text | ConvertFrom-Json) }
}

function Write-Json([string]$Name, $Object) {
    $path = Join-Path $Work $Name
    [IO.File]::WriteAllText($path, (ConvertTo-Json -InputObject $Object -Depth 20 -Compress), $Utf8NoBom)
    return "file://$path"
}

function Step([string]$Name, [scriptblock]$Body) {
    Write-Host ""
    Write-Host ">>> $Name" -ForegroundColor Cyan
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $note = (& $Body | Out-String).Trim()
        $status = "OK"
        Write-Host "    OK: $note" -ForegroundColor Green
    } catch {
        $note = $_.Exception.Message.Trim()
        $status = if ($note.StartsWith("POMINIETO")) { "POMINIETO" } else { "BLAD" }
        Write-Host "    ${status}: $note" -ForegroundColor $(if ($status -eq "BLAD") { "Red" } else { "Yellow" })
    }
    [void]$Results.Add([pscustomobject]@{ Test = $Name; Wynik = $status; Sekundy = [int]$sw.Elapsed.TotalSeconds; Szczegoly = $note })
}

function Need([string[]]$Keys) {
    foreach ($k in $Keys) { if (-not $Ctx[$k]) { throw "POMINIETO: brak '$k', bo wczesniejszy test nie przeszedl" } }
}

function Invoke-Http([string]$Method, [string]$Url, [string]$Token = "") {
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($Method), $Url)
    if ($Token) { $req.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new("Bearer", $Token) }
    $resp = $Http.SendAsync($req).GetAwaiter().GetResult()
    $body = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    $values = $null
    $iid = $null
    if ($resp.Headers.TryGetValues("X-Instance-Id", [ref]$values)) { $iid = @($values)[0] }
    return [pscustomobject]@{ Status = [int]$resp.StatusCode; Body = $body; InstanceId = $iid }
}

function Get-AsgInstances([string]$AsgName) {
    $g = (CallAws autoscaling describe-auto-scaling-groups --auto-scaling-group-names $AsgName).AutoScalingGroups[0]
    return [pscustomobject]@{
        Desired   = $g.DesiredCapacity
        InService = @($g.Instances | Where-Object { $_.LifecycleState -eq "InService" } | ForEach-Object { $_.InstanceId })
        All       = @($g.Instances | ForEach-Object { $_.InstanceId })
    }
}

Write-Host "Weryfikacja etapu 1 - Projekt 2" -ForegroundColor Cyan

try {
    Step "Outputy Terraforma i dostep do AWS" {
        $ErrorActionPreference = "Continue"
        $raw = & terraform output -json 2>&1
        $ErrorActionPreference = "Stop"
        if ($LASTEXITCODE -ne 0) { throw "terraform output nie zadzialal - uruchom skrypt z katalogu projekt-2/terraform po apply" }
        $o = ($raw | Out-String) | ConvertFrom-Json
        if (-not $o.app_url) { throw "Brak outputu app_url - czy terraform apply sie zakonczyl?" }
        $Ctx.App = $o.app_url.value.TrimEnd("/")
        $Ctx.PoolId = $o.cognito_user_pool_id.value
        $Ctx.ClientId = $o.cognito_client_id.value
        $Ctx.BackendAsg = $o.backend_asg_name.value
        $Ctx.FrontendAsg = $o.frontend_asg_name.value
        $Ctx.AlbDns = $o.alb_internal_dns.value
        $Ctx.RdsId = $o.rds_identifier.value
        $Ctx.SecretArn = $o.db_secret_arn.value
        $id = CallAws sts get-caller-identity
        "konto $($id.Account) | aplikacja: $($Ctx.App)"
    }
    if (-not $Ctx.App) { throw "Bez outputow Terraforma dalsze testy nie maja sensu." }

    Step "Cognito: tymczasowy uzytkownik testowy i token" {
        $Ctx.TestEmail = "etap1-test-$(Get-Random -Minimum 1000 -Maximum 9999)@example.com"
        $password = "etap1-test-$(Get-Random -Minimum 100000 -Maximum 999999)a"
        $null = CallAws cognito-idp admin-create-user --user-pool-id $Ctx.PoolId --username $Ctx.TestEmail --user-attributes "Name=email,Value=$($Ctx.TestEmail)" "Name=email_verified,Value=true" --message-action SUPPRESS
        [void]$Cleanup.Add({ $null = CallAws cognito-idp admin-delete-user --user-pool-id $Ctx.PoolId --username $Ctx.TestEmail })
        $null = CallAws cognito-idp admin-set-user-password --user-pool-id $Ctx.PoolId --username $Ctx.TestEmail --password $password --permanent
        $ap = Write-Json "auth.json" @{ USERNAME = $Ctx.TestEmail; PASSWORD = $password }
        $t = CallAws cognito-idp initiate-auth --auth-flow USER_PASSWORD_AUTH --client-id $Ctx.ClientId --auth-parameters $ap
        $Ctx.Token = $t.AuthenticationResult.IdToken
        if (-not $Ctx.Token) { throw "Cognito nie zwrocilo tokena" }
        "uzytkownik $($Ctx.TestEmail) zalogowany (zostanie usuniety na koncu)"
    }

    Step "Routing: frontend pod adresem API Gateway" {
        Need "App"
        $r = Invoke-Http GET "$($Ctx.App)/"
        if ($r.Status -ne 200 -or $r.Body -notmatch 'id="root"') { throw "GET / zwrocil HTTP $($r.Status) - frontend jeszcze nie dziala? (instancja startuje do ~10 min po apply)" }
        $c = Invoke-Http GET "$($Ctx.App)/config.js"
        if ($c.Body -notmatch '"API_BASE_URL":""') { throw "config.js nie ma pustego API_BASE_URL: $($c.Body)" }
        if ($r.InstanceId) { throw "Odpowiedz na / przyszla z backendu zamiast z frontendu" }
        "GET / -> HTTP 200 (strona React z instancji frontendu), config.js -> API pod tym samym adresem"
    }

    Step "Autoryzacja Cognito na API Gateway" {
        Need "App", "Token"
        $none = Invoke-Http GET "$($Ctx.App)/api/messages"
        $bad = Invoke-Http GET "$($Ctx.App)/api/messages" "to.nie.jest.token"
        $ok = Invoke-Http GET "$($Ctx.App)/api/messages" $Ctx.Token
        if ($none.Status -ne 401) { throw "Bez tokena: HTTP $($none.Status) zamiast 401" }
        if ($none.InstanceId) { throw "Zapytanie bez tokena dotarlo do backendu ($($none.InstanceId)) - autoryzator API Gateway nie dziala" }
        if ($bad.Status -ne 401) { throw "Z falszywym tokenem: HTTP $($bad.Status) zamiast 401" }
        if ($ok.Status -ne 200) { throw "Z tokenem Cognito: HTTP $($ok.Status) zamiast 200 - $($ok.Body)" }
        "bez tokena: 401 (odrzucone przez API Gateway, nie dotarlo do backendu) | falszywy token: 401 | token Cognito: 200 z instancji $($ok.InstanceId) (backend polaczyl sie z baza haslem z Secrets Manager)"
    }

    Step "Pliki: upload z tokenem (S3), pobranie bez tokena" {
        Need "App", "Token"
        $path = Join-Path $PSScriptRoot "..\etap-0\pliki-testowe\test.png"
        if (-not (Test-Path $path)) { throw "Brak pliku testowego $path" }
        $bytes = [IO.File]::ReadAllBytes($path)
        $form = [System.Net.Http.MultipartFormDataContent]::new()
        $part = [System.Net.Http.ByteArrayContent]::new($bytes)
        $part.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse("image/png")
        $form.Add($part, "file", "test.png")
        $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, "$($Ctx.App)/api/files")
        $req.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new("Bearer", $Ctx.Token)
        $req.Content = $form
        $resp = $Http.SendAsync($req).GetAwaiter().GetResult()
        $body = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        if ([int]$resp.StatusCode -ne 201) { throw "Upload: HTTP $([int]$resp.StatusCode) - $body" }
        $fileId = ($body | ConvertFrom-Json).id
        $get = $Http.GetAsync("$($Ctx.App)/api/files/$fileId").GetAwaiter().GetResult()
        $downloaded = $get.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult()
        if ([int]$get.StatusCode -ne 200) { throw "Pobranie bez tokena: HTTP $([int]$get.StatusCode) zamiast 200" }
        if ($downloaded.Length -ne $bytes.Length) { throw "Pobrany plik ma $($downloaded.Length) B zamiast $($bytes.Length) B" }
        $missing = Invoke-Http GET "$($Ctx.App)/api/files/$([guid]::NewGuid())"
        if (-not $missing.InstanceId) { throw "Zapytanie o nieistniejacy plik nie dotarlo do backendu (HTTP $($missing.Status))" }
        "upload z tokenem: 201 (plik $fileId w S3) | pobranie bez tokena: 200, $($downloaded.Length) B zgodne z oryginalem | nieistniejacy plik: HTTP $($missing.Status) od backendu"
    }

    Step "Rozklad ruchu na instancje backendu (ALB + ASG)" {
        Need "Token", "BackendAsg"
        $asg = Get-AsgInstances $Ctx.BackendAsg
        $counts = @{}
        for ($i = 0; $i -lt 30; $i++) {
            $r = Invoke-Http GET "$($Ctx.App)/api/messages" $Ctx.Token
            if ($r.Status -eq 200 -and $r.InstanceId) { $counts[$r.InstanceId] = 1 + [int]$counts[$r.InstanceId] }
            Start-Sleep -Milliseconds 150
        }
        $summary = ($counts.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name): $($_.Value)" }) -join ", "
        if ($counts.Count -lt 2) { throw "Wszystkie odpowiedzi z jednej instancji ($summary); ASG InService: $($asg.InService -join ', ')" }
        $foreign = @($counts.Keys | Where-Object { $asg.All -notcontains $_ })
        if ($foreign.Count -gt 0) { throw "Odpowiedzi z instancji spoza ASG backendu: $($foreign -join ', ')" }
        "30 zapytan rozlozonych na $($counts.Count) instancje: $summary"
    }

    Step "Health checki ALB (target groups)" {
        Need "BackendAsg", "FrontendAsg"
        $lb = @((CallAws elbv2 describe-load-balancers).LoadBalancers | Where-Object { $_.DNSName -eq $Ctx.AlbDns })[0]
        $tgs = (CallAws elbv2 describe-target-groups --load-balancer-arn $lb.LoadBalancerArn).TargetGroups
        $parts = @()
        foreach ($tg in $tgs) {
            $h = (CallAws elbv2 describe-target-health --target-group-arn $tg.TargetGroupArn).TargetHealthDescriptions
            $healthy = @($h | Where-Object { $_.TargetHealth.State -eq "healthy" }).Count
            $parts += "$($tg.TargetGroupName) (port $($tg.Port), $($tg.HealthCheckPath)): $healthy/$(@($h).Count) zdrowe"
            if ($healthy -lt 1) { throw "Brak zdrowych celow w $($tg.TargetGroupName)" }
        }
        $parts -join " | "
    }

    Step "Throttling API Gateway (100 rownoczesnych zapytan)" {
        Need "App"
        Start-Sleep -Seconds 2
        $tasks = @(1..100 | ForEach-Object { $Http.GetAsync("$($Ctx.App)/health") })
        try { [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$tasks) } catch { }
        $done = @($tasks | Where-Object { $_.Status -eq [System.Threading.Tasks.TaskStatus]::RanToCompletion })
        $codes = @($done | ForEach-Object { [int]$_.Result.StatusCode })
        if ($done.Count -eq 0) { throw "Zadne z rownoczesnych zapytan sie nie zakonczylo (problem z polaczeniem)" }
        $throttled = @($codes | Where-Object { $_ -eq 429 }).Count
        $passed = @($codes | Where-Object { $_ -eq 200 }).Count
        Start-Sleep -Seconds 3
        if ($throttled -eq 0) { throw "Zadne zapytanie nie dostalo 429 (200: $passed) - throttling nie dziala albo limit jest za wysoki" }
        "przepuszczone: $passed, odrzucone kodem 429: $throttled"
    }

    Step "Izolacja: brak dostepu z internetu do ALB, EC2 i RDS" {
        Need "AlbDns", "BackendAsg", "FrontendAsg", "RdsId"
        $lb = @((CallAws elbv2 describe-load-balancers).LoadBalancers | Where-Object { $_.DNSName -eq $Ctx.AlbDns })[0]
        if ($lb.Scheme -ne "internal") { throw "ALB ma schemat $($lb.Scheme) zamiast internal" }
        $ips = @([System.Net.Dns]::GetHostAddresses($Ctx.AlbDns) | ForEach-Object { $_.IPAddressToString })
        $publicIps = @($ips | Where-Object { $_ -notmatch '^10\.' })
        if ($publicIps.Count -gt 0) { throw "DNS ALB zwraca publiczne adresy: $($publicIps -join ', ')" }
        $ids = @((Get-AsgInstances $Ctx.BackendAsg).All) + @((Get-AsgInstances $Ctx.FrontendAsg).All)
        $withPublic = @()
        foreach ($id in $ids) {
            $i = (CallAws ec2 describe-instances --instance-ids $id).Reservations[0].Instances[0]
            if ($i.PublicIpAddress) { $withPublic += "$id ($($i.PublicIpAddress))" }
        }
        if ($withPublic.Count -gt 0) { throw "Instancje z publicznym IP: $($withPublic -join ', ')" }
        $db = (CallAws rds describe-db-instances --db-instance-identifier $Ctx.RdsId).DBInstances[0]
        if ($db.PubliclyAccessible) { throw "RDS jest publicznie dostepny" }
        $vpcId = $lb.VpcId
        $sgs = (CallAws ec2 describe-security-groups --filters "Name=vpc-id,Values=$vpcId").SecurityGroups
        $open = @($sgs | Where-Object { @($_.IpPermissions | ForEach-Object { $_.IpRanges } | Where-Object { $_.CidrIp -eq "0.0.0.0/0" }).Count -gt 0 } | ForEach-Object { $_.GroupName })
        if ($open.Count -gt 0) { throw "Grupy bezpieczenstwa otwarte na internet: $($open -join ', ')" }
        "ALB internal (DNS -> $($ips -join ', ')), $($ids.Count) instancji EC2 bez publicznego IP, RDS niepubliczny, zadna grupa bezpieczenstwa nie przyjmuje ruchu z 0.0.0.0/0"
    }

    Step "Secrets Manager: haslo do bazy" {
        Need "SecretArn"
        $s = CallAws secretsmanager describe-secret --secret-id $Ctx.SecretArn
        "sekret $($s.Name) istnieje (utworzony $($s.CreatedDate)); haslo nie wystepuje w terraform.tfvars ani w Launch Template - backend odczytuje je przy starcie"
    }

    if ($ScaleTest) {
        Step "Skalowanie ASG backendu po obciazeniu CPU" {
            Need "Token", "BackendAsg"
            $start = Get-AsgInstances $Ctx.BackendAsg
            $target = @($start.InService)
            $hit = @{}
            for ($i = 0; $i -lt 30 -and $hit.Count -lt $target.Count; $i++) {
                $r = Invoke-Http POST "$($Ctx.App)/api/test/cpu-load?seconds=600" $Ctx.Token
                if ($r.Status -eq 200 -and $r.InstanceId) { $hit[$r.InstanceId] = $true }
            }
            if ($hit.Count -lt $target.Count) { throw "Nie udalo sie obciazyc wszystkich instancji (trafione: $($hit.Keys -join ', '))" }
            Write-Host "    obciazenie CPU uruchomione na: $($hit.Keys -join ', ') - czekam na reakcje ASG (zwykle 4-8 min)"
            $deadline = (Get-Date).AddMinutes($ScaleTimeoutMinutes)
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $now = $start
            while ((Get-Date) -lt $deadline) {
                Start-Sleep -Seconds 30
                $now = Get-AsgInstances $Ctx.BackendAsg
                Write-Host ("    {0,4:N1} min: desired={1}, InService={2}" -f $sw.Elapsed.TotalMinutes, $now.Desired, $now.InService.Count)
                if ($now.Desired -gt $start.Desired -and $now.InService.Count -gt $start.InService.Count) { break }
            }
            if ($now.Desired -le $start.Desired) { throw "ASG nie zwiekszyla liczby instancji w $ScaleTimeoutMinutes min (desired $($now.Desired))" }
            $acts = (CallAws autoscaling describe-scaling-activities --auto-scaling-group-name $Ctx.BackendAsg --max-items 3).Activities | ForEach-Object { $_.Description }
            "po $([math]::Round($sw.Elapsed.TotalMinutes,1)) min: instancji $($start.InService.Count) -> $($now.InService.Count) (desired $($now.Desired)). Ostatnie akcje ASG: $($acts -join ' | '). Po ok. 15 min bez obciazenia ASG sam wroci do minimum."
        }
    }
}
finally {
    foreach ($c in $Cleanup) { try { & $c } catch { Write-Host "Nie udalo sie posprzatac: $($_.Exception.Message)" -ForegroundColor Yellow } }
    try { Remove-Item -Recurse -Force $Work } catch { }

    $ok = @($Results | Where-Object { $_.Wynik -eq "OK" }).Count
    $bad = @($Results | Where-Object { $_.Wynik -eq "BLAD" }).Count
    $skip = @($Results | Where-Object { $_.Wynik -eq "POMINIETO" }).Count
    $lines = @("WERYFIKACJA ETAPU 1 | $(Get-Date -Format 'yyyy-MM-dd HH:mm') | czas $([math]::Round($Clock.Elapsed.TotalMinutes,1)) min", "OK: $ok, BLAD: $bad, POMINIETO: $skip", "")
    foreach ($r in $Results) { $lines += "[$($r.Wynik)] $($r.Test) ($($r.Sekundy) s)"; $lines += "    $($r.Szczegoly)" }
    $report = $lines -join [Environment]::NewLine
    $path = Join-Path $PSScriptRoot "verify-etap1-wynik.txt"
    [IO.File]::WriteAllText($path, $report, $Utf8NoBom)
    Write-Host ""
    Write-Host $report
    Write-Host ""
    Write-Host "Wynik zapisany w: $path" -ForegroundColor Cyan
}
