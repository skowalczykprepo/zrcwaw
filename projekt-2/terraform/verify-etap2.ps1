# Weryfikacja etapu 2 (punkt 4, punkt 8 - DynamoDB, punkt 11 - KMS) na dzialajacej infrastrukturze.
# Uruchom z katalogu projekt-2/terraform po terraform apply i push-images (instancje musza juz dzialac):
#   .\verify-etap2.ps1
# Skrypt tworzy dwoch tymczasowych uzytkownikow Cognito (usuwa ich na koncu) i wysyla przez aplikacje
# 4 pliki testowe z etap-0/pliki-testowe (zostaja w buckecie - przydadza sie w kolejnych etapach).
# Wynik: verify-etap2-wynik.txt

$ErrorActionPreference = "Stop"
$env:AWS_PAGER = ""
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.Net.Http

$AwsExe = (Get-Command aws -CommandType Application | Select-Object -First 1).Source
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Work = Join-Path $PSScriptRoot ".verify-tmp"
New-Item -ItemType Directory -Force -Path $Work | Out-Null
$TestFiles = Join-Path $PSScriptRoot "..\etap-0\pliki-testowe"
$Results = New-Object System.Collections.ArrayList
$Cleanup = New-Object System.Collections.ArrayList
$Ctx = @{}
$Clock = [Diagnostics.Stopwatch]::StartNew()

$Http = New-Object System.Net.Http.HttpClient
$Http.Timeout = [TimeSpan]::FromSeconds(60)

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

function Send-Http([string]$Method, [string]$Url, [string]$Token = "", $Content = $null) {
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::new($Method), $Url)
    if ($Token) { $req.Headers.Authorization = [System.Net.Http.Headers.AuthenticationHeaderValue]::new("Bearer", $Token) }
    if ($Content) { $req.Content = $Content }
    $resp = $Http.SendAsync($req).GetAwaiter().GetResult()
    $body = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    return [pscustomobject]@{ Status = [int]$resp.StatusCode; Body = $body }
}

function Send-File([string]$Token, [string]$FileName, [byte[]]$Bytes) {
    $form = [System.Net.Http.MultipartFormDataContent]::new()
    $part = [System.Net.Http.ByteArrayContent]::new($Bytes)
    $part.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse("application/octet-stream")
    $form.Add($part, "file", $FileName)
    return Send-Http POST "$($Ctx.App)/api/documents" $Token $form
}

function New-TestUser([string]$Label) {
    $email = "etap2-$Label-$(Get-Random -Minimum 1000 -Maximum 9999)@example.com"
    $password = "etap2-test-$(Get-Random -Minimum 100000 -Maximum 999999)a"
    $null = CallAws cognito-idp admin-create-user --user-pool-id $Ctx.PoolId --username $email --user-attributes "Name=email,Value=$email" "Name=email_verified,Value=true" --message-action SUPPRESS
    [void]$Cleanup.Add($email)
    $null = CallAws cognito-idp admin-set-user-password --user-pool-id $Ctx.PoolId --username $email --password $password --permanent
    $ap = Write-Json "auth.json" @{ USERNAME = $email; PASSWORD = $password }
    $t = CallAws cognito-idp initiate-auth --auth-flow USER_PASSWORD_AUTH --client-id $Ctx.ClientId --auth-parameters $ap
    $token = $t.AuthenticationResult.IdToken
    $payload = $token.Split(".")[1].Replace("-", "+").Replace("_", "/")
    while ($payload.Length % 4) { $payload += "=" }
    $sub = ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json).sub
    return [pscustomobject]@{ Email = $email; Token = $token; Sub = $sub }
}

Write-Host "Weryfikacja etapu 2 - Projekt 2" -ForegroundColor Cyan

try {
    Step "Outputy Terraforma i dostep do AWS" {
        $ErrorActionPreference = "Continue"
        $raw = & terraform output -json 2>&1
        $ErrorActionPreference = "Stop"
        if ($LASTEXITCODE -ne 0) { throw "terraform output nie zadzialal - uruchom skrypt z katalogu projekt-2/terraform po apply" }
        $o = ($raw | Out-String) | ConvertFrom-Json
        if (-not $o.input_bucket) { throw "Brak outputu input_bucket - czy apply etapu 2 sie zakonczyl?" }
        $Ctx.App = $o.app_url.value.TrimEnd("/")
        $Ctx.PoolId = $o.cognito_user_pool_id.value
        $Ctx.ClientId = $o.cognito_client_id.value
        $Ctx.Input = $o.input_bucket.value
        $Ctx.Output = $o.results_bucket.value
        $Ctx.Table = $o.files_table.value
        $Ctx.KmsArn = $o.kms_key_arn.value
        "aplikacja $($Ctx.App) | buckety $($Ctx.Input), $($Ctx.Output) | tabela $($Ctx.Table)"
    }
    if (-not $Ctx.App) { throw "Bez outputow Terraforma dalsze testy nie maja sensu." }

    Step "Buckety: wersjonowanie, blokada publiczna, szyfrowanie, lifecycle, EventBridge" {
        Need "Input", "Output", "KmsArn"
        $parts = @()
        foreach ($b in @($Ctx.Input, $Ctx.Output)) {
            $v = CallAws s3api get-bucket-versioning --bucket $b
            if ($v.Status -ne "Enabled") { throw "${b}: wersjonowanie $($v.Status)" }
            $p = (CallAws s3api get-public-access-block --bucket $b).PublicAccessBlockConfiguration
            if (-not ($p.BlockPublicAcls -and $p.IgnorePublicAcls -and $p.BlockPublicPolicy -and $p.RestrictPublicBuckets)) { throw "${b}: blokada publiczna niepelna" }
            $l = (CallAws s3api get-bucket-lifecycle-configuration --bucket $b).Rules
            $e = (CallAws s3api get-bucket-encryption --bucket $b).ServerSideEncryptionConfiguration.Rules[0].ApplyServerSideEncryptionByDefault
            $parts += "$b [wersjonowanie, blokada publiczna, szyfrowanie $($e.SSEAlgorithm), reguly lifecycle: $(@($l | ForEach-Object { $_.ID }) -join ', ')]"
            if ($b -eq $Ctx.Input) {
                if ($e.SSEAlgorithm -ne "aws:kms" -or $e.KMSMasterKeyID -ne $Ctx.KmsArn) { throw "Bucket wejsciowy nie jest szyfrowany naszym kluczem KMS ($($e.SSEAlgorithm) $($e.KMSMasterKeyID))" }
                $n = CallAws s3api get-bucket-notification-configuration --bucket $b
                if ($null -eq $n.EventBridgeConfiguration) { throw "Bucket wejsciowy nie wysyla zdarzen do EventBridge" }
            }
        }
        ($parts -join " | ") + " | wejsciowy wysyla zdarzenia do EventBridge"
    }

    Step "Cognito: dwoch tymczasowych uzytkownikow" {
        Need "PoolId"
        $Ctx.UserA = New-TestUser "a"
        $Ctx.UserB = New-TestUser "b"
        "$($Ctx.UserA.Email) (sub $($Ctx.UserA.Sub)), $($Ctx.UserB.Email) - zostana usunieci na koncu"
    }

    Step "Upload 4 typow plikow przez aplikacje (PDF, JPG, PNG, CSV)" {
        Need "UserA"
        $Ctx.Docs = @()
        foreach ($name in @("test.pdf", "test.jpg", "test.png", "test.csv")) {
            $path = Join-Path $TestFiles $name
            if (-not (Test-Path $path)) { throw "Brak pliku testowego $path" }
            $r = Send-File $Ctx.UserA.Token $name ([IO.File]::ReadAllBytes($path))
            if ($r.Status -ne 201) { throw "${name}: HTTP $($r.Status) - $($r.Body)" }
            $d = $r.Body | ConvertFrom-Json
            if ($d.status -ne "UPLOADED") { throw "${name}: status $($d.status) zamiast UPLOADED" }
            $Ctx.Docs += $d
        }
        "wyslane: " + (($Ctx.Docs | ForEach-Object { "$($_.name) -> $($_.type), $($_.status)" }) -join " | ")
    }

    Step "Walidacja: niedozwolony typ i falszywe rozszerzenie" {
        Need "UserA"
        $txt = Send-File $Ctx.UserA.Token "notatka.txt" ([Text.Encoding]::UTF8.GetBytes("zwykly tekst"))
        $fake = Send-File $Ctx.UserA.Token "faktura.pdf" ([Text.Encoding]::UTF8.GetBytes("to nie jest PDF"))
        if ($txt.Status -ne 415) { throw ".txt: HTTP $($txt.Status) zamiast 415" }
        if ($fake.Status -ne 415) { throw "tekst udajacy PDF: HTTP $($fake.Status) zamiast 415" }
        "notatka.txt -> 415 (nieobslugiwany typ) | tekst nazwany faktura.pdf -> 415 (zawartosc nie pasuje do rozszerzenia)"
    }

    Step "Lista 'Moje pliki' i izolacja uzytkownikow" {
        Need "UserA", "UserB", "Docs"
        # Windows PowerShell 5.1: ConvertFrom-Json zwraca tablice JSON jako JEDEN obiekt - najpierw przypisanie, potem @()
        $a = Send-Http GET "$($Ctx.App)/api/documents" $Ctx.UserA.Token
        $parsedA = $a.Body | ConvertFrom-Json
        $listA = @($parsedA)
        $b = Send-Http GET "$($Ctx.App)/api/documents" $Ctx.UserB.Token
        $parsedB = $b.Body | ConvertFrom-Json
        $listB = @($parsedB)
        if ($listA.Count -ne 4) { throw "Uzytkownik A widzi $($listA.Count) plikow zamiast 4" }
        if ($listB.Count -ne 0) { throw "Uzytkownik B widzi $($listB.Count) cudzych plikow" }
        $foreign = Send-Http GET "$($Ctx.App)/api/documents/$($Ctx.Docs[0].id)" $Ctx.UserB.Token
        if ($foreign.Status -ne 404) { throw "Uzytkownik B dostal cudzy plik: HTTP $($foreign.Status)" }
        $none = Send-Http GET "$($Ctx.App)/api/documents"
        if ($none.Status -ne 401) { throw "Lista bez tokena: HTTP $($none.Status) zamiast 401" }
        "A widzi swoje 4 pliki | B widzi 0 | B pytajacy o plik A -> 404 | bez tokena -> 401"
    }

    Step "DynamoDB: wpisy plikow" {
        Need "UserA", "Table"
        $vals = Write-Json "query-values.json" @{ ":u" = @{ S = $Ctx.UserA.Sub } }
        $q = CallAws dynamodb query --table-name $Ctx.Table --key-condition-expression "userId = :u" --expression-attribute-values $vals
        $items = @($q.Items)
        if ($items.Count -ne 4) { throw "W tabeli $($items.Count) wpisow uzytkownika zamiast 4" }
        $Ctx.Keys = @($items | ForEach-Object { $_.inputKey.S })
        $sample = $items[0]
        "4 wpisy (klucz userId=$($Ctx.UserA.Sub) + fileId); przyklad: fileName=$($sample.fileName.S), fileType=$($sample.fileType.S), status=$($sample.status.S), inputKey=$($sample.inputKey.S)"
    }

    Step "S3: pliki w buckecie wejsciowym zaszyfrowane kluczem KMS" {
        Need "Keys", "Input", "KmsArn"
        $exts = @()
        foreach ($k in $Ctx.Keys) {
            $h = CallAws s3api head-object --bucket $Ctx.Input --key $k
            if ($h.ServerSideEncryption -ne "aws:kms") { throw "${k}: szyfrowanie $($h.ServerSideEncryption)" }
            if ($h.SSEKMSKeyId -ne $Ctx.KmsArn) { throw "${k}: inny klucz KMS ($($h.SSEKMSKeyId))" }
            $exts += [IO.Path]::GetExtension($k)
        }
        "4 obiekty pod uploads/<userId>/<fileId>.<rozszerzenie> ($($exts -join ', ')), kazdy SSE-KMS naszym kluczem"
    }

    Step "Wersjonowanie: dwa zapisy tego samego klucza = dwie wersje" {
        Need "Input"
        $key = "verify/wersjonowanie-$(Get-Random).txt"
        $f = Join-Path $Work "v.txt"
        [IO.File]::WriteAllText($f, "wersja 1", $Utf8NoBom)
        $null = CallAws s3api put-object --bucket $Ctx.Input --key $key --body $f
        [IO.File]::WriteAllText($f, "wersja 2", $Utf8NoBom)
        $null = CallAws s3api put-object --bucket $Ctx.Input --key $key --body $f
        $v = @((CallAws s3api list-object-versions --bucket $Ctx.Input --prefix $key).Versions)
        foreach ($ver in $v) { $null = CallAws s3api delete-object --bucket $Ctx.Input --key $key --version-id $ver.VersionId }
        if ($v.Count -ne 2) { throw "Po dwoch zapisach $($v.Count) wersji zamiast 2" }
        "2 wersje obiektu $key (potem obie usuniete)"
    }

    Step "Wynik przetwarzania: jeszcze niedostepny (przetwarzanie od etapu 4)" {
        Need "UserA", "Docs"
        $r = Send-Http GET "$($Ctx.App)/api/documents/$($Ctx.Docs[0].id)/result" $Ctx.UserA.Token
        if ($r.Status -ne 404) { throw "HTTP $($r.Status) zamiast 404" }
        "GET /api/documents/{id}/result -> 404 (status pliku: UPLOADED, czeka na etap 3-4)"
    }
}
finally {
    foreach ($email in $Cleanup) {
        try { $null = CallAws cognito-idp admin-delete-user --user-pool-id $Ctx.PoolId --username $email } catch { Write-Host "Nie udalo sie usunac uzytkownika ${email}: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    try { Remove-Item -Recurse -Force $Work } catch { }

    $ok = @($Results | Where-Object { $_.Wynik -eq "OK" }).Count
    $bad = @($Results | Where-Object { $_.Wynik -eq "BLAD" }).Count
    $skip = @($Results | Where-Object { $_.Wynik -eq "POMINIETO" }).Count
    $lines = @("WERYFIKACJA ETAPU 2 | $(Get-Date -Format 'yyyy-MM-dd HH:mm') | czas $([math]::Round($Clock.Elapsed.TotalMinutes,1)) min", "OK: $ok, BLAD: $bad, POMINIETO: $skip", "")
    foreach ($r in $Results) { $lines += "[$($r.Wynik)] $($r.Test) ($($r.Sekundy) s)"; $lines += "    $($r.Szczegoly)" }
    $report = $lines -join [Environment]::NewLine
    $path = Join-Path $PSScriptRoot "verify-etap2-wynik.txt"
    [IO.File]::WriteAllText($path, $report, $Utf8NoBom)
    Write-Host ""
    Write-Host $report
    Write-Host ""
    Write-Host "Wynik zapisany w: $path" -ForegroundColor Cyan
}
