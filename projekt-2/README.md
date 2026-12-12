## Architektura

```
projekt-1/
├── backend/            Spring Boot 3 (Java 17, Maven) + PostgreSQL        → port 8080
├── frontend/           React (Vite) serwowany przez Node/Express          → port 3000 (dev: 5173)
├── docker-compose.yml  lokalne lustro AWS: db (RDS) + RustFS (S3) + cognito-local (Cognito) + backend + frontend
├── local/              skrypty inicjalizujące lokalne emulatory
└── terraform/          (kolejny etap) infrastruktura AWS
```

Moduły są od siebie niezależne – frontend rozmawia z backendem wyłącznie przez HTTP (REST + CORS),
każdy ma własny `Dockerfile` i może być hostowany osobno (docelowo: dwa serwisy AWS Fargate).

### Backend

| Metoda | Ścieżka | Opis |
|---|---|---|
| GET | `/api/messages` | wszystkie wiadomości (parametr `?slow=true` sztucznie wydłuża odpowiedź o 3 s – na potrzeby testów CloudWatch) |
| GET | `/api/messages/new?after=<ISO-8601>` | wiadomości nowsze niż podany znacznik czasu (frontend odpytuje co 3 s) |
| POST | `/api/messages` | nowa wiadomość: `{ "content", "fileId"? }` – autor z tokenu / nagłówka, nie z body |
| POST | `/api/messages/{id}/like` | przełącznik polubienia – 1 na użytkownika; drugi raz cofa (tabela `message_likes`, unikalny indeks) |
| POST | `/api/files` | przesłanie pliku multimedialnego (`multipart/form-data`, pole `file`, max 10 MB) |
| GET | `/api/files/{id}` | pobranie pliku (publiczny – `<img src>` nie wysyła nagłówka; id to losowy UUID) |
| GET | `/actuator/health` | health check (dla load balancera) |

Pliki: metadane trafiają do bazy (tabela `files`), zawartość do `FileStorage`:
`LocalFileStorage` (katalog na dysku, `FILE_STORAGE_TYPE=local`) lub `S3FileStorage` (bucket AWS, `FILE_STORAGE_TYPE=s3`);
kontrolery nie wiedzą, która implementacja jest aktywna.

**Uwierzytelnianie** (`AUTH_MODE`): każdy endpoint `/api/**` poza pobraniem pliku i health checkiem wymaga tożsamości.
- `none` (tylko dev z IDE): frontend wysyła nick w nagłówku `X-Username`; brak logowania.
- `cognito` (docker compose i chmura): frontend wysyła `Authorization: Bearer <ID token z Cognito>`; Spring Security weryfikuje podpis
  kluczem publicznym puli (`/.well-known/jwks.json`), issuer i `aud` = nasz klient aplikacji. Autor wiadomości = claim `email`.
  Klasa `CurrentUserService` ukrywa oba tryby przed kontrolerami.

Cała konfiguracja przez zmienne środowiskowe (wartości domyślne pasują do `docker-compose.yml`):

| Zmienna | Domyślnie | Opis |
|---|---|---|
| `SPRING_DATASOURCE_URL` | `jdbc:postgresql://localhost:5432/chat` | adres bazy |
| `SPRING_DATASOURCE_USERNAME` / `SPRING_DATASOURCE_PASSWORD` | `chat` / `chat` | dane logowania do bazy |
| `AUTH_MODE` | `none` | `none` (nagłówek `X-Username`) lub `cognito` (JWT) |
| `COGNITO_USER_POOL_ID` / `COGNITO_CLIENT_ID` | – | wymagane przy `cognito` |
| `AWS_REGION` | `us-east-1` | region Cognito i S3 |
| `FILE_STORAGE_TYPE` | `local` | `local` lub `s3` |
| `AWS_S3_BUCKET` | – | wymagane przy `s3`; poświadczenia z roli zadania (Fargate) lub `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY` |
| `AWS_S3_ENDPOINT` | – | puste = AWS S3; adres = lokalny serwer zgodny z S3 (RustFS) |
| `COGNITO_ISSUER_BASE` / `COGNITO_JWKS_BASE` | `https://cognito-idp.<region>.amazonaws.com` | skąd pochodzą tokeny / skąd pobrać klucze; lokalnie `http://localhost:9229` / `http://cognito:9229` |
| `COGNITO_CONFIG_FILE` | `/shared/cognito.properties` | opcjonalny plik z ID puli i klienta (generowany lokalnie) |
| `FILE_STORAGE_DIR` | `./data/files` | katalog na pliki przy `local` |
| `CORS_ALLOWED_ORIGINS` | `http://localhost:5173,http://localhost:3000` | adresy frontendu (po przecinku) |
| `SERVER_PORT` | `8080` | port |

### Frontend

Jednoekranowy czat: nick, lista wiadomości (obrazki wyświetlane inline), wysyłanie tekstu i/lub pliku, polubienia.
W trybie produkcyjnym `server.js` (Express) serwuje zbudowane pliki i generuje `/config.js`
ze zmiennej `API_BASE_URL` – dzięki temu ten sam obraz Dockera działa lokalnie i w chmurze.

| Zmienna | Domyślnie | Opis |
|---|---|---|
| `API_BASE_URL` | `http://localhost:8080` | adres backendu **widziany z przeglądarki** |
| `AUTH_MODE` | `none` | `none` – pole z nickiem; `cognito` – ekran rejestracji / kodu z e-maila / logowania (`amazon-cognito-identity-js`, flow SRP) |
| `COGNITO_USER_POOL_ID` / `COGNITO_CLIENT_ID` / `COGNITO_REGION` | – | wymagane przy `cognito` (ID mogą też przyjść z pliku `COGNITO_CONFIG_FILE`) |
| `COGNITO_ENDPOINT` | – | puste = AWS; adres emulatora widziany z przeglądarki (`http://localhost:9229`) |
| `COGNITO_AUTH_FLOW` | `USER_SRP_AUTH` | `USER_PASSWORD_AUTH` dla emulatora |
| `PORT` | `3000` | port serwera Node |

W trybie deweloperskim (`npm run dev`) adres backendu bierze się z `public/config.js`.

## Uruchomienie lokalne

Wszystkie polecenia wykonuj w katalogu `projekt-1/` (z katalogu repozytorium: `cd projekt-1`).

### Wariant A – wszystko w Dockerze (zalecany): lokalne lustro AWS

Wymagania: Docker Desktop.

```bash
docker compose up --build
```

`docker-compose.yml` odwzorowuje infrastrukturę z `terraform/` – każda usługa AWS ma lokalny odpowiednik,
a aplikacja przełącza się między nimi **wyłącznie zmiennymi środowiskowymi** (ten sam obraz Dockera):

| AWS (Terraform) | Lokalnie | Adres | Czym się różni |
|---|---|---|---|
| RDS PostgreSQL (`13-`) | kontener `db` (postgres:16) | `localhost:5432`, `chat`/`chat` | niczym |
| S3 (`12-`) | **RustFS** (`s3`, otwarty serwer zgodny z S3) + `s3-init` tworzący bucket `chat-media` przez AWS CLI | API `localhost:9000`, konsola http://localhost:9001 (`rustfs`/`rustfs-secret-12345`) | backend dostaje `AWS_S3_ENDPOINT` i adresuje path-style |
| Cognito (`14-`) | **cognito-local** (`cognito`) + `cognito-init` tworzący pulę i klienta z tą samą polityką hasła | `localhost:9229` | brak SRP → frontend loguje `USER_PASSWORD_AUTH`; **kod potwierdzający nie idzie mailem – jest w logu kontenera `cognito`**; emulator nie egzekwuje polityki hasła (robi to formularz) |
| Fargate backend / frontend (`16-`) | kontenery `backend`, `frontend` | http://localhost:8080, http://localhost:3000 | niczym |
| ALB health checks (`15-`) | `healthcheck:` na `/actuator/health` i `/health` | – | niczym |
| Lambda (`18-`) | brak | – | jedyny element bez lokalnego odpowiednika |

ID puli i klienta Cognito powstają przy pierwszym uruchomieniu i są zapisywane w wolumenie `cognito-data`
(`/shared/cognito.properties` dla backendu – czytane przez `spring.config.import`; `/shared/cognito.json` dla frontendu).
W chmurze te same wartości przychodzą ze zmiennych środowiskowych z Terraforma.

**Pierwsze użycie:** http://localhost:3000 → *Zarejestruj się* (e-mail + hasło wg polityki) → kod odczytaj z
`docker compose logs cognito` (tabelka *Confirmation Code Delivery*) → wpisz → jesteś zalogowany.
Wysłane zdjęcie zobaczysz w konsoli RustFS (http://localhost:9001) w buckecie `chat-media`.

Zatrzymanie: `Ctrl+C`, potem `docker compose down`. **Reset wszystkiego** (konta, pliki, wiadomości): `docker compose down -v`
– po nim `cognito-init` utworzy nową pulę (nowe ID), a przeglądarka może trzymać starą sesję w localStorage: wyloguj się
lub wyczyść dane strony.

### Wariant B – backend i frontend z IDE, baza w Dockerze

Wymagania: JDK 17+, Maven (wbudowany w IntelliJ IDEA) lub `winget install Apache.Maven`, Node.js 22, Docker Desktop.

1. Usługi pomocnicze:
   ```bash
   docker compose up db s3 s3-init
   ```
2. Backend w trybie bez logowania (tożsamość z nagłówka `X-Username`), pliki na dysku:
   ```bash
   cd backend
   mvn spring-boot:run
   ```
   (domyślne wartości `AUTH_MODE=none`, `FILE_STORAGE_TYPE=local` → `backend/data/files/`). Żeby użyć RustFS z IDE,
   ustaw zmienne jak w sekcji `backend` w `docker-compose.yml`, zamieniając `s3` na `localhost`.
3. Frontend:
   ```bash
   cd frontend
   npm install
   npm run dev
   ```
   Aplikacja: http://localhost:5173 (hot reload); konfiguracja w `frontend/public/config.js` (domyślnie `AUTH_MODE: 'none'` – pole z nickiem).

### Szybki test API bez frontendu

```bash
curl -X POST http://localhost:8080/api/messages -H "Content-Type: application/json" -H "X-Username: ja" -d "{\"content\":\"hej\"}"
curl -H "X-Username: ja" http://localhost:8080/api/messages
curl -X POST -H "X-Username: ja" http://localhost:8080/api/messages/1/like
curl -F "file=@zdjecie.png" -H "X-Username: ja" http://localhost:8080/api/files
```

## Budowanie obrazów ręcznie

```bash
docker build -t chat-backend ./backend
docker build -t chat-frontend ./frontend

docker run -p 8080:8080 -e SPRING_DATASOURCE_URL=jdbc:postgresql://host.docker.internal:5432/chat chat-backend
docker run -p 3000:3000 -e API_BASE_URL=http://localhost:8080 chat-frontend
```

## AWS – kroki 4 i 5 (AWS CLI + Terraform)

### Poświadczenia Learner Lab (powtarzane po każdym *Start Lab*)

1. AWS Academy → Learner Lab → **Start Lab** → po zmianie kółka na zielone **AWS Details** → przy *AWS CLI* kliknij **Show**.
2. Skopiuj cały blok `[default] ... aws_session_token=...` do pliku `C:\Users\<login>\.aws\credentials` (nadpisz poprzedni).
3. Sprawdź: `aws sts get-caller-identity` – ma zwrócić numer konta.

Klucze wygasają z końcem sesji labu – przy błędach typu `ExpiredToken` / `InvalidClientTokenId` powtórz kroki 1–2.

### Terraform (`projekt-1/terraform/`)

```bash
cd terraform
copy terraform.tfvars.example terraform.tfvars   # uzupełnij db_password i alert_email
terraform init          # pobiera providery (raz)
terraform validate
terraform plan          # podgląd ~40 zasobów
terraform apply         # tworzy infrastrukturę (ok. 10 min, najdłużej RDS)
.\push-images.ps1       # buduje obrazy i wypycha do ECR (repozytoria muszą już istnieć)
terraform output        # adresy frontendu i backendu
```

Po pierwszym `apply` AWS wysyła na `alert_email` mail *AWS Notification – Subscription Confirmation* – kliknij link, inaczej alarmy nie dotrą.

Serwisy ECS startują od razu po `apply`, ale dopóki obrazy nie są w ECR, zadania będą się restartować – to normalne; po `push-images.ps1` same wstaną w ciągu 1–2 min.

**Po pracy: `terraform destroy`** – RDS, dwa ALB i Fargate liczą się godzinowo i zjadają budżet Learner Lab.

### Struktura katalogu `terraform/`

Terraform czyta **wszystkie pliki `.tf` z jednego katalogu** i traktuje je jak jeden plik – nazwy nie mają
znaczenia dla działania, podkatalogi nie są wczytywane. Podział na pliki służy tylko czytelności, dlatego
nazwy mają numeryczny prefiks, który dzieli je na dwie grupy i narzuca kolejność w Eksploratorze/GitHubie:

- **`0x-`** – konfiguracja samego Terraforma (nie tworzy zasobów w AWS),
- **`1x-`** – zasoby AWS, ponumerowane w kolejności zależności: każdy plik korzysta tylko z tego,
  co zdefiniowano w plikach o niższym numerze (np. `16-ecs.tf` odwołuje się do ALB z `15-`, bazy z `13-`,
  bucketa z `12-`, obrazów z `11-` i security groups z `10-`).

| Plik | Rola | Pkt |
|---|---|---|
| `00-providers.tf` | wymagane wtyczki (`aws`, `archive`), region, domyślne tagi | – |
| `01-variables.tf` | parametry wejściowe (`var.*`): region, prefiks nazw, hasło bazy, e-mail… | – |
| `02-data.tf` | odczyt zasobów, które już istnieją w Learner Lab: `LabRole`, domyślny VPC i podsieci, ID konta | – |
| `03-outputs.tf` | wartości wypisywane po `apply` (adresy URL, ID Cognito, nazwa bucketa) | – |
| `10-security-groups.tf` | zapory: internet → ALB (80), ALB → kontenery (8080/3000), kontenery → baza (5432) | 9 |
| `11-ecr.tf` | 2 repozytoria obrazów Dockera | 9 |
| `12-s3.tf` | bucket na pliki multimedialne + blokada publicznego dostępu | 7 |
| `13-rds.tf` | PostgreSQL `db.t3.micro` + grupa podsieci | 8 |
| `14-cognito.tf` | pula użytkowników + klient aplikacji | 6 |
| `15-alb.tf` | 2 load balancery (backend / frontend) z listenerami i target groups | 2, 9 |
| `16-ecs.tf` | klaster, 2 task definitions (tu zbiegają się wszystkie zmienne środowiskowe), 2 serwisy Fargate, log groups | 9, 10 |
| `17-cloudwatch.tf` | SNS + subskrypcja e-mail, alarm czasu odpowiedzi, alarm 5xx, dashboard | 10 |
| `18-lambda.tf` | Lambda wyzwalana przez upload do S3 (kod w `lambda/handler.py`) | 11 |
| `lambda/handler.py` | kod funkcji Lambda (Python) – dane dla `18-lambda.tf` | 11 |
| `push-images.ps1` | skrypt PowerShell: build + push obrazów do ECR (poza Terraformem) | 9 |
| `terraform.tfvars.example` | wzór pliku ze zmiennymi; kopiuje się go jako `terraform.tfvars` | – |

Pliki generowane lokalnie, poza repozytorium: `.terraform/` (wtyczki), `terraform.tfvars` (hasło, e-mail),
`terraform.tfstate` (rejestr utworzonych zasobów – nie kasować), `media_processor.zip` (spakowana Lambda).
W repozytorium jest natomiast `.terraform.lock.hcl` – przypina wersje wtyczek.

Wszystko powstaje w domyślnym VPC i z gotową rolą `LabRole`, bo Learner Lab nie pozwala tworzyć ról IAM.

## Mapa na wymagania projektu

| Pkt | Wymaganie | Status |
|---|---|---|
| 1 | aplikacja: ≥2 GET, ≥2 POST + POST/GET plików | ✔ `GET /api/messages`, `GET /api/messages/new`, `POST /api/messages`, `POST /api/messages/{id}/like`, `POST/GET /api/files` |
| 2 | osobne moduły backend / frontend, hostowane niezależnie | ✔ `backend/`, `frontend/` |
| 3 | Docker dla każdego modułu | ✔ `backend/Dockerfile`, `frontend/Dockerfile`, `docker-compose.yml` |
| 4 | AWS CLI | ✔ instrukcja powyżej |
| 5, 12 | Terraform – cała infrastruktura | ✔ `terraform/` |
| 6 | Cognito | ✔ user pool w Terraformie; frontend: rejestracja/logowanie; backend: weryfikacja JWT (`AUTH_MODE=cognito`) |
| 7 | S3 | ✔ bucket w Terraformie; `S3FileStorage` w backendzie (`FILE_STORAGE_TYPE=s3`) |
| 8 | RDS (PostgreSQL) | ✔ aplikacja gotowa; instancja RDS w Terraformie |
| 9 | Fargate | ✔ `terraform/ecs.tf`, `alb.tf` |
| 10 | CloudWatch | ✔ `?slow=true` w aplikacji; alarmy, SNS i dashboard w `terraform/cloudwatch.tf` |
| 11 | Lambda | ✔ `terraform/lambda.tf` (metadane + tag po uploadzie do S3) |
| 13 | ręczny odpowiednik infrastruktury | do zrobienia |
| 14 | raport | do zrobienia |
