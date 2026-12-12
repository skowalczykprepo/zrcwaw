param(
    [string]$Region = "us-east-1",
    [switch]$SkipNat,
    [switch]$SkipEc2,
    [string]$Only = ""
)

$ErrorActionPreference = "Stop"
$env:AWS_PAGER = ""
$env:AWS_DEFAULT_REGION = $Region
$env:AWS_CLI_OUTPUT_ENCODING = "UTF-8"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$AwsCmd = Get-Command aws -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $AwsCmd) {
    Write-Host "Nie znaleziono AWS CLI (polecenie aws). Zainstaluj AWS CLI v2 i uruchom ponownie." -ForegroundColor Red
    exit 1
}
$AwsExe = $AwsCmd.Source

$ScriptDir = $PSScriptRoot
$Work = Join-Path $ScriptDir "tmp"
New-Item -ItemType Directory -Force -Path $Work | Out-Null
Push-Location $Work

$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$Stamp = Get-Random -Minimum 10000 -Maximum 99999
$Prefix = "zrcwaw-e0-$Stamp"
$GluePrefix = "zrcwaw_e0_$Stamp"
$Results = New-Object System.Collections.ArrayList
$Cleanup = New-Object System.Collections.ArrayList
$Leftovers = New-Object System.Collections.ArrayList
$Ctx = @{}
$TotalClock = [Diagnostics.Stopwatch]::StartNew()

function CallAws {
    $ErrorActionPreference = "Continue"
    $all = & $AwsExe @args --output json 2>&1
    $code = $LASTEXITCODE
    $ErrorActionPreference = "Stop"
    $errLines = @($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { $_.Exception.Message })
    $out = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    if ($code -ne 0) {
        $msg = (($errLines -join " ") -replace "\s+", " ").Trim()
        throw ("aws " + ($args[0..1] -join " ") + ": " + $msg)
    }
    $text = ($out | Out-String).Trim()
    if ($text) { return ($text | ConvertFrom-Json) }
}

function Write-Text([string]$Name, [string]$Text) {
    [IO.File]::WriteAllText((Join-Path $Work $Name), $Text, $Utf8NoBom)
    return "file://$Name"
}

function Write-Json([string]$Name, $Object) {
    return (Write-Text $Name (ConvertTo-Json -InputObject $Object -Depth 30 -Compress))
}

function To-JsonString($Object) {
    return (ConvertTo-Json -InputObject $Object -Depth 30 -Compress)
}

function S3ObjectFile([string]$Name, [string]$Bucket, [string]$Key) {
    return (Write-Json $Name @{ S3Object = @{ Bucket = $Bucket; Name = $Key } })
}

function Need([string[]]$Keys) {
    foreach ($k in $Keys) {
        if (-not $Ctx[$k]) { throw "POMINIETO: brak '$k', bo wczesniejszy test nie przeszedl" }
    }
}

function Defer([string]$Desc, [scriptblock]$Action) {
    $Cleanup.Insert(0, [pscustomobject]@{ Desc = $Desc; Action = $Action })
}

function Wait-Until([int]$TimeoutSec, [int]$EverySec, [scriptblock]$Check, [string]$What) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ($true) {
        $r = & $Check
        if ($r) { return $r }
        if ((Get-Date) -gt $deadline) { throw "Przekroczono czas oczekiwania ($TimeoutSec s): $What" }
        Start-Sleep -Seconds $EverySec
    }
}

function Step([string]$Name, [scriptblock]$Body) {
    if ($Only -and $Name -notlike "*$Only*" -and $Name -notlike "Srodowisko*") { return }
    Write-Host ""
    Write-Host ">>> $Name" -ForegroundColor Cyan
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        $note = (& $Body | Out-String).Trim()
        $status = "OK"
        Write-Host "    OK: $note" -ForegroundColor Green
    } catch {
        $note = $_.Exception.Message.Trim()
        if ($note.StartsWith("POMINIETO")) {
            $status = "POMINIETO"
            Write-Host "    $note" -ForegroundColor Yellow
        } else {
            $status = "BLAD"
            Write-Host "    BLAD: $note" -ForegroundColor Red
        }
    }
    [void]$Results.Add([pscustomobject]@{ Test = $Name; Wynik = $status; Sekundy = [int]$clock.Elapsed.TotalSeconds; Szczegoly = $note })
}

function Remove-BucketAll([string]$Bucket) {
    while ($true) {
        $v = CallAws s3api list-object-versions --bucket $Bucket --max-items 500
        $objs = @()
        foreach ($x in (@($v.Versions) + @($v.DeleteMarkers))) {
            if ($x) { $objs += @{ Key = $x.Key; VersionId = $x.VersionId } }
        }
        if ($objs.Count -eq 0) { break }
        $f = Write-Json "delete-objects.json" @{ Objects = $objs; Quiet = $true }
        $null = CallAws s3api delete-objects --bucket $Bucket --delete $f
    }
    $null = CallAws s3api delete-bucket --bucket $Bucket
}

function Get-LogGroupNames {
    $r = CallAws logs describe-log-groups
    return @($r.logGroups | ForEach-Object { $_.logGroupName })
}

function Wait-Sfn([string]$ExecArn, [int]$Limit) {
    $d = Wait-Until $Limit 3 {
        $x = CallAws stepfunctions describe-execution --execution-arn $ExecArn
        if ($x.status -ne "RUNNING") { $x }
    } "wykonanie Step Functions"
    if ($d.status -ne "SUCCEEDED") {
        $h = CallAws stepfunctions get-execution-history --execution-arn $ExecArn --reverse-order --max-results 15
        $fail = $h.events | ForEach-Object { $_.executionFailedEventDetails; $_.taskFailedEventDetails } | Where-Object { $_ } | Select-Object -First 1
        throw "Wykonanie zakonczone statusem $($d.status): $($fail.error) - $($fail.cause)"
    }
    return $d
}

function Get-HttpCode([string]$Url, [hashtable]$Headers = @{}) {
    try {
        return [int](Invoke-WebRequest -Uri $Url -Headers $Headers -UseBasicParsing -TimeoutSec 15).StatusCode
    } catch {
        if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode }
        return 0
    }
}

function Receive-All([string]$QueueUrl, [int]$Seconds, [string]$StopWhen = "") {
    $bodies = @()
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        if ($StopWhen -and @($bodies | Where-Object { $_ -like "*$StopWhen*" }).Count -gt 0) { break }
        $m = CallAws sqs receive-message --queue-url $QueueUrl --wait-time-seconds 5 --max-number-of-messages 10
        foreach ($msg in @($m.Messages)) {
            if (-not $msg) { continue }
            $bodies += $msg.Body
            $null = CallAws sqs delete-message --queue-url $QueueUrl --receipt-handle $msg.ReceiptHandle
        }
    }
    return $bodies
}

function Remove-AsgFully {
    $g = CallAws autoscaling describe-auto-scaling-groups --auto-scaling-group-names $Ctx.AsgName
    $ids = @($g.AutoScalingGroups | ForEach-Object { $_.Instances } | ForEach-Object { $_.InstanceId } | Where-Object { $_ })
    $null = CallAws autoscaling delete-auto-scaling-group --auto-scaling-group-name $Ctx.AsgName --force-delete
    foreach ($id in $ids) { $null = CallAws ec2 wait instance-terminated --instance-ids $id }
}

function Invoke-Cleanup {
    Write-Host ""
    Write-Host "=== SPRZATANIE ===" -ForegroundColor Cyan
    $failed = New-Object System.Collections.ArrayList
    foreach ($c in @($Cleanup)) {
        try {
            & $c.Action
            Write-Host "  usunieto: $($c.Desc)" -ForegroundColor DarkGray
        } catch {
            Write-Host "  nie udalo sie (ponowie): $($c.Desc)" -ForegroundColor Yellow
            [void]$failed.Add($c)
        }
    }
    if ($failed.Count -gt 0) {
        Start-Sleep -Seconds 30
        foreach ($c in $failed) {
            try {
                & $c.Action
                Write-Host "  usunieto za drugim razem: $($c.Desc)" -ForegroundColor DarkGray
            } catch {
                [void]$Leftovers.Add("$($c.Desc): $($_.Exception.Message)")
                Write-Host "  NIE USUNIETO: $($c.Desc) - $($_.Exception.Message)" -ForegroundColor Red
            }
        }
    }
    $Cleanup.Clear()
}

Write-Host "Etap 0 - test uslug AWS dla Projektu 2" -ForegroundColor Cyan
Write-Host "Prefiks zasobow testowych: $Prefix (wszystko zostanie usuniete na koncu)"

try {
    Step "Srodowisko: AWS CLI i tozsamosc" {
        $ver = (& $AwsExe --version 2>&1 | Out-String).Trim()
        if ($ver -notmatch "aws-cli/2") { throw "Wymagane AWS CLI v2, zainstalowane: $ver" }
        $id = CallAws sts get-caller-identity
        $Ctx.Account = $id.Account
        "$ver | konto $($id.Account) | $($id.Arn) | region $Region"
    }
    if (-not $Ctx.Account) {
        throw "Brak dostepu do AWS. Sprawdz, czy lab jest uruchomiony i czy dane z AWS Details sa w pliku .aws\credentials."
    }

    try { $Ctx.LogGroupsBefore = Get-LogGroupNames } catch { $Ctx.LogGroupsBefore = @() }

    Step "IAM: LabRole, zaufane uslugi, LabInstanceProfile" {
        $r = CallAws iam get-role --role-name LabRole
        $Ctx.LabRoleArn = $r.Role.Arn
        $svc = @()
        foreach ($st in @($r.Role.AssumeRolePolicyDocument.Statement)) { $svc += @($st.Principal.Service) }
        $svc = @($svc | Where-Object { $_ } | Sort-Object -Unique)
        $needed = "ec2", "states", "events", "pipes", "glue", "lambda", "scheduler", "apigateway"
        $missing = @($needed | Where-Object { $svc -notcontains "$_.amazonaws.com" })
        $ip = CallAws iam get-instance-profile --instance-profile-name LabInstanceProfile
        $roles = ($ip.InstanceProfile.Roles | ForEach-Object { $_.RoleName }) -join ","
        $missingText = if ($missing.Count -gt 0) { $missing -join ", " } else { "nic" }
        "LabRole ufa: $($svc -join ', ') | z potrzebnych brakuje: $missingText | LabInstanceProfile -> $roles"
    }

    Step "VPC: domyslny VPC, podsieci, grupa bezpieczenstwa" {
        $v = CallAws ec2 describe-vpcs --filters "Name=isDefault,Values=true"
        $Ctx.VpcId = $v.Vpcs[0].VpcId
        $s = CallAws ec2 describe-subnets --filters "Name=vpc-id,Values=$($Ctx.VpcId)" "Name=default-for-az,Values=true"
        $Ctx.Subnets = @($s.Subnets | Where-Object { $_.AvailabilityZone -notlike "*e" } | Sort-Object AvailabilityZone | Select-Object -First 2 | ForEach-Object { $_.SubnetId })
        if ($Ctx.Subnets.Count -lt 2) { throw "Za malo podsieci w domyslnym VPC" }
        $g = CallAws ec2 describe-security-groups --filters "Name=vpc-id,Values=$($Ctx.VpcId)" "Name=group-name,Values=default"
        $Ctx.DefaultSg = $g.SecurityGroups[0].GroupId
        "VPC $($Ctx.VpcId), podsieci $($Ctx.Subnets -join ', '), SG $($Ctx.DefaultSg)"
    }

    Step "API Gateway: VPC Link (start)" {
        Need "Subnets", "DefaultSg"
        $l = CallAws apigatewayv2 create-vpc-link --name "$Prefix-link" --subnet-ids $Ctx.Subnets[0] $Ctx.Subnets[1] --security-group-ids $Ctx.DefaultSg
        $Ctx.VpcLinkId = $l.VpcLinkId
        Defer "API Gateway: VPC Link" { $null = CallAws apigatewayv2 delete-vpc-link --vpc-link-id $Ctx.VpcLinkId }
        "VPC Link $($Ctx.VpcLinkId) w trakcie tworzenia, wynik pod koniec"
    }

    if (-not $SkipNat) {
        Step "NAT Gateway (start)" {
            Need "Subnets"
            $e = CallAws ec2 allocate-address --domain vpc
            $Ctx.EipAlloc = $e.AllocationId
            Defer "Elastic IP" { $null = CallAws ec2 release-address --allocation-id $Ctx.EipAlloc }
            $n = CallAws ec2 create-nat-gateway --subnet-id $Ctx.Subnets[0] --allocation-id $Ctx.EipAlloc
            $Ctx.NatId = $n.NatGateway.NatGatewayId
            Defer "NAT Gateway" {
                $null = CallAws ec2 delete-nat-gateway --nat-gateway-id $Ctx.NatId
                $null = CallAws ec2 wait nat-gateway-deleted --nat-gateway-ids $Ctx.NatId
            }
            "NAT $($Ctx.NatId) w trakcie tworzenia, wynik pod koniec"
        }
    }

    if (-not $SkipEc2) {
        Step "EC2: Launch Template + Auto Scaling Group z LabInstanceProfile (start)" {
            Need "Subnets"
            $ami = $null
            try { $ami = (CallAws ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64).Parameter.Value } catch { }
            $amiSource = "SSM"
            if (-not $ami) {
                $imgs = CallAws ec2 describe-images --owners amazon --filters "Name=name,Values=al2023-ami-2023*-kernel-6.1-x86_64" "Name=state,Values=available"
                $ami = ($imgs.Images | Sort-Object CreationDate -Descending | Select-Object -First 1).ImageId
                $amiSource = "describe-images (SSM niedostepne)"
            }
            $lt = Write-Json "launch-template.json" @{
                ImageId            = $ami
                InstanceType       = "t3.micro"
                IamInstanceProfile = @{ Name = "LabInstanceProfile" }
                TagSpecifications  = @(@{ ResourceType = "instance"; Tags = @(@{ Key = "Name"; Value = $Prefix }) })
            }
            $null = CallAws ec2 create-launch-template --launch-template-name "$Prefix-lt" --launch-template-data $lt
            $Ctx.LtName = "$Prefix-lt"
            Defer "EC2: Launch Template" { $null = CallAws ec2 delete-launch-template --launch-template-name $Ctx.LtName }
            $asg = Write-Json "asg.json" @{
                AutoScalingGroupName = "$Prefix-asg"
                LaunchTemplate       = @{ LaunchTemplateName = $Ctx.LtName; Version = '$Latest' }
                MinSize              = 1
                MaxSize              = 2
                DesiredCapacity      = 1
                VPCZoneIdentifier    = ($Ctx.Subnets -join ",")
            }
            $null = CallAws autoscaling create-auto-scaling-group --cli-input-json $asg
            $Ctx.AsgName = "$Prefix-asg"
            Defer "EC2: Auto Scaling Group z instancjami" { Remove-AsgFully }
            $pol = Write-Json "asg-policy.json" @{
                AutoScalingGroupName        = $Ctx.AsgName
                PolicyName                  = "cpu-50"
                PolicyType                  = "TargetTrackingScaling"
                TargetTrackingConfiguration = @{ PredefinedMetricSpecification = @{ PredefinedMetricType = "ASGAverageCPUUtilization" }; TargetValue = 50 }
            }
            $null = CallAws autoscaling put-scaling-policy --cli-input-json $pol
            "AMI $ami ($amiSource), ASG i polityka skalowania CPU 50% utworzone, instancja sprawdzana pod koniec"
        }
    }

    Step "VPC: wlasna siec (VPC, podsiec, internet gateway)" {
        $v = CallAws ec2 create-vpc --cidr-block 10.99.0.0/16 --tag-specifications "ResourceType=vpc,Tags=[{Key=Name,Value=$Prefix}]"
        $Ctx.OwnVpc = $v.Vpc.VpcId
        Defer "VPC: wlasny VPC" { $null = CallAws ec2 delete-vpc --vpc-id $Ctx.OwnVpc }
        $sn = CallAws ec2 create-subnet --vpc-id $Ctx.OwnVpc --cidr-block 10.99.1.0/24
        $Ctx.OwnSubnet = $sn.Subnet.SubnetId
        Defer "VPC: podsiec" { $null = CallAws ec2 delete-subnet --subnet-id $Ctx.OwnSubnet }
        $ig = CallAws ec2 create-internet-gateway
        $Ctx.OwnIgw = $ig.InternetGateway.InternetGatewayId
        Defer "VPC: internet gateway" { $null = CallAws ec2 delete-internet-gateway --internet-gateway-id $Ctx.OwnIgw }
        $null = CallAws ec2 attach-internet-gateway --internet-gateway-id $Ctx.OwnIgw --vpc-id $Ctx.OwnVpc
        Defer "VPC: odlaczenie internet gateway" { $null = CallAws ec2 detach-internet-gateway --internet-gateway-id $Ctx.OwnIgw --vpc-id $Ctx.OwnVpc }
        "VPC $($Ctx.OwnVpc), podsiec $($Ctx.OwnSubnet), IGW $($Ctx.OwnIgw)"
    }

    Step "KMS: klucz + alias" {
        $k = CallAws kms create-key --description "$Prefix etap 0"
        $Ctx.KmsKeyId = $k.KeyMetadata.KeyId
        $Ctx.KmsKeyArn = $k.KeyMetadata.Arn
        Defer "KMS: klucz (zaplanowane usuniecie za 7 dni)" { $null = CallAws kms schedule-key-deletion --key-id $Ctx.KmsKeyId --pending-window-in-days 7 }
        $null = CallAws kms create-alias --alias-name "alias/$Prefix" --target-key-id $Ctx.KmsKeyId
        Defer "KMS: alias" { $null = CallAws kms delete-alias --alias-name "alias/$Prefix" }
        "klucz $($Ctx.KmsKeyId), alias alias/$Prefix"
    }

    Step "Secrets Manager: sekret szyfrowany kluczem KMS" {
        $f = Write-Json "secret.json" @{ username = "chat"; password = "Test-$Stamp-haslo" }
        $call = @("secretsmanager", "create-secret", "--name", "$Prefix-db", "--secret-string", $f)
        if ($Ctx.KmsKeyArn) { $call += @("--kms-key-id", $Ctx.KmsKeyArn) }
        $s = CallAws @call
        $Ctx.SecretArn = $s.ARN
        Defer "Secrets Manager: sekret (bez okresu odzyskiwania)" { $null = CallAws secretsmanager delete-secret --secret-id $Ctx.SecretArn --force-delete-without-recovery }
        $v = CallAws secretsmanager get-secret-value --secret-id $Ctx.SecretArn
        $p = $v.SecretString | ConvertFrom-Json
        if ($p.username -ne "chat") { throw "Odczytany sekret ma inna zawartosc niz zapisany" }
        $how = if ($Ctx.KmsKeyArn) { "naszym kluczem KMS" } else { "kluczem domyslnym" }
        "zapis i odczyt dzialaja, szyfrowanie $how"
    }

    Step "S3: buckety wejsciowy i wynikowy (wersjonowanie, blokada publiczna, lifecycle, KMS, EventBridge)" {
        $Ctx.InBucketPending = "$Prefix-wejscie"
        $null = CallAws s3api create-bucket --bucket $Ctx.InBucketPending
        $Ctx.InBucket = $Ctx.InBucketPending
        Defer "S3: bucket wejsciowy (wszystkie wersje)" { Remove-BucketAll $Ctx.InBucket }
        $null = CallAws s3api create-bucket --bucket "$Prefix-wyniki"
        $Ctx.OutBucket = "$Prefix-wyniki"
        Defer "S3: bucket wynikowy (wszystkie wersje)" { Remove-BucketAll $Ctx.OutBucket }
        $pab = Write-Json "public-access-block.json" @{ BlockPublicAcls = $true; IgnorePublicAcls = $true; BlockPublicPolicy = $true; RestrictPublicBuckets = $true }
        $lc = Write-Json "lifecycle.json" @{ Rules = @(@{ ID = "stare-wersje"; Status = "Enabled"; Filter = @{ Prefix = "" }; NoncurrentVersionExpiration = @{ NoncurrentDays = 30 }; AbortIncompleteMultipartUpload = @{ DaysAfterInitiation = 7 } }) }
        foreach ($b in @($Ctx.InBucket, $Ctx.OutBucket)) {
            $null = CallAws s3api put-public-access-block --bucket $b --public-access-block-configuration $pab
            $null = CallAws s3api put-bucket-versioning --bucket $b --versioning-configuration Status=Enabled
            $null = CallAws s3api put-bucket-lifecycle-configuration --bucket $b --lifecycle-configuration $lc
        }
        $enc = "SSE-S3"
        if ($Ctx.KmsKeyArn) {
            $e = Write-Json "encryption.json" @{ Rules = @(@{ ApplyServerSideEncryptionByDefault = @{ SSEAlgorithm = "aws:kms"; KMSMasterKeyID = $Ctx.KmsKeyArn }; BucketKeyEnabled = $true }) }
            $null = CallAws s3api put-bucket-encryption --bucket $Ctx.InBucket --server-side-encryption-configuration $e
            $enc = "SSE-KMS"
        }
        $nf = Write-Json "notification.json" @{ EventBridgeConfiguration = @{} }
        $null = CallAws s3api put-bucket-notification-configuration --bucket $Ctx.InBucket --notification-configuration $nf
        $ver = CallAws s3api get-bucket-versioning --bucket $Ctx.InBucket
        "$($Ctx.InBucket) ($enc, zdarzenia do EventBridge), $($Ctx.OutBucket); wersjonowanie: $($ver.Status)"
    }

    Step "S3: wgranie plikow testowych" {
        Need "InBucket", "OutBucket"
        foreach ($n in @("test.jpg", "test.png", "test.pdf", "test.csv")) {
            $null = CallAws s3api put-object --bucket $Ctx.InBucket --key $n --body "..\pliki-testowe\$n"
        }
        $null = CallAws s3api put-object --bucket $Ctx.OutBucket --key "csv/test.csv" --body "..\pliki-testowe\test.csv"
        $null = CallAws s3api put-object --bucket $Ctx.OutBucket --key "skrypty/etl.py" --body "..\etl.py"
        $h = CallAws s3api head-object --bucket $Ctx.InBucket --key test.pdf
        $Ctx.Uploaded = $true
        "4 pliki w buckecie wejsciowym (szyfrowanie: $($h.ServerSideEncryption)), CSV i skrypt ETL w wynikowym"
    }

    Step "Glue: crawler + zadanie ETL Python shell (start)" {
        Need "LabRoleArn", "Uploaded"
        $db = Write-Json "glue-database.json" @{ Name = $GluePrefix }
        $null = CallAws glue create-database --database-input $db
        $Ctx.GlueDb = $GluePrefix
        Defer "Glue: baza Data Catalog (razem z tabelami)" { $null = CallAws glue delete-database --name $Ctx.GlueDb }
        $t = Write-Json "crawler-targets.json" @{ S3Targets = @(@{ Path = "s3://$($Ctx.OutBucket)/csv/" }) }
        $null = CallAws glue create-crawler --name "$Prefix-crawler" --role $Ctx.LabRoleArn --database-name $Ctx.GlueDb --table-prefix e0_ --targets $t
        $Ctx.Crawler = "$Prefix-crawler"
        Defer "Glue: crawler" {
            $c = (CallAws glue get-crawler --name $Ctx.Crawler).Crawler
            if ($c.State -ne "READY") {
                try { $null = CallAws glue stop-crawler --name $Ctx.Crawler } catch { }
                $null = Wait-Until 300 10 { (CallAws glue get-crawler --name $Ctx.Crawler).Crawler.State -eq "READY" } "zatrzymanie crawlera"
            }
            $null = CallAws glue delete-crawler --name $Ctx.Crawler
        }
        $null = CallAws glue start-crawler --name $Ctx.Crawler
        $cmd = Write-Json "glue-command.json" @{ Name = "pythonshell"; PythonVersion = "3.9"; ScriptLocation = "s3://$($Ctx.OutBucket)/skrypty/etl.py" }
        $null = CallAws glue create-job --name "$Prefix-etl" --role $Ctx.LabRoleArn --command $cmd --max-capacity 0.0625 --timeout 10
        $Ctx.GlueJob = "$Prefix-etl"
        Defer "Glue: zadanie ETL" { $null = CallAws glue delete-job --job-name $Ctx.GlueJob }
        $a = Write-Json "glue-arguments.json" @{ "--in_bucket" = $Ctx.InBucket; "--in_key" = "test.csv"; "--out_bucket" = $Ctx.OutBucket; "--out_key" = "json/test.json" }
        $run = CallAws glue start-job-run --job-name $Ctx.GlueJob --arguments $a
        $Ctx.GlueRunId = $run.JobRunId
        "crawler i zadanie uruchomione, wynik pod koniec"
    }

    Step "DynamoDB: tabela statusow plikow" {
        $null = CallAws dynamodb create-table --table-name "$Prefix-pliki" --attribute-definitions "AttributeName=fileId,AttributeType=S" --key-schema "AttributeName=fileId,KeyType=HASH" --billing-mode PAY_PER_REQUEST
        $Ctx.Table = "$Prefix-pliki"
        Defer "DynamoDB: tabela" { $null = CallAws dynamodb delete-table --table-name $Ctx.Table }
        $null = CallAws dynamodb wait table-exists --table-name $Ctx.Table
        $item = Write-Json "dynamodb-item.json" @{ fileId = @{ S = "test-1" }; status = @{ S = "UPLOADED" } }
        $null = CallAws dynamodb put-item --table-name $Ctx.Table --item $item
        $key = Write-Json "dynamodb-key.json" @{ fileId = @{ S = "test-1" } }
        $g = CallAws dynamodb get-item --table-name $Ctx.Table --key $key
        "zapis i odczyt dzialaja (status=$($g.Item.status.S))"
    }

    Step "SQS: kolejka + DLQ, test przekierowania do DLQ" {
        Need "Account"
        $dlq = CallAws sqs create-queue --queue-name "$Prefix-dlq"
        $Ctx.DlqUrl = $dlq.QueueUrl
        Defer "SQS: DLQ" { $null = CallAws sqs delete-queue --queue-url $Ctx.DlqUrl }
        $dlqArn = "arn:aws:sqs:${Region}:$($Ctx.Account):$Prefix-dlq"
        $qArn = "arn:aws:sqs:${Region}:$($Ctx.Account):$Prefix-pliki"
        $policy = To-JsonString @{ Version = "2012-10-17"; Statement = @(@{ Effect = "Allow"; Principal = @{ Service = "events.amazonaws.com" }; Action = "sqs:SendMessage"; Resource = $qArn }) }
        $redrive = To-JsonString @{ deadLetterTargetArn = $dlqArn; maxReceiveCount = "3" }
        $attrs = Write-Json "queue-attributes.json" @{ VisibilityTimeout = "60"; MessageRetentionPeriod = "345600"; RedrivePolicy = $redrive; Policy = $policy }
        $q = CallAws sqs create-queue --queue-name "$Prefix-pliki" --attributes $attrs
        $Ctx.QueueUrl = $q.QueueUrl
        Defer "SQS: kolejka glowna" { $null = CallAws sqs delete-queue --queue-url $Ctx.QueueUrl }
        $Ctx.QueueArn = $qArn
        $null = CallAws sqs send-message --queue-url $Ctx.QueueUrl --message-body test-dlq
        for ($i = 0; $i -lt 6; $i++) {
            $null = CallAws sqs receive-message --queue-url $Ctx.QueueUrl --visibility-timeout 0 --wait-time-seconds 2
        }
        $inDlq = Receive-All $Ctx.DlqUrl 30 "test-dlq"
        if (@($inDlq) -notcontains "test-dlq") { throw "Wiadomosc nie trafila do DLQ po przekroczeniu maxReceiveCount=3" }
        "visibility 60 s, retencja 4 dni, wiadomosc po 3 nieudanych odbiorach trafila do DLQ"
    }

    Step "EventBridge: zdarzenie S3 -> regula z filtrem .pdf -> SQS" {
        Need "QueueArn", "InBucket"
        $pattern = To-JsonString @{
            source        = @("aws.s3")
            "detail-type" = @("Object Created")
            detail        = @{ bucket = @{ name = @($Ctx.InBucket) }; object = @{ key = @(@{ suffix = ".pdf" }) } }
        }
        $f = Write-Text "event-pattern.json" $pattern
        $null = CallAws events put-rule --name "$Prefix-pdf" --event-pattern $f
        $Ctx.EbRule = "$Prefix-pdf"
        Defer "EventBridge: regula" { $null = CallAws events delete-rule --name $Ctx.EbRule }
        $t = Write-Json "event-targets.json" @(@{ Id = "kolejka"; Arn = $Ctx.QueueArn })
        $null = CallAws events put-targets --rule $Ctx.EbRule --targets $t
        Defer "EventBridge: cel reguly" { $null = CallAws events remove-targets --rule $Ctx.EbRule --ids kolejka }
        Start-Sleep -Seconds 10
        $null = CallAws s3api put-object --bucket $Ctx.InBucket --key eb-test.txt --body "..\pliki-testowe\test.csv"
        $null = CallAws s3api put-object --bucket $Ctx.InBucket --key eb-test.pdf --body "..\pliki-testowe\test.pdf"
        $keys = @()
        $bodies = @(Receive-All $Ctx.QueueUrl 90 "eb-test.pdf") + @(Receive-All $Ctx.QueueUrl 10)
        foreach ($b in $bodies) {
            try { $keys += ($b | ConvertFrom-Json).detail.object.key } catch { }
        }
        if ($keys -notcontains "eb-test.pdf") { throw "Zdarzenie dla eb-test.pdf nie dotarlo do kolejki w 90 s (odebrano: $($keys -join ', '))" }
        if ($keys -contains "eb-test.txt") { throw "Filtr nie dziala - do kolejki trafil tez eb-test.txt" }
        "zdarzenie eb-test.pdf dotarlo do SQS, eb-test.txt odfiltrowany"
    }

    Step "SNS: temat + subskrypcja SQS z filter policy (tylko FAILED)" {
        Need "Account"
        $t = CallAws sns create-topic --name "$Prefix-powiadomienia"
        $Ctx.TopicArn = $t.TopicArn
        Defer "SNS: temat z subskrypcjami" { $null = CallAws sns delete-topic --topic-arn $Ctx.TopicArn }
        $nqArn = "arn:aws:sqs:${Region}:$($Ctx.Account):$Prefix-powiadomienia"
        $policy = To-JsonString @{ Version = "2012-10-17"; Statement = @(@{ Effect = "Allow"; Principal = @{ Service = "sns.amazonaws.com" }; Action = "sqs:SendMessage"; Resource = $nqArn; Condition = @{ ArnEquals = @{ "aws:SourceArn" = $Ctx.TopicArn } } }) }
        $qa = Write-Json "notify-queue-attributes.json" @{ Policy = $policy }
        $q = CallAws sqs create-queue --queue-name "$Prefix-powiadomienia" --attributes $qa
        $Ctx.NotifyQueueUrl = $q.QueueUrl
        Defer "SQS: kolejka powiadomien" { $null = CallAws sqs delete-queue --queue-url $Ctx.NotifyQueueUrl }
        $sa = Write-Json "subscription-attributes.json" @{ FilterPolicy = (To-JsonString @{ status = @("FAILED") }); RawMessageDelivery = "true" }
        $null = CallAws sns subscribe --topic-arn $Ctx.TopicArn --protocol sqs --notification-endpoint $nqArn --attributes $sa --return-subscription-arn
        Start-Sleep -Seconds 10
        foreach ($st in @("DONE", "FAILED")) {
            $ma = Write-Json "message-attributes.json" @{ status = @{ DataType = "String"; StringValue = $st } }
            $null = CallAws sns publish --topic-arn $Ctx.TopicArn --message "plik test.pdf: $st" --message-attributes $ma
        }
        $got = @(Receive-All $Ctx.NotifyQueueUrl 45 "FAILED") + @(Receive-All $Ctx.NotifyQueueUrl 10)
        if (-not ($got -match "FAILED")) { throw "Powiadomienie FAILED nie dotarlo do kolejki (odebrano: $($got -join ' | '))" }
        if ($got -match "DONE") { "powiadomienie dotarlo, ale filtr przepuscil tez DONE (nowa filter policy moze potrzebowac kilku minut) - sprawdzimy w etapie 5" }
        else { "dotarlo tylko powiadomienie FAILED, DONE odfiltrowane" }
    }

    Step "Rekognition: DetectLabels (JPG) i DetectText (PNG)" {
        Need "Uploaded"
        $Ctx.RekBucket = $Ctx.InBucket; $Ctx.RekPrefix = ""
        $where = "z bucketu szyfrowanego KMS"
        try {
            $r = CallAws rekognition detect-labels --image (S3ObjectFile "rek.json" $Ctx.RekBucket "test.jpg") --max-labels 5
        } catch {
            $first = $_.Exception.Message
            foreach ($n in @("test.jpg", "test.png")) { $null = CallAws s3api put-object --bucket $Ctx.OutBucket --key "kopie/$n" --body "..\pliki-testowe\$n" }
            $Ctx.RekBucket = $Ctx.OutBucket; $Ctx.RekPrefix = "kopie/"
            $r = CallAws rekognition detect-labels --image (S3ObjectFile "rek.json" $Ctx.RekBucket "kopie/test.jpg") --max-labels 5
            $where = "UWAGA: z bucketu KMS blad ($first), dziala z bucketu bez KMS"
        }
        $labels = ($r.Labels | ForEach-Object { "$($_.Name) $([int]$_.Confidence)%" }) -join ", "
        $t = CallAws rekognition detect-text --image (S3ObjectFile "rek.json" $Ctx.RekBucket "$($Ctx.RekPrefix)test.png")
        $lines = ($t.TextDetections | Where-Object { $_.Type -eq "LINE" } | ForEach-Object { $_.DetectedText }) -join " | "
        "[$where] etykiety: $labels | tekst z PNG: $lines"
    }

    Step "Textract: DetectDocumentText (PDF jednostronicowy)" {
        Need "Uploaded"
        $Ctx.TexBucket = $Ctx.InBucket; $Ctx.TexPrefix = ""
        $where = "z bucketu szyfrowanego KMS"
        try {
            $r = CallAws textract detect-document-text --document (S3ObjectFile "doc.json" $Ctx.TexBucket "test.pdf")
        } catch {
            $first = $_.Exception.Message
            $null = CallAws s3api put-object --bucket $Ctx.OutBucket --key "kopie/test.pdf" --body "..\pliki-testowe\test.pdf"
            $Ctx.TexBucket = $Ctx.OutBucket; $Ctx.TexPrefix = "kopie/"
            $r = CallAws textract detect-document-text --document (S3ObjectFile "doc.json" $Ctx.TexBucket "kopie/test.pdf")
            $where = "UWAGA: z bucketu KMS blad ($first), dziala z bucketu bez KMS"
        }
        $lines = @($r.Blocks | Where-Object { $_.BlockType -eq "LINE" } | ForEach-Object { $_.Text })
        "[$where] $($lines.Count) linii, np.: $(($lines | Select-Object -First 3) -join ' | ')"
    }

    Step "Step Functions: maszyna stanow z LabRole, zapis do DynamoDB bez Lambdy" {
        Need "LabRoleArn", "Table"
        $def = @{
            Comment = "etap 0"
            StartAt = "ZapiszStatus"
            States  = @{
                ZapiszStatus = @{
                    Type       = "Task"
                    Resource   = "arn:aws:states:::dynamodb:putItem"
                    Parameters = @{ TableName = $Ctx.Table; Item = @{ fileId = @{ 'S.$' = '$$.Execution.Name' }; status = @{ S = "DONE" } } }
                    End        = $true
                }
            }
        }
        $f = Write-Text "state-machine-1.json" (To-JsonString $def)
        $sm = CallAws stepfunctions create-state-machine --name "$Prefix-zapis" --role-arn $Ctx.LabRoleArn --definition $f
        $Ctx.Sm1Arn = $sm.stateMachineArn
        Defer "Step Functions: maszyna zapis" { $null = CallAws stepfunctions delete-state-machine --state-machine-arn $Ctx.Sm1Arn }
        $ex = CallAws stepfunctions start-execution --state-machine-arn $Ctx.Sm1Arn --name "test-1"
        $null = Wait-Sfn $ex.executionArn 90
        $key = Write-Json "dynamodb-key.json" @{ fileId = @{ S = "test-1" } }
        $g = CallAws dynamodb get-item --table-name $Ctx.Table --key $key
        if ($g.Item.status.S -ne "DONE") { throw "Wykonanie SUCCEEDED, ale w DynamoDB brak wpisu DONE" }
        "wykonanie SUCCEEDED, wpis test-1 = DONE w DynamoDB"
    }

    Step "Step Functions: Parallel (Rekognition + Textract) i zapis wyniku JSON do S3" {
        Need "LabRoleArn", "RekBucket", "TexBucket", "OutBucket"
        $def = @{
            StartAt = "Analiza"
            States  = @{
                Analiza       = @{
                    Type       = "Parallel"
                    Branches   = @(
                        @{ StartAt = "Rekognition"; States = @{ Rekognition = @{
                                    Type           = "Task"
                                    Resource       = "arn:aws:states:::aws-sdk:rekognition:detectLabels"
                                    Parameters     = @{ Image = @{ S3Object = @{ Bucket = $Ctx.RekBucket; Name = "$($Ctx.RekPrefix)test.jpg" } }; MaxLabels = 5 }
                                    ResultSelector = @{ 'etykiety.$' = '$.Labels[*].Name' }
                                    Retry          = @(@{ ErrorEquals = @("States.TaskFailed"); MaxAttempts = 2; IntervalSeconds = 2; BackoffRate = 2 })
                                    End            = $true
                                } }
                        },
                        @{ StartAt = "Textract"; States = @{ Textract = @{
                                    Type           = "Task"
                                    Resource       = "arn:aws:states:::aws-sdk:textract:detectDocumentText"
                                    Parameters     = @{ Document = @{ S3Object = @{ Bucket = $Ctx.TexBucket; Name = "$($Ctx.TexPrefix)test.pdf" } } }
                                    ResultSelector = @{ 'bloki.$' = 'States.ArrayLength($.Blocks)' }
                                    End            = $true
                                } }
                        }
                    )
                    ResultPath = '$.wyniki'
                    Catch      = @(@{ ErrorEquals = @("States.ALL"); ResultPath = '$.blad'; Next = "Niepowodzenie" })
                    Next       = "ZapiszWynik"
                }
                ZapiszWynik   = @{
                    Type       = "Task"
                    Resource   = "arn:aws:states:::aws-sdk:s3:putObject"
                    Parameters = @{ Bucket = $Ctx.OutBucket; Key = "wyniki/sfn-test.json"; 'Body.$' = 'States.JsonToString($.wyniki)'; ContentType = "application/json" }
                    End        = $true
                }
                Niepowodzenie = @{ Type = "Fail"; ErrorPath = '$.blad.Error'; CausePath = '$.blad.Cause' }
            }
        }
        $f = Write-Text "state-machine-2.json" (To-JsonString $def)
        $sm = CallAws stepfunctions create-state-machine --name "$Prefix-analiza" --role-arn $Ctx.LabRoleArn --definition $f
        $Ctx.Sm2Arn = $sm.stateMachineArn
        Defer "Step Functions: maszyna analiza" { $null = CallAws stepfunctions delete-state-machine --state-machine-arn $Ctx.Sm2Arn }
        $ex = CallAws stepfunctions start-execution --state-machine-arn $Ctx.Sm2Arn --name "test-1"
        $null = Wait-Sfn $ex.executionArn 120
        $h = CallAws s3api head-object --bucket $Ctx.OutBucket --key "wyniki/sfn-test.json"
        "wykonanie SUCCEEDED, wynik wyniki/sfn-test.json ($($h.ContentLength) B)"
    }

    Step "EventBridge Pipes: SQS -> Step Functions" {
        Need "LabRoleArn", "Sm1Arn", "Account"
        $pq = CallAws sqs create-queue --queue-name "$Prefix-pipe"
        $Ctx.PipeQueueUrl = $pq.QueueUrl
        Defer "SQS: kolejka pipe" { $null = CallAws sqs delete-queue --queue-url $Ctx.PipeQueueUrl }
        $pqArn = "arn:aws:sqs:${Region}:$($Ctx.Account):$Prefix-pipe"
        $sp = Write-Json "pipe-source.json" @{ SqsQueueParameters = @{ BatchSize = 1 } }
        $tp = Write-Json "pipe-target.json" @{ StepFunctionStateMachineParameters = @{ InvocationType = "FIRE_AND_FORGET" } }
        $null = CallAws pipes create-pipe --name "$Prefix-pipe" --role-arn $Ctx.LabRoleArn --source $pqArn --target $Ctx.Sm1Arn --source-parameters $sp --target-parameters $tp
        $Ctx.Pipe = "$Prefix-pipe"
        Defer "EventBridge Pipes: pipe" {
            $null = CallAws pipes delete-pipe --name $Ctx.Pipe
            $null = Wait-Until 180 5 { try { $null = CallAws pipes describe-pipe --name $Ctx.Pipe; $false } catch { $true } } "usuniecie pipe"
        }
        $null = Wait-Until 180 5 {
            $x = CallAws pipes describe-pipe --name $Ctx.Pipe
            if ($x.CurrentState -eq "RUNNING") { $x }
            elseif ($x.CurrentState -match "FAILED") { throw "Pipe w stanie $($x.CurrentState): $($x.StateReason)" }
        } "uruchomienie pipe"
        $before = @((CallAws stepfunctions list-executions --state-machine-arn $Ctx.Sm1Arn).executions).Count
        $null = CallAws sqs send-message --queue-url $Ctx.PipeQueueUrl --message-body pipe-test
        $null = Wait-Until 90 5 { @((CallAws stepfunctions list-executions --state-machine-arn $Ctx.Sm1Arn).executions).Count -gt $before } "wykonanie uruchomione przez pipe"
        "wiadomosc wyslana do SQS uruchomila Step Functions przez pipe"
    }

    Step "API Gateway: HTTP API + autoryzator JWT (Cognito) + throttling" {
        $pool = CallAws cognito-idp create-user-pool --pool-name "$Prefix-pula"
        $Ctx.PoolId = $pool.UserPool.Id
        Defer "Cognito: pula uzytkownikow" { $null = CallAws cognito-idp delete-user-pool --user-pool-id $Ctx.PoolId }
        $client = CallAws cognito-idp create-user-pool-client --user-pool-id $Ctx.PoolId --client-name "$Prefix-klient" --explicit-auth-flows ALLOW_USER_PASSWORD_AUTH ALLOW_REFRESH_TOKEN_AUTH
        $clientId = $client.UserPoolClient.ClientId
        $password = "Etap0-Test-$Stamp!a"
        $null = CallAws cognito-idp admin-create-user --user-pool-id $Ctx.PoolId --username tester --message-action SUPPRESS
        $null = CallAws cognito-idp admin-set-user-password --user-pool-id $Ctx.PoolId --username tester --password $password --permanent
        $ap = Write-Json "auth-parameters.json" @{ USERNAME = "tester"; PASSWORD = $password }
        $tok = CallAws cognito-idp initiate-auth --auth-flow USER_PASSWORD_AUTH --client-id $clientId --auth-parameters $ap
        $idToken = $tok.AuthenticationResult.IdToken
        if (-not $idToken) { throw "Cognito nie zwrocilo tokena" }

        $api = CallAws apigatewayv2 create-api --name "$Prefix-api" --protocol-type HTTP
        $Ctx.ApiId = $api.ApiId
        $endpoint = $api.ApiEndpoint
        Defer "API Gateway: HTTP API" { $null = CallAws apigatewayv2 delete-api --api-id $Ctx.ApiId }
        $jwt = Write-Json "jwt.json" @{ Audience = @($clientId); Issuer = "https://cognito-idp.$Region.amazonaws.com/$($Ctx.PoolId)" }
        $auth = CallAws apigatewayv2 create-authorizer --api-id $Ctx.ApiId --authorizer-type JWT --identity-source '$request.header.Authorization' --name cognito --jwt-configuration $jwt
        $integ = CallAws apigatewayv2 create-integration --api-id $Ctx.ApiId --integration-type HTTP_PROXY --integration-method GET --integration-uri https://example.com --payload-format-version 1.0
        $null = CallAws apigatewayv2 create-route --api-id $Ctx.ApiId --route-key "GET /publiczny" --target "integrations/$($integ.IntegrationId)"
        $null = CallAws apigatewayv2 create-route --api-id $Ctx.ApiId --route-key "GET /chroniony" --authorization-type JWT --authorizer-id $auth.AuthorizerId --target "integrations/$($integ.IntegrationId)"
        $rs = Write-Json "route-settings.json" @{ ThrottlingBurstLimit = 2; ThrottlingRateLimit = 1 }
        $null = CallAws apigatewayv2 create-stage --api-id $Ctx.ApiId --stage-name '$default' --auto-deploy --default-route-settings $rs

        $bearer = @{ Authorization = "Bearer $idToken" }
        $pub = 0; $noTok = 0; $withTok = 0
        for ($i = 0; $i -lt 12; $i++) {
            $pub = Get-HttpCode "$endpoint/publiczny"
            Start-Sleep -Seconds 2
            $noTok = Get-HttpCode "$endpoint/chroniony"
            Start-Sleep -Seconds 2
            $withTok = Get-HttpCode "$endpoint/chroniony" $bearer
            if ($noTok -eq 401 -and $withTok -eq 200) { break }
            Start-Sleep -Seconds 3
        }
        if ($noTok -ne 401) { throw "Trasa chroniona bez tokena zwrocila $noTok zamiast 401" }
        if ($withTok -ne 200) { throw "Trasa chroniona z tokenem Cognito zwrocila $withTok zamiast 200" }

        Start-Sleep -Seconds 3
        $codes = @()
        for ($i = 0; $i -lt 15; $i++) { $codes += Get-HttpCode "$endpoint/publiczny" }
        $throttled = @($codes | Where-Object { $_ -eq 429 }).Count
        if ($throttled -eq 0) { throw "Throttling nie zadzialal: 15 szybkich zapytan bez zadnego 429 (kody: $($codes -join ','))" }
        "publiczna: HTTP $pub | chroniona bez tokena: HTTP $noTok | z tokenem Cognito: HTTP $withTok | throttling (1/s, burst 2): $throttled z 15 szybkich zapytan odrzuconych kodem 429"
    }

    Step "API Gateway: VPC Link (wynik)" {
        Need "VpcLinkId"
        $l = Wait-Until 420 10 {
            $x = CallAws apigatewayv2 get-vpc-link --vpc-link-id $Ctx.VpcLinkId
            if ($x.VpcLinkStatus -eq "AVAILABLE") { $x }
            elseif ($x.VpcLinkStatus -eq "FAILED") { throw "VPC Link FAILED: $($x.VpcLinkStatusMessage)" }
        } "VPC Link AVAILABLE"
        "VPC Link AVAILABLE"
    }

    if (-not $SkipNat) {
        Step "NAT Gateway (wynik)" {
            Need "NatId"
            $n = Wait-Until 600 10 {
                $x = (CallAws ec2 describe-nat-gateways --nat-gateway-ids $Ctx.NatId).NatGateways[0]
                if ($x.State -eq "available") { $x }
                elseif ($x.State -eq "failed") { throw "NAT failed: $($x.FailureMessage)" }
            } "NAT available"
            "NAT dostepny, publiczny IP $($n.NatGatewayAddresses[0].PublicIp)"
        }
    }

    if (-not $SkipEc2) {
        Step "EC2: instancja uruchomiona przez ASG (wynik)" {
            Need "AsgName"
            $inst = Wait-Until 420 10 {
                $g = (CallAws autoscaling describe-auto-scaling-groups --auto-scaling-group-names $Ctx.AsgName).AutoScalingGroups[0]
                $ok = @($g.Instances | Where-Object { $_.LifecycleState -eq "InService" })
                if ($ok.Count -gt 0) { $ok[0] }
                else {
                    $acts = @((CallAws autoscaling describe-scaling-activities --auto-scaling-group-name $Ctx.AsgName --max-items 1).Activities)
                    if ($acts.Count -gt 0 -and $acts[0].StatusCode -eq "Failed") { throw "ASG nie uruchomila instancji: $($acts[0].StatusMessage)" }
                }
            } "instancja InService"
            $d = CallAws ec2 describe-instances --instance-ids $inst.InstanceId
            $i = $d.Reservations[0].Instances[0]
            if (-not $i.IamInstanceProfile) { throw "Instancja uruchomiona bez profilu IAM" }
            "instancja $($i.InstanceId) ($($i.InstanceType), $($i.Placement.AvailabilityZone)) z profilem $($i.IamInstanceProfile.Arn)"
        }
    }

    Step "Glue: crawler i Data Catalog (wynik)" {
        Need "Crawler"
        $c = Wait-Until 480 10 {
            $x = (CallAws glue get-crawler --name $Ctx.Crawler).Crawler
            if ($x.State -eq "READY" -and $x.LastCrawl) { $x }
        } "zakonczenie crawlera"
        if ($c.LastCrawl.Status -ne "SUCCEEDED") { throw "Crawler: $($c.LastCrawl.Status) - $($c.LastCrawl.ErrorMessage)" }
        $t = CallAws glue get-tables --database-name $Ctx.GlueDb
        if (-not $t.TableList) { throw "Crawler zakonczony, ale nie utworzyl tabeli" }
        $Ctx.GlueTable = $t.TableList[0].Name
        $cols = ($t.TableList[0].StorageDescriptor.Columns | ForEach-Object { "$($_.Name):$($_.Type)" }) -join ", "
        "tabela $($Ctx.GlueTable) ($cols)"
    }

    Step "Glue: zadanie ETL CSV -> JSON (wynik)" {
        Need "GlueRunId"
        $r = Wait-Until 600 10 {
            $x = (CallAws glue get-job-run --job-name $Ctx.GlueJob --run-id $Ctx.GlueRunId).JobRun
            if ($x.JobRunState -notin @("STARTING", "RUNNING", "STOPPING", "WAITING")) { $x }
        } "zakonczenie zadania Glue"
        if ($r.JobRunState -ne "SUCCEEDED") { throw "Zadanie Glue: $($r.JobRunState) - $($r.ErrorMessage)" }
        $h = CallAws s3api head-object --bucket $Ctx.OutBucket --key "json/test.json"
        "SUCCEEDED (czas wykonania $($r.ExecutionTime) s), wynik json/test.json ($($h.ContentLength) B)"
    }

    Step "Athena: zapytanie SQL na tabeli z crawlera" {
        Need "GlueTable", "OutBucket"
        $wg = Write-Json "athena-workgroup.json" @{ ResultConfiguration = @{ OutputLocation = "s3://$($Ctx.OutBucket)/athena/" }; EnforceWorkGroupConfiguration = $true }
        $null = CallAws athena create-work-group --name "$Prefix-wg" --configuration $wg
        $Ctx.WorkGroup = "$Prefix-wg"
        Defer "Athena: workgroup" { $null = CallAws athena delete-work-group --work-group $Ctx.WorkGroup --recursive-delete-option }
        $sql = "SELECT kategoria, COUNT(*) AS liczba, ROUND(SUM(cena * ilosc), 2) AS wartosc FROM $($Ctx.GlueTable) GROUP BY kategoria ORDER BY wartosc DESC"
        $q = CallAws athena start-query-execution --work-group $Ctx.WorkGroup --query-execution-context "Database=$($Ctx.GlueDb)" --query-string $sql
        $e = Wait-Until 120 3 {
            $x = (CallAws athena get-query-execution --query-execution-id $q.QueryExecutionId).QueryExecution
            if ($x.Status.State -notin @("QUEUED", "RUNNING")) { $x }
        } "zapytanie Athena"
        if ($e.Status.State -ne "SUCCEEDED") { throw "Zapytanie: $($e.Status.State) - $($e.Status.StateChangeReason)" }
        $res = CallAws athena get-query-results --query-execution-id $q.QueryExecutionId
        $rows = @($res.ResultSet.Rows | Select-Object -Skip 1 | ForEach-Object { ($_.Data | ForEach-Object { $_.VarCharValue }) -join "/" })
        "wynik: $($rows -join '; ')"
    }

    Step "CloudTrail: trail do dedykowanego bucketu + historia zdarzen" {
        Need "Account"
        $null = CallAws s3api create-bucket --bucket "$Prefix-cloudtrail"
        $Ctx.TrailBucket = "$Prefix-cloudtrail"
        Defer "S3: bucket CloudTrail (wszystkie wersje)" { Remove-BucketAll $Ctx.TrailBucket }
        $pab = Write-Json "public-access-block.json" @{ BlockPublicAcls = $true; IgnorePublicAcls = $true; BlockPublicPolicy = $true; RestrictPublicBuckets = $true }
        $null = CallAws s3api put-public-access-block --bucket $Ctx.TrailBucket --public-access-block-configuration $pab
        $bp = Write-Json "trail-bucket-policy.json" @{
            Version   = "2012-10-17"
            Statement = @(
                @{ Sid = "AclCheck"; Effect = "Allow"; Principal = @{ Service = "cloudtrail.amazonaws.com" }; Action = "s3:GetBucketAcl"; Resource = "arn:aws:s3:::$($Ctx.TrailBucket)" },
                @{ Sid = "Write"; Effect = "Allow"; Principal = @{ Service = "cloudtrail.amazonaws.com" }; Action = "s3:PutObject"; Resource = "arn:aws:s3:::$($Ctx.TrailBucket)/AWSLogs/$($Ctx.Account)/*"; Condition = @{ StringEquals = @{ "s3:x-amz-acl" = "bucket-owner-full-control" } } }
            )
        }
        $null = CallAws s3api put-bucket-policy --bucket $Ctx.TrailBucket --policy $bp
        $existing = @((CallAws cloudtrail describe-trails).trailList | ForEach-Object { $_.Name })
        $null = CallAws cloudtrail create-trail --name "$Prefix-trail" --s3-bucket-name $Ctx.TrailBucket
        $Ctx.Trail = "$Prefix-trail"
        Defer "CloudTrail: trail" {
            try { $null = CallAws cloudtrail stop-logging --name $Ctx.Trail } catch { }
            $null = CallAws cloudtrail delete-trail --name $Ctx.Trail
        }
        $null = CallAws cloudtrail start-logging --name $Ctx.Trail
        $s = CallAws cloudtrail get-trail-status --name $Ctx.Trail
        $la = Write-Json "lookup-attributes.json" @(@{ AttributeKey = "EventName"; AttributeValue = "CreateBucket" })
        $ev = CallAws cloudtrail lookup-events --lookup-attributes $la --max-results 50
        $mine = @($ev.Events | Where-Object { @($_.Resources | ForEach-Object { $_.ResourceName }) -contains $Ctx.InBucket }) | Select-Object -First 1
        $hist = if ($mine) { "CreateBucket naszego bucketu widoczne w historii, wykonal: $($mine.Username) o $($mine.EventTime)" } else { "zdarzenia CreateBucket jeszcze nie widac w historii (opoznienie do 15 min - to nie blad)" }
        $ex = if ($existing.Count -gt 0) { $existing -join ", " } else { "brak" }
        "trail loguje: $($s.IsLogging) | wczesniejsze traile w koncie: $ex | $hist"
    }
}
finally {
    Invoke-Cleanup

    try {
        if ($null -ne $Ctx.LogGroupsBefore) {
            $after = Get-LogGroupNames
            $new = @($after | Where-Object { $Ctx.LogGroupsBefore -notcontains $_ } | Where-Object { $_ -match "^/aws-glue/|^/aws/vendedlogs/|^/aws/states/|^/aws/apigateway/|zrcwaw-e0" -and $_ -notmatch "RoleCreation|Redshift" })
            foreach ($lg in $new) {
                try {
                    $null = CallAws logs delete-log-group --log-group-name $lg
                    Write-Host "  usunieto grupe logow utworzona przez test: $lg" -ForegroundColor DarkGray
                } catch {
                    [void]$Leftovers.Add("Grupa logow ${lg}: $($_.Exception.Message)")
                }
            }
        }
    } catch {
        [void]$Leftovers.Add("Nie udalo sie sprawdzic grup logow: $($_.Exception.Message)")
    }

    try {
        $left = CallAws ec2 describe-instances --filters "Name=tag:Name,Values=$Prefix" "Name=instance-state-name,Values=pending,running,stopping,stopped"
        foreach ($res in @($left.Reservations)) {
            foreach ($inst in @($res.Instances)) {
                if ($inst) { [void]$Leftovers.Add("Instancja EC2 $($inst.InstanceId) nadal dziala") }
            }
        }
    } catch { }

    Pop-Location

    $ok = @($Results | Where-Object { $_.Wynik -eq "OK" }).Count
    $bad = @($Results | Where-Object { $_.Wynik -eq "BLAD" }).Count
    $skip = @($Results | Where-Object { $_.Wynik -eq "POMINIETO" }).Count
    $minutes = [math]::Round($TotalClock.Elapsed.TotalMinutes, 1)

    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add("ETAP 0 - test uslug AWS | $(Get-Date -Format 'yyyy-MM-dd HH:mm') | region $Region | prefiks $Prefix | czas $minutes min")
    [void]$lines.Add("OK: $ok, BLAD: $bad, POMINIETO: $skip")
    [void]$lines.Add("")
    foreach ($r in $Results) {
        [void]$lines.Add("[$($r.Wynik)] $($r.Test) ($($r.Sekundy) s)")
        [void]$lines.Add("    $($r.Szczegoly)")
    }
    [void]$lines.Add("")
    if ($Leftovers.Count -gt 0) {
        [void]$lines.Add("DO RECZNEGO USUNIECIA:")
        foreach ($l in $Leftovers) { [void]$lines.Add("  - $l") }
    } else {
        $kmsNote = if ($Ctx.KmsKeyId) { " (klucz KMS czeka 7 dni na usuniecie - tak dziala KMS)" } else { "" }
        [void]$lines.Add("Sprzatanie: wszystkie zasoby testowe usuniete$kmsNote.")
    }
    $report = $lines -join [Environment]::NewLine
    $reportName = if ($Only) { "etap0-wynik-czesciowy.txt" } else { "etap0-wynik.txt" }
    $reportPath = Join-Path $ScriptDir $reportName
    [IO.File]::WriteAllText($reportPath, $report, $Utf8NoBom)

    Write-Host ""
    Write-Host "=== PODSUMOWANIE ===" -ForegroundColor Cyan
    Write-Host $report
    Write-Host ""
    Write-Host "Wynik zapisany w: $reportPath" -ForegroundColor Cyan
}
