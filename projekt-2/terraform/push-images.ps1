# Buduje obrazy backendu i frontendu i wypycha je do ECR.
# Uruchom z katalogu projekt-2/terraform, gdy repozytoria ECR juz istnieja
# (pierwszy raz: terraform apply -target=aws_ecr_repository.backend -target=aws_ecr_repository.frontend).
#   .\push-images.ps1            -> tag "latest"
#   .\push-images.ps1 -Tag v2    -> inny tag (wtedy ustaw image_tag = "v2" w terraform.tfvars)

param([string]$Tag = "latest")

$ErrorActionPreference = "Stop"

$region    = "us-east-1"
$accountId = (aws sts get-caller-identity --query Account --output text)
if (-not $accountId -or $accountId -notmatch '^\d{12}$') {
    throw "Nie udalo sie pobrac numeru konta - czy sesja Learner Lab jest aktywna, a klucze w ~/.aws/credentials aktualne?"
}
$registry = "$accountId.dkr.ecr.$region.amazonaws.com"

# Haslo tymczasowe do ECR (wazne 12 h). Pobierane do zmiennej i przekazywane bezposrednio,
# bo potok `| docker login --password-stdin` w Windows PowerShell potrafi zepsuc token (400 Bad Request).
$password = (aws ecr get-login-password --region $region | Out-String).Trim()
if (-not $password) {
    throw "aws ecr get-login-password nie zwrocil hasla - sprawdz klucze w ~/.aws/credentials."
}

Write-Host "Logowanie do ECR: $registry"
# docker wypisuje na stderr ostrzezenie o --password; w Windows PowerShell przy ErrorActionPreference=Stop
# to ostrzezenie przerwaloby skrypt, dlatego na czas logowania wylaczamy zatrzymywanie na bledach
$ErrorActionPreference = "Continue"
docker login --username AWS --password $password $registry
$loginExit = $LASTEXITCODE
$ErrorActionPreference = "Stop"
if ($loginExit -ne 0) {
    throw "docker login do ECR nie powiodl sie (kod $loginExit)."
}

$projectDir = Resolve-Path (Join-Path $PSScriptRoot "..")

foreach ($module in @("backend", "frontend")) {
    $image = "$registry/zrcwaw-chat-${module}:$Tag"
    Write-Host "Buduje $module -> $image"
    docker build --platform linux/amd64 -t $image (Join-Path $projectDir $module)
    if ($LASTEXITCODE -ne 0) { throw "docker build $module nie powiodl sie." }
    docker push $image
    if ($LASTEXITCODE -ne 0) { throw "docker push $module nie powiodl sie." }
}

Write-Host ""
Write-Host "Gotowe. Jesli instancje EC2 juz dzialaja na starszym obrazie, wymien je na nowe (po kolei, bez przerwy):"
Write-Host "  aws autoscaling start-instance-refresh --auto-scaling-group-name zrcwaw-chat-backend"
Write-Host "  aws autoscaling start-instance-refresh --auto-scaling-group-name zrcwaw-chat-frontend"
