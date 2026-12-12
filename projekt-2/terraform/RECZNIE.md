# Punkt 13 – ręczne odtworzenie infrastruktury w konsoli AWS

Cel: zbudować w AWS Management Console to samo, co tworzy `terraform apply`, uruchomić na tym aplikację,
a potem wszystko ręcznie usunąć – **mierząc czas i licząc kroki**, bo to porównanie jest treścią raportu.

Zasady:
- Infrastruktura z Terraforma musi być **zniszczona** (`terraform state list` pusty), żeby nazwy się nie gryzły.
- Wszystko w regionie **us-east-1 (N. Virginia)** – sprawdź w prawym górnym rogu przed każdym krokiem.
- Nazwy z prefiksem `manual-` – poza repozytoriami ECR, które muszą nazywać się jak w Terraformie,
  żeby działał `push-images.ps1`.
- Przy każdym zasobie zapisz czas (stoper) i liczbę ekranów/kliknięć – tabela na końcu.
- Zrzut ekranu po utworzeniu każdego zasobu.
- Gdy konsola proponuje „utwórz nową rolę IAM” – **nie** – Learner Lab odrzuci; zawsze wybieraj istniejącą `LabRole`.
- Kolejność jest ta sama, co numeracja plików `1x-*.tf` (zależności).

Ustal na początku: hasło do bazy (min. 8 znaków) i e-mail na alarmy – te same, co w `terraform.tfvars`.

---

## 0. Przygotowanie (poza pomiarem)

1. Learner Lab → *Start Lab* → klucze do `~/.aws/credentials` → `aws sts get-caller-identity`.
2. Docker Desktop uruchomiony.
3. PowerShell w `projekt-1\terraform`: `terraform state list` → pusto. Jeśli nie – `terraform destroy`.
4. Konsola AWS (link *AWS* w Learner Lab) → region N. Virginia.
5. Start stopera.

---

## 1. Security groups – odpowiednik `10-security-groups.tf`

Konsola → **EC2** → lewe menu *Network & Security → Security Groups* → *Create security group*. Trzy razy:

| Nazwa | Opis | VPC | Inbound rule | Outbound |
|---|---|---|---|---|
| `manual-alb` | HTTP z internetu | default | Custom TCP, port **80**, source `0.0.0.0/0` | zostaw domyślne (all) |
| `manual-ecs` | tylko z ALB | default | Custom TCP **8080**, source: *Custom* → wpisz `manual-alb` (wybierz z listy); druga reguła Custom TCP **3000**, source `manual-alb` | domyślne |
| `manual-rds` | tylko z ECS | default | PostgreSQL **5432**, source `manual-ecs` | domyślne |

Uwaga: `manual-ecs` można utworzyć dopiero po `manual-alb`, `manual-rds` po `manual-ecs` (source musi istnieć).

## 2. ECR – odpowiednik `11-ecr.tf`

Konsola → **ECR** → *Private registry → Repositories → Create repository*:
- nazwa `zrcwaw-chat-backend`, reszta domyślna (Mutable, scan off) → Create,
- nazwa `zrcwaw-chat-frontend` → Create.

Potem w PowerShellu (`projekt-1\terraform`): `.\push-images.ps1` – wypchnie obrazy do ręcznie utworzonych repozytoriów. Zanotuj adresy obrazów (`…/zrcwaw-chat-backend:latest`).

## 3. S3 – odpowiednik `12-s3.tf`

Konsola → **S3** → *Create bucket*:
- nazwa `manual-chat-media-085178122012` (globalnie unikalna),
- *Block all public access* – zaznaczone (domyślnie),
- reszta domyślna → Create.

Do raportu: tu ręcznie nie ma problemu z object lock – SCP blokuje tylko *odczyt* tej konfiguracji przez API, którego konsola przy tworzeniu nie robi (a Terraform robi).

## 4. RDS – odpowiednik `13-rds.tf` (najdłuższy krok, ~10 min tworzenia)

Konsola → **RDS** → *Databases → Create database*:
- **Full configuration** (dawniej *Standard create*), engine **PostgreSQL**, wersja **16.x**,
- Templates: **Free tier** (lub Dev/Test),
- DB instance identifier `manual-chat-db`,
- Master username `chat`, *Self managed* password → hasło z tfvars,
- Instance: **db.t3.micro**; Storage: **gp2, 20 GB**, autoscaling off,
- Connectivity: VPC default, *Public access: No*, VPC security group: *Choose existing* → usuń `default`, dodaj `manual-rds`,
- **Additional configuration** (rozwiń!) → *Initial database name*: `chat` ← bez tego baza `chat` nie powstanie i backend padnie,
- Backup: *Enable automated backups* odznacz; *Deletion protection* odznacz,
- **Monitoring**: *Enhanced Monitoring* **odznacz** (wymaga nowej roli IAM – Learner Lab odrzuci i tworzenie bazy się wysypie); Performance/Database Insights wyłączone lub *Standard*,
- Pozostałe: engine **PostgreSQL** (nie Aurora), metoda **Full configuration**, wersja 16.x domyślnie zaznaczona przez konsolę, *Password authentication*, storage autoscaling odznaczony, *Don't connect to an EC2 compute resource*, subnet group *default*, AZ *No preference*, RDS Proxy odznaczony,
- Create database. Baza tworzy się ~10 min – **nie czekaj, przechodź do kroków 5–10**.
- Przed krokiem 11 wróć po adres bazy: RDS → *Databases* → kliknij `manual-chat-db` → zakładka **Connectivity & security**
  na stronie bazy → *Endpoint* (np. `manual-chat-db.xxxx.us-east-1.rds.amazonaws.com`). Pole jest puste, dopóki status nie jest *Available*.

## 5. Cognito – odpowiednik `14-cognito.tf`

Konsola → **Cognito** → *User pools → Create user pool* (nowy kreator):
- Application type: *Single-page application (SPA)*; nazwa aplikacji `manual-chat-frontend`,
- Sign-in identifiers: **Email**; Required attributes: email,
- Create. Potem w utworzonej puli:
  - *Authentication → Sign-in* / *Password policy* → Custom: min **8**, wymagane: małe litery, cyfry; **bez** wielkich liter i symboli; MFA: off,
  - *Authentication → Sign-up* → self-registration enabled, verification przez e-mail (Cognito default),
  - *Applications → App clients → manual-chat-frontend* → Edit: *Authentication flows*: `ALLOW_USER_PASSWORD_AUTH`, `ALLOW_USER_SRP_AUTH`, `ALLOW_REFRESH_TOKEN_AUTH`; *Client secret*: none (SPA ma domyślnie),
  - token validity: access 60 min, id 60 min, refresh 30 dni.
- Zanotuj **User pool ID** (`us-east-1_xxxx`) i **Client ID** – trafią do task definitions.
- Przemianuj pulę na `manual-chat-users` (opcjonalnie; kreator nadaje nazwę sam).

## 6. SNS – odpowiednik `17-cloudwatch.tf` (część 1)

Konsola → **SNS** → *Topics → Create topic*: Standard, nazwa `manual-chat-alerts` → Create.
→ *Create subscription*: protocol Email, endpoint = Twój adres → Create → **kliknij link w mailu**. Zanotuj ARN tematu.

## 7. Target groups – odpowiednik `15-alb.tf` (część 1)

Konsola → **EC2** → *Load Balancing → Target Groups → Create target group*. Dwa razy:

| Nazwa | Target type | Protocol : port | VPC | Health check path |
|---|---|---|---|---|
| `manual-backend` | **IP addresses** | HTTP : **8080** | default | `/actuator/health` |
| `manual-frontend` | **IP addresses** | HTTP : **3000** | default | `/health` |

Health check advanced: interval 30, timeout 5, healthy 2, unhealthy 3. Na ekranie *Register targets* nic nie dodawaj (ECS zrobi to sam) → Create.

## 8. Load balancery – odpowiednik `15-alb.tf` (część 2)

Konsola → **EC2** → *Load Balancers → Create load balancer → Application Load Balancer*. Dwa razy:
- nazwa `manual-backend` / `manual-frontend`, *Internet-facing*, IPv4,
- Network mapping: VPC default, zaznacz **wszystkie** strefy/podsieci,
- Security groups: usuń `default`, dodaj `manual-alb`,
- Listener HTTP:80 → forward do odpowiedniej target group,
- Create. Zanotuj **DNS name** obu (zakładka *Description*).

## 9. CloudWatch Logs – odpowiednik log groups z `16-ecs.tf`

Konsola → **CloudWatch** → *Logs → Log groups → Create log group*:
`/ecs/manual-chat-backend`, `/ecs/manual-chat-frontend` – retencja 1 week. (Dla Lambdy grupa powstanie sama.)

## 10. ECS cluster – odpowiednik `aws_ecs_cluster`

Konsola → **ECS** → *Clusters → Create cluster*: nazwa `manual-chat-cluster`, infrastructure: **AWS Fargate** → Create.

## 11. Task definitions – odpowiednik `aws_ecs_task_definition` ×2

Konsola → **ECS** → *Task definitions → Create new task definition* (formularz, nie JSON):

**backend**
- family `manual-chat-backend`, launch type Fargate, OS Linux/X86_64, CPU **.5 vCPU**, memory **1 GB**,
- Task role: `LabRole`; Task execution role: `LabRole`,
- Container: name `backend`, image = adres z ECR `…/zrcwaw-chat-backend:latest`, port 8080 TCP, Essential,
- Environment variables (dokładnie te z `16-ecs.tf`):

| Klucz | Wartość |
|---|---|
| `SPRING_DATASOURCE_URL` | `jdbc:postgresql://<ENDPOINT RDS z kroku 4>:5432/chat` |
| `SPRING_DATASOURCE_USERNAME` | `chat` |
| `SPRING_DATASOURCE_PASSWORD` | hasło z kroku 4 |
| `CORS_ALLOWED_ORIGINS` | `http://<DNS ALB manual-frontend>` |
| `AUTH_MODE` | `cognito` |
| `FILE_STORAGE_TYPE` | `s3` |
| `AWS_S3_BUCKET` | `manual-chat-media-085178122012` |
| `AWS_REGION` | `us-east-1` |
| `COGNITO_USER_POOL_ID` | z kroku 5 |
| `COGNITO_CLIENT_ID` | z kroku 5 |

- Logging: *Use log collection* → awslogs, group `/ecs/manual-chat-backend`, region us-east-1, stream prefix `ecs` → Create.

**frontend**
- family `manual-chat-frontend`, CPU **.25 vCPU**, memory **.5 GB**, role LabRole ×2,
- Container `frontend`, image `…/zrcwaw-chat-frontend:latest`, port 3000,
- Env: `PORT=3000`, `API_BASE_URL=http://<DNS ALB manual-backend>`, `AUTH_MODE=cognito`, `COGNITO_USER_POOL_ID`, `COGNITO_CLIENT_ID`, `COGNITO_REGION=us-east-1`,
- Logging → `/ecs/manual-chat-frontend`.

To jest krok, w którym ręczne podejście boli najbardziej – ~16 wartości przepisywanych z innych ekranów; każda literówka = kontener, który nie wstaje. Zanotuj, ile razy wracałeś po jakąś wartość.

## 12. Serwisy ECS – odpowiednik `aws_ecs_service` ×2

ECS → cluster `manual-chat-cluster` → *Services → Create*. Dwa razy:
- Compute: Launch type **Fargate**,
- Task definition: `manual-chat-backend` (latest), service name `manual-chat-backend`, desired tasks **1**,
- Networking: VPC default, wszystkie podsieci, security group: usuń default, dodaj `manual-ecs`, **Public IP: on**,
- Load balancing: Application Load Balancer → *Use an existing* `manual-backend`, listener 80, target group `manual-backend` (existing),
- Create. To samo dla frontendu (port 3000, ALB/TG `manual-frontend`).

Po 2–3 min: oba serwisy *1/1 running*, Target Groups → *healthy*. Otwórz `http://<DNS ALB manual-frontend>` → rejestracja → wiadomość ze zdjęciem.

## 13. Lambda – odpowiednik `18-lambda.tf`

Konsola → **Lambda** → *Create function → Author from scratch*:
- nazwa `manual-chat-media-processor`, runtime **Python 3.12**, architecture x86_64,
- Permissions → *Change default execution role → Use an existing role* → `LabRole`,
- Create. Potem:
  - *Code*: wklej zawartość `terraform/lambda/handler.py` do `lambda_function.py`, **Deploy**; *Runtime settings → Edit → Handler*: `lambda_function.handler`,
  - *Configuration → General → Timeout*: 30 s,
  - *Configuration → Environment variables*: `SNS_TOPIC_ARN` = ARN z kroku 6,
  - *Add trigger* → S3 → bucket `manual-chat-media-…`, event type *All object create events*, potwierdź rekursję → Add.
- Test: wyślij zdjęcie w czacie → S3 → obiekt → *Tags* → `processed=true`; Lambda → *Monitor → Logs*.

## 14. Alarm CloudWatch – odpowiednik `17-cloudwatch.tf` (część 2)

Konsola → **CloudWatch** → *Alarms → Create alarm → Select metric*:
- ApplicationELB → *Per AppELB, per TG Metrics* → wybierz `manual-backend` LB + `manual-backend` TG → metryka **TargetResponseTime**,
- Statistic **Average**, Period **1 minute**,
- Threshold: Static, **Greater > 2**; Additional config: datapoints 1 of 1, *Treat missing data as good (not breaching)*,
- Notification: *In alarm* → `manual-chat-alerts`; dodaj drugą notyfikację *OK* → ten sam temat,
- nazwa `manual-chat-backend-slow-responses` → Create.

(Alarm 5xx i dashboard – opcjonalne, w Terraformie były dodatkiem.)

Test: w PowerShellu
```
.\slow-test.ps1 -Email twoj@mail.pl -Password Haslo -BackendUrl http://<DNS ALB manual-backend> -ClientId <Client ID z kroku 5>
```
→ po 1–3 min alarm *In alarm* + mail.

## 15. Stop stopera – infrastruktura ręczna gotowa

Zrzuty: działający czat, lista serwisów ECS, alarm. Zanotuj czas całkowity.

---

## 16. Ręczne sprzątanie (też mierz czas!)

Kolejność odwrotna do tworzenia – AWS odmówi usunięcia zasobu, od którego coś zależy:
1. ECS → serwisy: *Update* → desired 0 → potem *Delete* (×2); cluster → Delete.
2. ECS → Task definitions → każdą rewizję *Deregister* → potem *Delete*.
3. EC2 → Load Balancers → Delete (×2); Target Groups → Delete (×2).
4. RDS → `manual-chat-db` → *Actions → Delete* → odznacz final snapshot, zaznacz potwierdzenie → wpisz `delete me`. (~5 min)
5. Lambda → Delete (trigger zniknie sam).
6. S3 → bucket → **Empty** (wpisz `permanently delete`) → potem **Delete** (wpisz nazwę).
7. ECR → repozytoria → Delete (zaznacz usunięcie obrazów).
8. Cognito → user pool → Delete (wpisz nazwę).
9. CloudWatch → alarm → Delete; Log groups → Delete (×3, w tym `/aws/lambda/…`).
10. SNS → subskrypcja → Delete; topic → Delete.
11. EC2 → Security Groups → `manual-rds`, `manual-ecs`, `manual-alb` – w tej kolejności (odwrotnej do zależności).
12. Kontrola: ECS, RDS, EC2 → Load Balancers – puste. *End Lab*.

Dla porównania: Terraform robi to jedną komendą w ~6 minut.

---

## Tabela do raportu

| Czynność | Terraform | Ręcznie |
|---|---|---|
| Utworzenie całości | `terraform apply` → `yes`: 1 polecenie, ~10 min (czekanie na RDS) | ___ ekranów, ___ min |
| Wartości przepisywane ręcznie między zasobami (endpointy, ID, ARN) | 0 – referencje w kodzie | ___ (ok. 16 w task definitions + 2 w alarmie + 1 w Lambdzie) |
| Błędy/literówki wymagające poprawki | ___ | ___ |
| Usunięcie całości | `terraform destroy` → `yes`, ~6 min | ___ kroków, ___ min |
| Powtórzenie od zera | identyczny wynik, bez wysiłku | od nowa to samo |
| Dokumentacja infrastruktury | sam kod w repo | zrzuty ekranu / notatki |
| Kontrola zmian (kto, co, kiedy) | git | CloudTrail / brak |
| Wykrywanie ręcznych zmian („drift”) | `terraform plan` | brak |
