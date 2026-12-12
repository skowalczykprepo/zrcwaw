// Produkcyjny serwer Node: serwuje zbudowany frontend (dist/) i wstrzykuje konfiguracje srodowiskowa.
import express from 'express';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const dist = path.join(__dirname, 'dist');

const PORT = process.env.PORT || 3000;

// ID puli i klienta Cognito moga przyjsc z pliku (lokalnie generuje go kontener cognito-init),
// zmienne srodowiskowe maja pierwszenstwo (chmura: wartosci z Terraforma).
function readCognitoFile() {
  const file = process.env.COGNITO_CONFIG_FILE || '/shared/cognito.json';
  try {
    return JSON.parse(fs.readFileSync(file, 'utf8'));
  } catch {
    return {};
  }
}

function buildConfig() {
  const fromFile = readCognitoFile();
  return {
    // pusty napis = API pod tym samym adresem co frontend (w AWS: jeden adres API Gateway, sciezki /api/*)
    API_BASE_URL: process.env.API_BASE_URL ?? 'http://localhost:8080',
    // none = nick (dev bez Dockera); cognito = rejestracja/logowanie (AWS Cognito lub lokalny emulator)
    AUTH_MODE: process.env.AUTH_MODE || 'none',
    COGNITO_USER_POOL_ID: process.env.COGNITO_USER_POOL_ID || fromFile.COGNITO_USER_POOL_ID || '',
    COGNITO_CLIENT_ID: process.env.COGNITO_CLIENT_ID || fromFile.COGNITO_CLIENT_ID || '',
    COGNITO_REGION: process.env.COGNITO_REGION || 'us-east-1',
    // puste = prawdziwe Cognito; adres = emulator (widziany z PRZEGLADARKI, np. http://localhost:9229)
    COGNITO_ENDPOINT: process.env.COGNITO_ENDPOINT || '',
    // USER_SRP_AUTH (AWS) lub USER_PASSWORD_AUTH (emulator)
    COGNITO_AUTH_FLOW: process.env.COGNITO_AUTH_FLOW || 'USER_SRP_AUTH'
  };
}

const app = express();

// Konfiguracja czytana przez przegladarke przy starcie aplikacji - dzieki temu ten sam obraz Dockera
// dziala lokalnie i w chmurze, roznia sie tylko zmienne srodowiskowe.
app.get('/config.js', (_req, res) => {
  res.type('application/javascript');
  res.set('Cache-Control', 'no-store');
  res.send(`window.APP_CONFIG = ${JSON.stringify(buildConfig())};`);
});

app.get('/health', (_req, res) => res.json({ status: 'UP' }));

app.use(express.static(dist));
app.get('*', (_req, res) => res.sendFile(path.join(dist, 'index.html')));

app.listen(PORT, () => {
  const c = buildConfig();
  console.log(`Frontend listening on port ${PORT}, API_BASE_URL=${c.API_BASE_URL || '(ten sam adres)'}, AUTH_MODE=${c.AUTH_MODE}, COGNITO_ENDPOINT=${c.COGNITO_ENDPOINT || '(aws)'}`);
});
