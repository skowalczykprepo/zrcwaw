# Test z punktu 10: wywoluje GET /api/messages?slow=true kilkanascie razy, zeby podniesc sredni czas
# odpowiedzi backendu powyzej progu alarmu CloudWatch (2 s) i wymusic powiadomienie e-mail.
# Backend wymaga tokenu Cognito, wiec skrypt najpierw loguje podanego uzytkownika przez AWS CLI
# (flow USER_PASSWORD_AUTH - wlaczony w 14-cognito.tf wlasnie na potrzeby testow).
#
# Uruchom z katalogu projekt-1/terraform, przy dzialajacej infrastrukturze (po apply + push-images):
#   .\slow-test.ps1 -Email twoj@mail.pl -Password TwojeHaslo
#   .\slow-test.ps1 -Email twoj@mail.pl -Password TwojeHaslo -Count 20

#   Infrastruktura utworzona recznie (punkt 13, bez outputow Terraforma):
#   .\slow-test.ps1 -Email ... -Password ... -BackendUrl http://<dns-alb-backendu> -ClientId <id klienta Cognito>

param(
    [Parameter(Mandatory = $true)] [string]$Email,
    [Parameter(Mandatory = $true)] [string]$Password,
    [int]$Count = 15,
    [string]$BackendUrl = "",
    [string]$ClientId = ""
)

$ErrorActionPreference = "Stop"

$backendUrl = if ($BackendUrl) { $BackendUrl.TrimEnd("/") } else { terraform output -raw backend_url }
$clientId   = if ($ClientId)   { $ClientId }                else { terraform output -raw cognito_client_id }

Write-Host "Logowanie $Email do Cognito (klient $clientId)..."
$auth = aws cognito-idp initiate-auth `
    --auth-flow USER_PASSWORD_AUTH `
    --client-id $clientId `
    --auth-parameters "USERNAME=$Email,PASSWORD=$Password" `
    --query "AuthenticationResult.IdToken" --output text

if (-not $auth -or $auth -eq "None") { throw "Logowanie nie powiodlo sie - sprawdz e-mail/haslo i czy konto jest potwierdzone." }

$headers = @{ Authorization = "Bearer $auth" }
Write-Host "Wywoluje $Count x GET $backendUrl/api/messages?slow=true (kazde ~3 s)..."

for ($i = 1; $i -le $Count; $i++) {
    $t = Measure-Command {
        Invoke-WebRequest -Uri "$backendUrl/api/messages?slow=true" -Headers $headers -UseBasicParsing | Out-Null
    }
    Write-Host ("  {0,2}/{1}: {2:N2} s" -f $i, $Count, $t.TotalSeconds)
}

Write-Host ""
Write-Host "Gotowe. Teraz (1-3 min):"
Write-Host "  CloudWatch -> Alarms -> zrcwaw-chat-backend-slow-responses -> stan 'In alarm'"
Write-Host "  skrzynka e-mail -> wiadomosc 'ALARM: ...'"
Write-Host "  terraform output cloudwatch_dashboard -> wykres z pikiem"
