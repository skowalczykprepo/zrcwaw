// Uzywane tylko w trybie deweloperskim bez Dockera (npm run dev).
// W kontenerze ten plik jest generowany dynamicznie przez server.js ze zmiennych srodowiskowych.
window.APP_CONFIG = {
  API_BASE_URL: 'http://localhost:8080',
  AUTH_MODE: 'none', // 'none' (nick) lub 'cognito' (wtedy uzupelnij ponizsze)
  COGNITO_USER_POOL_ID: '',
  COGNITO_CLIENT_ID: '',
  COGNITO_REGION: 'us-east-1',
  COGNITO_ENDPOINT: '', // np. 'http://localhost:9229' dla emulatora cognito-local
  COGNITO_AUTH_FLOW: 'USER_SRP_AUTH' // 'USER_PASSWORD_AUTH' dla emulatora
};
