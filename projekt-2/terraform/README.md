# Objaśnienie plików w `terraform/` – linijka po linijce

Terraform wczytuje **wszystkie pliki `*.tf` z tego katalogu** i skleja je w jedną konfigurację.
Nazwy i prefiksy numeryczne służą tylko czytelności (`0x-` konfiguracja Terraforma, `1x-` zasoby AWS
w kolejności zależności). Składnia to HCL (HashiCorp Configuration Language).

Podstawowe bloki, które się powtarzają:

| Blok | Znaczenie |
|---|---|
| `terraform { }` | ustawienia samego Terraforma (wersja, wymagane wtyczki) |
| `provider "aws" { }` | konfiguracja wtyczki rozmawiającej z AWS |
| `variable "x" { }` | parametr wejściowy; w kodzie używany jako `var.x` |
| `data "typ" "nazwa" { }` | **odczyt** istniejącego zasobu; w kodzie `data.typ.nazwa.atrybut` |
| `resource "typ" "nazwa" { }` | zasób do **utworzenia**; w kodzie `typ.nazwa.atrybut` |
| `locals { }` | zmienne pomocnicze liczone z innych wartości; `local.x` |
| `output "x" { }` | wartość wypisywana po `apply` |
| `"${...}"` | interpolacja – wstawienie wartości do napisu |
| `depends_on` | jawna kolejność tworzenia (Terraform sam wykrywa zależności z referencji, `depends_on` dodaje się, gdy zależność nie wynika z referencji) |

---

## `00-providers.tf`

```hcl
terraform {
  required_version = ">= 1.5"            # minimalna wersja binarki terraform
  required_providers {
    aws = {                               # wtyczka do AWS
      source  = "hashicorp/aws"           # skąd pobrać (registry.terraform.io/hashicorp/aws)
      version = "~> 5.0"                  # dowolna 5.x (nie 6.x) – ">= 5.0, < 6.0"
    }
    archive = {                           # wtyczka pakująca pliki do zip (dla Lambdy)
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
    null = {                              # wtyczka z null_resource (obejście S3 w 12-s3.tf)
      source  = "hashicorp/null"
      version = "~> 3.2"
    }
  }
}

provider "aws" {
  region = var.aws_region                 # region z 01-variables.tf (us-east-1)
  default_tags {                          # tagi doklejane do KAŻDEGO zasobu
    tags = {
      Project   = var.project_name        # "zrcwaw-chat" – filtr w konsoli AWS
      ManagedBy = "terraform"             # oznaczenie, że zasób jest z Terraforma (przydatne w pkt 13)
    }
  }
}
```

Poświadczenia nie są tu podane celowo – provider `aws` sam czyta `~/.aws/credentials` i `~/.aws/config`,
czyli dane wklejone z Learner Lab (punkt 4 zadania).

---

## `01-variables.tf`

Każdy blok `variable` to jeden parametr. `description` – opis, `type` – typ, `default` – wartość,
gdy nie podano innej; zmienna **bez** `default` musi dostać wartość z `terraform.tfvars`.

| Zmienna | Default | Po co |
|---|---|---|
| `aws_region` | `us-east-1` | region; Learner Lab działa tylko w `us-east-1` i `us-west-2` |
| `project_name` | `zrcwaw-chat` | prefiks nazw wszystkich zasobów (`${var.project_name}-backend` itd.) |
| `image_tag` | `latest` | tag obrazu Dockera w ECR, który uruchamia ECS |
| `db_username` | `chat` | login do RDS |
| `db_password` | – (**wymagane**) | hasło do RDS; `sensitive = true` ukrywa je w wydrukach planu |
| `alert_email` | – (**wymagane**) | adres na powiadomienia SNS |
| `response_time_threshold_seconds` | `2` | próg alarmu czasu odpowiedzi |

---

## `02-data.tf`

Bloki `data` niczego nie tworzą – pobierają ID rzeczy, które już są w koncie.

```hcl
data "aws_iam_role" "lab" { name = "LabRole" }
```
Gotowa rola Learner Lab. Learner Lab **nie pozwala tworzyć ról IAM**, więc wszędzie, gdzie AWS wymaga roli
(ECS, Lambda), podajemy `data.aws_iam_role.lab.arn`.

```hcl
data "aws_vpc" "default" { default = true }
```
Domyślny VPC konta (sieć wirtualna). Oszczędza budowania własnej sieci.

```hcl
data "aws_subnets" "default" {
  filter { name = "vpc-id"  values = [data.aws_vpc.default.id] }
}
```
Lista podsieci tego VPC (w us-east-1 jest ich 6, po jednej na strefę dostępności). Używana przez ALB, ECS i RDS.

```hcl
data "aws_caller_identity" "current" {}
```
Numer konta AWS (`account_id`) – potrzebny do unikalnej nazwy bucketa S3.

---

## `03-outputs.tf`

Każdy `output "nazwa" { value = ... }` to wartość wypisywana po `apply` i na `terraform output`.
Wypisujemy: `frontend_url`, `backend_url` (DNS obu ALB z `http://`), adresy repozytoriów ECR,
nazwę bucketa, endpoint RDS, ID puli i klienta Cognito oraz link do dashboardu CloudWatch.
Nie wpływają na infrastrukturę – to „wyjścia” do przeczytania przez człowieka lub skrypt.

---

## `10-security-groups.tf`

Security group = zapora sieciowa przypinana do zasobu. `ingress` = ruch przychodzący, `egress` = wychodzący.
`protocol = "-1"` z portami `0` = dowolny ruch. `cidr_blocks = ["0.0.0.0/0"]` = cały internet.
`security_groups = [inna_sg.id]` = tylko ruch od zasobów z tamtą grupą.

| Zasób | Wpuszcza | Skąd |
|---|---|---|
| `aws_security_group.alb` | TCP 80 | z internetu |
| `aws_security_group.ecs` | TCP 8080 i 3000 | tylko z `alb` |
| `aws_security_group.rds` | TCP 5432 | tylko z `ecs` |

Każda ma `egress` na wszystko (kontenery muszą pobrać obraz z ECR, backend musi dojść do RDS i S3).
`vpc_id = data.aws_vpc.default.id` – grupa musi należeć do VPC.

---

## `11-ecr.tf`

```hcl
resource "aws_ecr_repository" "backend" {
  name         = "${var.project_name}-backend"   # zrcwaw-chat-backend
  force_delete = true                            # destroy usuwa repo nawet, gdy są w nim obrazy
  image_scanning_configuration { scan_on_push = false }   # bez skanowania podatności (zbędne, wolniejsze)
}
```
To samo dla `frontend`. ECR = prywatny rejestr obrazów Dockera; `push-images.ps1` wypycha tu obrazy,
a ECS je stąd pobiera. Adres repozytorium (`repository_url`) jest używany w `16-ecs.tf`.

---

## `12-s3.tf`

**Obejście ograniczenia Learner Lab.** Standardowy zasób `aws_s3_bucket` po utworzeniu bucketa odczytuje jego
konfigurację object lock (`s3:GetBucketObjectLockConfiguration`), a polityka SCP konta Learner Lab jawnie tego
zabrania – `apply` kończył się `AccessDenied`, mimo że bucket powstał. Dlatego bucket tworzy AWS CLI uruchamiane
przez Terraform, a reszta odwołuje się do niego przez `data`, które object locka nie czyta.

```hcl
locals {
  media_bucket_name = "${var.project_name}-media-${data.aws_caller_identity.current.account_id}"
}
```
Nazwa bucketa jest globalnie unikalna w całym AWS, stąd doklejony numer konta. `locals` – bo nazwa jest
używana w kilku miejscach niżej.

```hcl
resource "null_resource" "media_bucket" {
  triggers = { bucket = local.media_bucket_name  region = var.aws_region }   # zmiana triggera = ponowne wykonanie
  provisioner "local-exec" {                                                 # przy tworzeniu:
    command = "aws s3api head-bucket --bucket ... >nul 2>&1 || aws s3api create-bucket --bucket ... --region ..."
    #          ^ czy istnieje? (błąd = nie)        ^ jeśli nie -> utwórz   (składnia cmd.exe / Windows)
  }
  provisioner "local-exec" {                                                 # przy destroy:
    when    = destroy
    command = "aws s3 rb s3://${self.triggers.bucket} --force --region ..."  # usuń bucket z zawartością
  }
}
```
`null_resource` = zasób, który sam nic nie tworzy; jest nośnikiem dla provisionerów (komend lokalnych).
`self.triggers.bucket` – w provisionerze destroy wolno odwoływać się tylko do `self`.

```hcl
data "aws_s3_bucket" "media" {
  bucket     = local.media_bucket_name
  depends_on = [null_resource.media_bucket]   # odczyt dopiero PO utworzeniu
}
```
Dostarcza `.id`, `.bucket`, `.arn` dla ECS (`16-`), Lambdy (`18-`) i outputów (`03-`).

```hcl
resource "aws_s3_bucket_public_access_block" "media" {
  bucket = data.aws_s3_bucket.media.id
  block_public_acls = true  block_public_policy = true
  ignore_public_acls = true  restrict_public_buckets = true
}
```
Cztery przełączniki blokujące jakikolwiek publiczny dostęp – standard bezpieczeństwa; pliki serwuje backend.
Ten zasób ma własne API (`PutPublicAccessBlock`), więc działa mimo obejścia.

---

## `13-rds.tf`

```hcl
resource "aws_db_subnet_group" "main" {
  name       = "${var.project_name}-db"
  subnet_ids = data.aws_subnets.default.ids    # RDS wymaga podsieci w >= 2 strefach
}

resource "aws_db_instance" "postgres" {
  identifier        = "${var.project_name}-db"  # nazwa instancji w konsoli
  engine            = "postgres"
  engine_version    = "16"                      # najnowsza 16.x
  instance_class    = "db.t3.micro"             # najmniejsza/najtańsza
  allocated_storage = 20                        # GB dysku
  storage_type      = "gp2"
  db_name  = "chat"                             # nazwa bazy tworzonej przy starcie
  username = var.db_username
  password = var.db_password
  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.rds.id]   # zapora: tylko z ECS
  publicly_accessible    = false                # brak publicznego IP
  skip_final_snapshot     = true                # destroy bez robienia snapshotu
  backup_retention_period = 0                   # bez automatycznych backupów
  deletion_protection     = false               # destroy może usunąć
  apply_immediately       = true                # zmiany od razu, nie w oknie serwisowym
}
```
Cztery ostatnie to ustawienia „studenckie” – w produkcji byłyby odwrotne; tu chodzi o szybki `destroy`.
`aws_db_instance.postgres.address` (host) i `.db_name` są wstawiane do `SPRING_DATASOURCE_URL` w `16-ecs.tf`.

---

## `14-cognito.tf`

```hcl
resource "aws_cognito_user_pool" "users" {
  name = "${var.project_name}-users"
  username_attributes      = ["email"]   # loginem jest e-mail
  auto_verified_attributes = ["email"]   # Cognito sam wysyła kod weryfikacyjny na e-mail
  password_policy {                      # min. 8 znaków, mała litera i cyfra; bez wymogu symboli/wielkich
    minimum_length = 8  require_lowercase = true  require_numbers = true
    require_symbols = false  require_uppercase = false
  }
  account_recovery_setting {             # reset hasła przez zweryfikowany e-mail
    recovery_mechanism { name = "verified_email"  priority = 1 }
  }
}
```
User pool = baza kont użytkowników. Odpowiada za rejestrację, logowanie, wydawanie tokenów JWT.

```hcl
resource "aws_cognito_user_pool_client" "frontend" {
  name         = "${var.project_name}-frontend"
  user_pool_id = aws_cognito_user_pool.users.id
  generate_secret = false                # aplikacja w przeglądarce nie utrzyma sekretu
  explicit_auth_flows = ["ALLOW_USER_PASSWORD_AUTH", "ALLOW_USER_SRP_AUTH", "ALLOW_REFRESH_TOKEN_AUTH"]
                                         # logowanie hasłem, logowanie SRP (bezpieczniejsze), odświeżanie tokenu
  access_token_validity  = 60            # ważność tokenów: 60 minut...
  id_token_validity      = 60
  refresh_token_validity = 30            # ...i 30 dni dla refresh tokenu
  token_validity_units { access_token = "minutes"  id_token = "minutes"  refresh_token = "days" }
}
```
Klient = „aplikacja”, która ma prawo logować użytkowników w tej puli. Jego `id` trafia do frontendu
(`COGNITO_CLIENT_ID`), a `user_pool_id` do backendu, który weryfikuje tokeny.

---

## `15-alb.tf`

Dla backendu i frontendu identyczny komplet trzech zasobów:

```hcl
resource "aws_lb" "backend" {
  name               = "${var.project_name}-backend"
  load_balancer_type = "application"           # ALB = warstwa 7 (HTTP), zna ścieżki i nagłówki
  security_groups    = [aws_security_group.alb.id]
  subnets            = data.aws_subnets.default.ids   # ALB wymaga >= 2 podsieci
}
```
Load balancer = publiczny adres DNS, który przyjmuje ruch i przekazuje go do kontenerów.

```hcl
resource "aws_lb_target_group" "backend" {
  name        = "${var.project_name}-backend"
  port        = 8080                   # port kontenera backendu (frontend: 3000)
  protocol    = "HTTP"
  target_type = "ip"                   # Fargate rejestruje się adresem IP, nie instancją EC2
  vpc_id      = data.aws_vpc.default.id
  health_check {
    path                = "/actuator/health"   # frontend: "/health"
    matcher             = "200"                # zdrowy = HTTP 200
    interval            = 30                   # co 30 s
    timeout             = 5
    healthy_threshold   = 2                    # 2 sukcesy -> healthy
    unhealthy_threshold = 3                    # 3 porażki -> unhealthy
  }
}
```
Target group = lista „celów” (kontenerów) plus reguła sprawdzania, czy żyją. ECS sam dopisuje tu IP uruchomionych zadań.

```hcl
resource "aws_lb_listener" "backend" {
  load_balancer_arn = aws_lb.backend.arn
  port     = 80                        # nasłuch na HTTP 80
  protocol = "HTTP"
  default_action { type = "forward"  target_group_arn = aws_lb_target_group.backend.arn }
}
```
Listener = „na porcie 80 przekazuj wszystko do tej target group”. Bez HTTPS, bo certyfikat wymagałby własnej domeny.

Dwa osobne ALB, bo zadanie wymaga niezależnego hostowania backendu i frontendu (pkt 2 i 9).

---

## `16-ecs.tf`

```hcl
resource "aws_ecs_cluster" "main" { name = "${var.project_name}-cluster" }
```
Klaster = logiczna grupa serwisów. Przy Fargate nie ma w nim żadnych maszyn – to tylko „folder”.

```hcl
resource "aws_cloudwatch_log_group" "backend" {
  name              = "/ecs/${var.project_name}-backend"
  retention_in_days = 7                # logi starsze niż 7 dni są kasowane
}
```
(+ identyczna dla `frontend`). Tu trafia stdout kontenerów.

```hcl
locals {
  backend_url  = "http://${aws_lb.backend.dns_name}"
  frontend_url = "http://${aws_lb.frontend.dns_name}"
}
```
Zmienne pomocnicze – adresy obu ALB, użyte niżej do CORS i `API_BASE_URL`.

```hcl
resource "aws_ecs_task_definition" "backend" {
  family                   = "${var.project_name}-backend"   # nazwa; każda zmiana tworzy nową „rewizję”
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"        # każde zadanie dostaje własny interfejs sieciowy i IP (wymóg Fargate)
  cpu                      = 512             # 0,5 vCPU
  memory                   = 1024            # 1 GB (Spring Boot potrzebuje więcej niż Node)
  execution_role_arn       = data.aws_iam_role.lab.arn   # rola dla ECS: pobranie obrazu z ECR, zapis logów
  task_role_arn            = data.aws_iam_role.lab.arn   # rola dla APLIKACJI w kontenerze: dostęp do S3, Cognito

  container_definitions = jsonencode([{     # ECS chce JSON; jsonencode zamienia strukturę HCL na JSON
    name      = "backend"
    image     = "${aws_ecr_repository.backend.repository_url}:${var.image_tag}"   # obraz z ECR
    essential = true                         # jak ten kontener padnie, całe zadanie pada
    portMappings = [{ containerPort = 8080, protocol = "tcp" }]
    environment = [                          # zmienne środowiskowe = to samo co w docker-compose.yml
      { name = "SPRING_DATASOURCE_URL",      value = "jdbc:postgresql://${aws_db_instance.postgres.address}:5432/${aws_db_instance.postgres.db_name}" },
      { name = "SPRING_DATASOURCE_USERNAME", value = var.db_username },
      { name = "SPRING_DATASOURCE_PASSWORD", value = var.db_password },
      { name = "CORS_ALLOWED_ORIGINS",       value = local.frontend_url },   # przeglądarka z frontendu może wołać backend
      { name = "FILE_STORAGE_TYPE",          value = "local" },              # do czasu implementacji S3 (pkt 7)
      { name = "FILE_STORAGE_DIR",           value = "/tmp/files" },
      { name = "AWS_S3_BUCKET",              value = data.aws_s3_bucket.media.bucket },
      { name = "AWS_REGION",                 value = var.aws_region },
      { name = "COGNITO_USER_POOL_ID",       value = aws_cognito_user_pool.users.id },
      { name = "COGNITO_CLIENT_ID",          value = aws_cognito_user_pool_client.frontend.id },
    ]
    logConfiguration = {                     # stdout -> CloudWatch Logs
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.backend.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "ecs"
      }
    }
  }])
}
```
Task definition = „przepis na uruchomienie kontenera”. To tutaj zbiegają się wszystkie pozostałe pliki
(adres RDS, bucket, Cognito, ALB) – dlatego Terraform tworzy ją dopiero, gdy tamte zasoby istnieją.

```hcl
resource "aws_ecs_service" "backend" {
  name            = "${var.project_name}-backend"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.backend.arn
  launch_type     = "FARGATE"
  desired_count   = 1                            # utrzymuj 1 działającą kopię
  network_configuration {
    subnets          = data.aws_subnets.default.ids
    security_groups  = [aws_security_group.ecs.id]
    assign_public_ip = true                      # domyślny VPC nie ma NAT -> bez publicznego IP kontener nie pobrałby obrazu z ECR
  }
  load_balancer {                                # zarejestruj zadanie w target group ALB
    target_group_arn = aws_lb_target_group.backend.arn
    container_name   = "backend"
    container_port   = 8080
  }
  depends_on = [aws_lb_listener.backend]         # AWS odrzuca serwis, jeśli target group nie ma jeszcze listenera
}
```
Serwis = „pilnuj, żeby zawsze działała 1 kopia tej task definition, i wpinaj ją do ALB”.
Gdy zadanie padnie (albo nie ma obrazu w ECR), serwis uruchamia je ponownie.

Frontend: to samo z `cpu = 256`, `memory = 512`, portem 3000 i zmiennymi
`PORT`, `API_BASE_URL = local.backend_url` (adres backendu dla przeglądarki) oraz `COGNITO_*`.

---

## `17-cloudwatch.tf`

```hcl
resource "aws_sns_topic" "alerts" { name = "${var.project_name}-alerts" }
```
SNS topic = kanał powiadomień. Alarm publikuje do niego komunikat, subskrybenci go dostają.

```hcl
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}
```
Subskrypcja e-mail. AWS wysyła mail „Subscription Confirmation” – **bez kliknięcia linku powiadomienia nie dochodzą**.

```hcl
resource "aws_cloudwatch_metric_alarm" "backend_response_time" {
  alarm_name          = "${var.project_name}-backend-slow-responses"
  namespace           = "AWS/ApplicationELB"         # metryki load balancera
  metric_name         = "TargetResponseTime"         # czas od wysłania żądania do kontenera do odpowiedzi
  statistic           = "Average"                    # średnia...
  period              = 60                           # ...z 60 sekund
  evaluation_periods  = 1                            # 1 okres wystarczy
  threshold           = var.response_time_threshold_seconds   # > 2 s
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"               # brak ruchu = OK, nie alarm
  dimensions = {                                     # KTÓREGO load balancera i target group dotyczy
    LoadBalancer = aws_lb.backend.arn_suffix
    TargetGroup  = aws_lb_target_group.backend.arn_suffix
  }
  alarm_actions = [aws_sns_topic.alerts.arn]         # przy przejściu w ALARM -> SNS -> mail
  ok_actions    = [aws_sns_topic.alerts.arn]         # przy powrocie do OK -> też mail
}
```
To jest alarm wymagany przez pkt 10. Metryka `TargetResponseTime` jest mierzona przez ALB automatycznie
dla każdego żądania – nie trzeba nic instrumentować w kodzie.

`aws_cloudwatch_metric_alarm.backend_5xx` – ten sam schemat, metryka `HTTPCode_Target_5XX_Count`,
`statistic = "Sum"`, próg 5 błędów na minutę. Dodatkowy, nie wymagany.

`aws_cloudwatch_dashboard.main` – `dashboard_body = jsonencode({ widgets = [...] })`: trzy wykresy
(czas odpowiedzi, liczba żądań, CPU/RAM backendu), każdy z pozycją `x, y, width, height` na siatce 24 kolumn
i listą metryk `[namespace, metric, dimensionName, dimensionValue, ...]`. Dodatkowy – gotowy zrzut do raportu.

---

## `18-lambda.tf`

```hcl
data "archive_file" "media_processor" {
  type        = "zip"
  source_file = "${path.module}/lambda/handler.py"      # path.module = katalog z plikami .tf
  output_path = "${path.module}/media_processor.zip"
}
```
Lambda przyjmuje kod jako zip. Ten blok pakuje `handler.py` przy każdym `plan`/`apply`
(stąd `media_processor.zip` na dysku – zawiera dokładnie jeden plik: `handler.py`).

```hcl
resource "aws_cloudwatch_log_group" "lambda" {
  name              = "/aws/lambda/${var.project_name}-media-processor"   # nazwa narzucona przez konwencję Lambdy
  retention_in_days = 7
}
```

```hcl
resource "aws_lambda_function" "media_processor" {
  function_name    = "${var.project_name}-media-processor"
  role             = data.aws_iam_role.lab.arn           # LabRole – Learner Lab
  runtime          = "python3.12"
  handler          = "handler.handler"                   # plik handler.py, funkcja handler()
  filename         = data.archive_file.media_processor.output_path
  source_code_hash = data.archive_file.media_processor.output_base64sha256   # zmiana kodu -> Terraform wie, że trzeba wgrać nowy zip
  timeout          = 30                                  # sekund
  environment { variables = { SNS_TOPIC_ARN = aws_sns_topic.alerts.arn } }   # do powiadomień z kodu
  depends_on = [aws_cloudwatch_log_group.lambda]         # log group najpierw, żeby Lambda nie utworzyła własnej bez retencji
}
```

```hcl
resource "aws_lambda_permission" "allow_s3" {
  statement_id  = "AllowExecutionFromS3"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.media_processor.function_name
  principal     = "s3.amazonaws.com"                     # KTO może wywołać: usługa S3
  source_arn    = data.aws_s3_bucket.media.arn           # ale tylko ten bucket
}
```
Lambda domyślnie nie pozwala nikomu się wywołać – to nadaje prawo usłudze S3.

```hcl
resource "aws_s3_bucket_notification" "media_uploaded" {
  bucket = data.aws_s3_bucket.media.id
  lambda_function {
    lambda_function_arn = aws_lambda_function.media_processor.arn
    events              = ["s3:ObjectCreated:*"]         # każdy nowy obiekt (PUT, POST, multipart, copy)
  }
  depends_on = [aws_lambda_permission.allow_s3]          # bez uprawnienia AWS odrzuci notyfikację
}
```
Spięcie: nowy plik w buckecie → S3 wywołuje Lambdę z informacją o pliku.

---

## `lambda/handler.py`

```python
import json, os, urllib.parse
import boto3                                   # AWS SDK dla Pythona – dostępne w Lambdzie bez instalacji

s3  = boto3.client("s3")
sns = boto3.client("sns")
LARGE_FILE_BYTES = 5 * 1024 * 1024             # 5 MB
SNS_TOPIC_ARN = os.environ.get("SNS_TOPIC_ARN")   # z environment w 18-lambda.tf

def handler(event, context):                   # punkt wejścia – "handler.handler" w Terraformie
    results = []
    for record in event.get("Records", []):    # S3 może wysłać kilka zdarzeń naraz
        bucket = record["s3"]["bucket"]["name"]
        key = urllib.parse.unquote_plus(record["s3"]["object"]["key"])   # klucz jest URL-encoded
        head = s3.head_object(Bucket=bucket, Key=key)                     # metadane bez pobierania zawartości
        info = {"bucket": bucket, "key": key, "size": head.get("ContentLength"), "contentType": head.get("ContentType")}
        print("Uploaded file:", json.dumps(info))                        # print -> CloudWatch Logs
        s3.put_object_tagging(Bucket=bucket, Key=key,                    # oznacz obiekt tagiem processed=true
                              Tagging={"TagSet": [{"Key": "processed", "Value": "true"}]})
        if SNS_TOPIC_ARN and info["size"] and info["size"] > LARGE_FILE_BYTES:
            sns.publish(TopicArn=SNS_TOPIC_ARN, Subject="Duzy plik w czacie", Message=json.dumps(info, indent=2))
        results.append(info)
    return {"processed": len(results), "files": results}
```
Uprawnienia do `head_object`, `put_object_tagging` i `sns.publish` daje LabRole.

---

## `.terraform.lock.hcl` (generowany przez `terraform init`)

```hcl
provider "registry.terraform.io/hashicorp/aws" {
  version     = "5.100.0"      # dokładna wersja, jaką init pobrał (spełnia "~> 5.0")
  constraints = "~> 5.0"       # ograniczenie z 00-providers.tf
  hashes = [ "h1:...", "zh:..." ]   # sumy kontrolne paczek dla różnych systemów – ochrona przed podmianą
}
```
(to samo dla `archive` 2.8.1 i `null` 3.2.x). Odpowiednik `package-lock.json` z Node: każdy, kto zrobi `init` z tym plikiem,
dostanie identyczne wersje wtyczek. **Commitować.** Nie edytować ręcznie.

## `.terraform/` (generowany przez `terraform init`)

Pobrane binarki wtyczek (`providers/registry.terraform.io/hashicorp/aws/5.100.0/...`). Kilkaset MB.
Nie commitować (jest w `.gitignore`); `init` odtwarza.

## `terraform.tfvars` (Twój, nie commitowany)

```hcl
db_password = "..."    # wartość dla variable "db_password"
alert_email = "..."    # wartość dla variable "alert_email"
```
Składnia `nazwa = wartość`. Terraform czyta ten plik automatycznie (po nazwie). Zawiera hasło, dlatego
jest w `.gitignore`; w repo jest `terraform.tfvars.example` jako wzór.

## `terraform.tfstate` (powstaje po pierwszym `apply`)

JSON z listą wszystkich zasobów, które Terraform utworzył, z ich ID i atrybutami. Na tej podstawie `plan`
liczy różnice, a `destroy` wie, co usuwać. Zawiera hasło bazy – nie commitować, **nie kasować** dopóki
infrastruktura istnieje (bez state Terraform „zapomina” o zasobach i trzeba by je usuwać ręcznie).

## `media_processor.zip` (generowany)

Spakowany `lambda/handler.py` – produkt `data "archive_file"`. Odtwarzany przy każdym `plan`/`apply`.

---

## `push-images.ps1` (skrypt PowerShell, poza Terraformem)

```powershell
param([string]$Tag = "latest")                 # parametr: tag obrazu; domyślnie "latest"
$ErrorActionPreference = "Stop"               # każdy błąd przerywa skrypt (zamiast lecieć dalej)

$region    = "us-east-1"
$accountId = (aws sts get-caller-identity --query Account --output text)   # numer konta z AWS CLI
$registry  = "$accountId.dkr.ecr.$region.amazonaws.com"                    # adres rejestru ECR

Write-Host "Logowanie do ECR: $registry"
aws ecr get-login-password --region $region | docker login --username AWS --password-stdin $registry
#   ^ CLI generuje hasło tymczasowe (12 h)     ^ Docker loguje się nim do ECR (login zawsze "AWS")

$projectDir = Resolve-Path (Join-Path $PSScriptRoot "..")   # katalog projekt-1 (o poziom wyżej niż skrypt)

foreach ($module in @("backend", "frontend")) {
    $image = "$registry/zrcwaw-chat-${module}:$Tag"          # np. 0851...:latest
    Write-Host "Buduje $module -> $image"
    docker build --platform linux/amd64 -t $image (Join-Path $projectDir $module)
    #   ^ ten sam Dockerfile co w compose; --platform wymusza architekturę x86, na której działa Fargate
    docker push $image                                        # wysyłka do ECR
}

Write-Host "Gotowe. ..."   # podpowiedź, jak wymusić nowe wdrożenie, gdy serwisy już działają:
#   aws ecs update-service --cluster ... --service ... --force-new-deployment
```
Terraform tworzy puste repozytoria ECR; ten skrypt je napełnia. Trzeba go uruchomić po każdym `apply`,
bo `destroy` usuwa repozytoria razem z obrazami. Nazwy repozytoriów (`zrcwaw-chat-backend/-frontend`)
muszą się zgadzać z `11-ecr.tf`.
