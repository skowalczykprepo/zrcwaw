# Terraform – Projekt 2

Stan:
- **etap 1** – nowy szkielet (punkty 2 i 3 w całości, punkt 11 częściowo: Secrets Manager),
- **etap 2** – pliki do przetwarzania (punkt 4 w całości, punkt 8: DynamoDB, punkt 11: KMS).

```
Internet
   │
   ▼
API Gateway (HTTP API) ── autoryzator JWT (Cognito) + throttling
   │   ANY /api/{proxy+}   → listener :8080 (backend)   [wymaga tokena]
   │   GET /api/files/{id} → listener :8080 (backend)   [bez tokena – obrazki w czacie]
   │   $default            → listener :80   (frontend)
   ▼
VPC Link ─────────────────────────────── prywatna sieć (podsieci aplikacji)
   ▼
Wewnętrzny ALB
   ├─ :8080 → target group backend  → ASG backend  (EC2 × 2–4, skalowanie po CPU)
   └─ :80   → target group frontend → ASG frontend (EC2 × 1)
                                            │
backend → RDS PostgreSQL (podsieci bazy) ◄──┘   hasło: Secrets Manager
instancje → internet (ECR, Cognito, Secrets Manager) przez NAT Gateway; S3 przez endpoint
```

## Pliki

Numeracja jak w Projekcie 1: `0x` – konfiguracja, `1x`/`2x` – zasoby, mniej więcej w kolejności zależności.

| Plik | Co tworzy | Punkt |
|---|---|---|
| `00-providers.tf` | dostawcy: aws, archive, null, **random** (losowanie hasła do bazy) | – |
| `01-variables.tf` | zmienne; **bez `db_password`** – hasło generuje Terraform | – |
| `02-data.tf` | istniejące zasoby labu: `LabRole`, `LabInstanceProfile`, strefy dostępności, najnowszy obraz Amazon Linux 2023 | – |
| `03-outputs.tf` | `app_url` (adres aplikacji), nazwy ASG, adres wewnętrznego ALB, ARN sekretu… | – |
| `10-network.tf` | **własny VPC**: podsieci publiczne (NAT), aplikacji (EC2, ALB, VPC Link) i bazy (RDS), NAT Gateway, tablice routingu, endpoint S3 | 3 |
| `11-security-groups.tf` | łańcuch: VPC Link → ALB (80, 8080) → frontend (3000) / backend (8080) → RDS (5432); nic z `0.0.0.0/0` | 3 |
| `12-ecr.tf` | repozytoria obrazów (bez zmian względem P1) | 2 |
| `13-s3.tf` | bucket na pliki czatu (z P1, obejście blokady SCP przez `null_resource`) | – |
| `14-secrets.tf` | `random_password` + sekret `zrcwaw-chat/db` w Secrets Manager (usuwany od razu przy destroy) | 11 |
| `15-rds.tf` | PostgreSQL w podsieciach bazy, hasło z `random_password` | – |
| `16-cognito.tf` | pula użytkowników i klient (bez zmian względem P1) | 3 |
| `17-alb.tf` | **wewnętrzny** ALB, dwie target groups (`target_type = instance`), dwa listenery, health checki | 3 |
| `18-ec2.tf` | Launch Templates + Auto Scaling Groups (frontend 1/1/1, backend 2–4), polityka skalowania po CPU, grupy logów | 2 |
| `user-data/*.sh.tftpl` | skrypty startowe instancji: Docker → (backend: hasło z Secrets Manager) → obraz z ECR → kontener | 2, 11 |
| `19-api-gateway.tf` | HTTP API, VPC Link, integracje z listenerami ALB, autoryzator JWT (Cognito), trasy, throttling, logi dostępowe | 3 |
| `20-cloudwatch.tf` | SNS + alarmy (czas odpowiedzi, 5xx) i dashboard: API Gateway, ALB, CPU i liczba instancji backendu | – |
| `21-lambda.tf` | Lambda po wgraniu pliku do bucketu czatu (z P1) | – |
| `22-kms.tf` | własny klucz KMS (`alias/zrcwaw-chat`), usuwany z 7-dniowym oknem | 11 |
| `23-processing-buckets.tf` | bucket wejściowy (SSE-KMS, zdarzenia do EventBridge) i wynikowy (SSE-S3): wersjonowanie, blokada publiczna, lifecycle | 4 |
| `24-dynamodb.tf` | tabela `zrcwaw-chat-files`: klucz `userId` + `fileId`, status i opis plików | 8 |
| `scripts/s3-bucket.ps1` | tworzenie bucketów i usuwanie ich **razem ze wszystkimi wersjami** (wywołuje Terraform) | 4 |
| `push-images.ps1` | budowa i wypchnięcie obrazów do ECR | – |
| `verify-etap1.ps1` | weryfikacja etapu 1 (routing, autoryzacja, pliki czatu, rozkład ruchu, throttling, izolacja, skalowanie) | 2, 3 |
| `verify-etap2.ps1` | weryfikacja etapu 2 (konfiguracja bucketów, upload 4 typów, walidacja, izolacja użytkowników, DynamoDB, KMS, wersjonowanie) | 4, 8, 11 |
| `slow-test.ps1` | test alarmu czasu odpowiedzi (z P1, teraz przez API Gateway) | – |

### Najważniejsze decyzje

- **EC2 zamiast Fargate, ale te same kontenery.** User data instaluje Dockera, pobiera obraz z ECR (ponawia, dopóki obraz nie zostanie wypchnięty)
  i uruchamia kontener. Logi kontenerów → CloudWatch Logs (`/ec2/zrcwaw-chat-backend`, `/ec2/zrcwaw-chat-frontend`, strumień = ID instancji).
- **Jeden wewnętrzny ALB z dwoma listenerami** zamiast dwóch ALB. O ścieżkach decyduje API Gateway (osobna integracja na listener), ALB rozkłada ruch na instancje.
- **Frontend w ASG 1/1/1** – osobna instancja, którą ASG odtworzy po awarii.
- **Health check typu ELB** – instancja, której ALB nie uzna za zdrową, jest wymieniana (10 min na start: Docker + obraz + aplikacja).
- **Skalowanie backendu**: target tracking na średnie CPU 50% (metryki co 1 min – `monitoring { enabled = true }`).
- **Autoryzacja dwa razy**: API Gateway odrzuca zapytania bez ważnego tokena Cognito, zanim dotrą do sieci; backend i tak weryfikuje token sam.
- **Hasło do bazy**: losuje je Terraform, RDS dostaje je przy tworzeniu, backend czyta je z Secrets Manager przy starcie instancji.
  Nie ma go w `terraform.tfvars`, w repo ani w Launch Template (jest tylko w stanie Terraforma, który nie trafia do repo).
- **IMDSv2 z hop limit 2** – kontener Dockera może pobrać poświadczenia roli instancji (zapis plików do S3).

## Wdrożenie

Wszystkie polecenia w PowerShellu, w katalogu `projekt-2/terraform`.

1. **Lab i poświadczenia**: Start Lab → AWS Details → AWS CLI *Show* → skopiuj blok do `C:\Users\<login>\.aws\credentials` →
   `aws sts get-caller-identity`.
2. **`terraform.tfvars`**: skopiuj `terraform.tfvars.example` i wpisz `alert_email`. Linii `db_password` już nie ma.
3. **Inicjalizacja** (pierwszy raz w tym katalogu i po dodaniu dostawcy `random`):
   ```powershell
   terraform init
   ```
4. **Najpierw repozytoria ECR, potem obrazy** – instancje od razu znajdą obraz:
   ```powershell
   terraform apply -target="aws_ecr_repository.backend" -target="aws_ecr_repository.frontend"
   .\push-images.ps1
   ```
   (Docker Desktop musi być uruchomiony.)
5. **Cała infrastruktura**:
   ```powershell
   terraform plan
   terraform apply
   ```
   Trwa ok. 10–15 min (najdłużej RDS i NAT Gateway). Potwierdź mail od SNS (*Subscription Confirmation*).
6. **Poczekaj na instancje** (ok. 5–10 min po apply): EC2 → Target groups → `zrcwaw-chat-backend` / `zrcwaw-chat-frontend` → zakładka *Targets* → `healthy`.
7. **Weryfikacja**:
   ```powershell
   .\verify-etap1.ps1
   .\verify-etap1.ps1 -ScaleTest   # dodatkowo skalowanie (do ~15 min)
   .\verify-etap2.ps1
   ```
8. **Aplikacja w przeglądarce**: `terraform output app_url` – rejestracja, logowanie, czat jak w P1.
9. **Sprzątanie**: `terraform destroy` (ok. 10–15 min).

### Nowa wersja aplikacji na działających instancjach

```powershell
.\push-images.ps1
aws autoscaling start-instance-refresh --auto-scaling-group-name zrcwaw-chat-backend
aws autoscaling start-instance-refresh --auto-scaling-group-name zrcwaw-chat-frontend
```

### Diagnostyka

- **Logi aplikacji**: CloudWatch → Log groups → `/ec2/zrcwaw-chat-backend` (strumień = ID instancji).
- **Logi API Gateway** (kto, jaka trasa, status, błąd autoryzatora): `/aws/apigateway/zrcwaw-chat`.
- **Start instancji** (instalacja Dockera, pobieranie obrazu): EC2 → instancja → *Actions* → *Monitor and troubleshoot* → *Get system log*
  albo *Connect* → *Session Manager* i `sudo cat /var/log/user-data.log`.
- **503 z API Gateway / ALB**: brak zdrowych instancji – zwykle jeszcze startują albo obraz nie został wypchnięty.
