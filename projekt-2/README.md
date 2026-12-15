# Projekt 2 – czat w architekturze EC2 + API Gateway + przetwarzanie plików

Rozwinięcie aplikacji z Projektu 1. Stan:
- **etap 1** – nowy szkielet (własny VPC, EC2 + Auto Scaling, wewnętrzny ALB, API Gateway z VPC Link, autoryzacja Cognito, throttling, hasło do bazy w Secrets Manager),
- **etap 2** – pliki do przetwarzania: panel „Moje pliki” (PDF, JPG, PNG, CSV), bucket wejściowy (KMS) i wynikowy, statusy w DynamoDB.

Kolejne etapy (EventBridge, SQS, Step Functions, Textract, Rekognition, Glue, Athena) w przygotowaniu.

## Architektura

```
projekt-2/
├── backend/            Spring Boot 3 (Java 17, Maven) + PostgreSQL        → port 8080
├── frontend/           React (Vite) serwowany przez Node/Express          → port 3000 (dev: 5173)
├── docker-compose.yml  lokalne lustro AWS: db (RDS) + RustFS (S3) + cognito-local (Cognito) + backend + frontend
├── local/              skrypty inicjalizujące lokalne emulatory
├── etap-0/             test dostępności usług AWS w Learner Lab (narzędzie, nie część rozwiązania)
└── terraform/          infrastruktura AWS (opis plików i kroki: terraform/README.md)
```

W AWS jedynym wejściem jest API Gateway: `/api/*` trafia do backendu (2–4 instancje EC2), reszta do frontendu (1 instancja EC2);
oba moduły stoją za wewnętrznym ALB w prywatnej sieci. Frontend i API mają jeden adres, więc w chmurze CORS nie jest używany.

Moduły są od siebie niezależne – frontend rozmawia z backendem wyłącznie przez HTTP (REST + CORS),
każdy ma własny `Dockerfile` i może być hostowany osobno (w AWS: osobne grupy instancji EC2).

### Backend

| Metoda | Ścieżka | Opis |
|---|---|---|
| GET | `/api/messages` | wszystkie wiadomości (parametr `?slow=true` sztucznie wydłuża odpowiedź o 3 s – na potrzeby testów CloudWatch) |
| GET | `/api/messages/new?after=<ISO-8601>` | wiadomości nowsze niż podany znacznik czasu (frontend odpytuje co 3 s) |
| POST | `/api/messages` | nowa wiadomość: `{ "content", "fileId"? }` – autor z tokenu / nagłówka, nie z body |
| POST | `/api/messages/{id}/like` | przełącznik polubienia – 1 na użytkownika; drugi raz cofa (tabela `message_likes`, unikalny indeks) |
| POST | `/api/files` | przesłanie pliku multimedialnego (`multipart/form-data`, pole `file`, max 10 MB) |
| GET | `/api/files/{id}` | pobranie pliku (publiczny – `<img src>` nie wysyła nagłówka; id to losowy UUID) |
| POST | `/api/documents` | plik do automatycznego przetwarzania (`multipart/form-data`, pole `file`): tylko PDF, JPG, PNG, CSV do 10 MB; typ sprawdzany po rozszerzeniu **i** po zawartości pliku |
| GET | `/api/documents` | moje pliki do przetwarzania ze statusem (`UPLOADED` → `PROCESSING` → `DONE`/`FAILED`) |
| GET | `/api/documents/{id}` | jeden plik |
| GET | `/api/documents/{id}/result` | wynik przetwarzania (JSON) – dostępny po zakończeniu przetwarzania |
| POST | `/api/test/cpu-load?seconds=300` | test skalowania: obciąża CPU instancji, która obsłużyła zapytanie (max 600 s) |
| GET | `/actuator/health` | health check (dla load balancera) |

Każda odpowiedź backendu ma nagłówek `X-Instance-Id` (ID instancji EC2, lokalnie nazwa kontenera) – pozwala zobaczyć rozkład ruchu na instancje.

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
| `PROCESSING_ENABLED` | `false` | `true` włącza `/api/documents` (w przeciwnym razie 503) |
| `PROCESSING_INPUT_BUCKET` / `PROCESSING_RESULTS_BUCKET` | – | buckety plików do przetwarzania i wyników |
| `PROCESSING_TABLE` | – | tabela DynamoDB ze statusami plików |
| `AWS_DYNAMODB_ENDPOINT` | – | puste = AWS; adres = DynamoDB Local (docker-compose) |
| `INSTANCE_ID` | nazwa hosta | wartość nagłówka `X-Instance-Id` (w AWS ustawiana przez user data instancji) |

### Frontend

Jednoekranowy czat: nick, lista wiadomości (obrazki wyświetlane inline), wysyłanie tekstu i/lub pliku, polubienia.
W trybie produkcyjnym `server.js` (Express) serwuje zbudowane pliki i generuje `/config.js`
ze zmiennej `API_BASE_URL` – dzięki temu ten sam obraz Dockera działa lokalnie i w chmurze.
Pusty `API_BASE_URL` oznacza zapytania względne (`/api/...`) pod adres, z którego załadowano stronę – tak działa wersja w AWS.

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

## AWS

Kroki wdrożenia, opis plików Terraforma i weryfikacja: [`terraform/README.md`](terraform/README.md).
