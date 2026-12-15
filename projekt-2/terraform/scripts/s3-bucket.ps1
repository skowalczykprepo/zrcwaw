# Tworzenie i usuwanie bucketu S3 poleceniami AWS CLI - wywolywane przez Terraform (null_resource, local-exec).
# Obejscie blokady Learner Lab: zasob aws_s3_bucket czyta konfiguracje object lock, czego zabrania SCP konta.
#   create  - tworzy bucket, jesli jeszcze nie istnieje
#   destroy - usuwa WSZYSTKIE wersje obiektow i znaczniki usuniecia, a potem sam bucket
#             (zwykle "aws s3 rb --force" usuwa tylko biezace wersje - bucket z wersjonowaniem zostalby)

param(
    [Parameter(Mandatory = $true)] [ValidateSet("create", "destroy")] [string]$Action,
    [Parameter(Mandatory = $true)] [string]$Bucket,
    [Parameter(Mandatory = $true)] [string]$Region
)

$ErrorActionPreference = "Stop"
$env:AWS_PAGER = ""

function Invoke-Aws {
    $ErrorActionPreference = "Continue"
    $all = & aws @args --region $Region --output json 2>&1
    $code = $LASTEXITCODE
    $ErrorActionPreference = "Stop"
    $out = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    $err = @($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { $_.Exception.Message })
    return [pscustomobject]@{ Code = $code; Text = ($out | Out-String).Trim(); Error = ($err -join " ").Trim() }
}

function Test-Bucket {
    return (Invoke-Aws s3api head-bucket --bucket $Bucket).Code -eq 0
}

if ($Action -eq "create") {
    if (Test-Bucket) {
        Write-Host "Bucket $Bucket juz istnieje"
        exit 0
    }
    if ($Region -eq "us-east-1") {
        $r = Invoke-Aws s3api create-bucket --bucket $Bucket
    } else {
        $r = Invoke-Aws s3api create-bucket --bucket $Bucket --create-bucket-configuration "LocationConstraint=$Region"
    }
    if ($r.Code -ne 0) {
        Write-Error "Nie udalo sie utworzyc bucketu ${Bucket}: $($r.Error)"
        exit 1
    }
    Write-Host "Utworzono bucket $Bucket"
    exit 0
}

if (-not (Test-Bucket)) {
    Write-Host "Bucket $Bucket nie istnieje - nic do usuniecia"
    exit 0
}

$tmp = [IO.Path]::GetTempFileName()
$utf8 = New-Object System.Text.UTF8Encoding($false)
$removed = 0
try {
    while ($true) {
        $r = Invoke-Aws s3api list-object-versions --bucket $Bucket --max-items 1000
        if ($r.Code -ne 0) {
            Write-Error "list-object-versions: $($r.Error)"
            exit 1
        }
        $page = if ($r.Text) { $r.Text | ConvertFrom-Json } else { $null }
        $objects = @()
        foreach ($v in (@($page.Versions) + @($page.DeleteMarkers))) {
            if ($v) { $objects += @{ Key = $v.Key; VersionId = $v.VersionId } }
        }
        if ($objects.Count -eq 0) { break }
        [IO.File]::WriteAllText($tmp, (ConvertTo-Json -InputObject @{ Objects = $objects; Quiet = $true } -Depth 5 -Compress), $utf8)
        $d = Invoke-Aws s3api delete-objects --bucket $Bucket --delete "file://$tmp"
        if ($d.Code -ne 0) {
            Write-Error "delete-objects: $($d.Error)"
            exit 1
        }
        $removed += $objects.Count
    }
} finally {
    Remove-Item -Force $tmp -ErrorAction SilentlyContinue
}

$r = Invoke-Aws s3api delete-bucket --bucket $Bucket
if ($r.Code -ne 0) {
    Write-Error "Nie udalo sie usunac bucketu ${Bucket}: $($r.Error)"
    exit 1
}
Write-Host "Usunieto bucket $Bucket (usuniete wersje obiektow: $removed)"
exit 0
