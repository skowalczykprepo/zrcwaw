// Warstwa uwierzytelniania. Dwa tryby (APP_CONFIG.AUTH_MODE):
//  - 'none'    : uzytkownik wpisuje nick; backend dostaje go w naglowku X-Username (dev / docker compose)
//  - 'cognito' : rejestracja i logowanie w AWS Cognito; backend dostaje ID token w naglowku Authorization
import {
  AuthenticationDetails,
  CognitoUser,
  CognitoUserAttribute,
  CognitoUserPool
} from 'amazon-cognito-identity-js';

const config = window.APP_CONFIG || {};
export const AUTH_MODE = config.AUTH_MODE === 'cognito' ? 'cognito' : 'none';

// USER_SRP_AUTH (AWS, haslo nie opuszcza przegladarki) albo USER_PASSWORD_AUTH (lokalny emulator cognito-local, ktory SRP nie obsluguje)
const AUTH_FLOW = config.COGNITO_AUTH_FLOW === 'USER_PASSWORD_AUTH' ? 'USER_PASSWORD_AUTH' : 'USER_SRP_AUTH';

// Polityka hasla - ta sama, co w terraform/14-cognito.tf (min. 8 znakow, mala litera, cyfra).
// Prawdziwe Cognito egzekwuje ja po swojej stronie; walidacja tutaj daje czytelny komunikat od razu.
export const PASSWORD_RULES = { minLength: 8, pattern: /^(?=.*[a-z])(?=.*\d).{8,}$/, hint: 'Min. 8 znaków, w tym mała litera i cyfra.' };

const NICK_KEY = 'username';

let pool = null;
if (AUTH_MODE === 'cognito') {
  const poolData = { UserPoolId: config.COGNITO_USER_POOL_ID, ClientId: config.COGNITO_CLIENT_ID };
  if (config.COGNITO_ENDPOINT) poolData.endpoint = config.COGNITO_ENDPOINT; // emulator zamiast cognito-idp.<region>.amazonaws.com
  pool = new CognitoUserPool(poolData);
}

// ---------- tryb none ----------

export function getNick() {
  return localStorage.getItem(NICK_KEY) || `User${Math.floor(Math.random() * 1000)}`;
}

export function setNick(nick) {
  localStorage.setItem(NICK_KEY, nick);
}

// ---------- tryb cognito ----------

function user(email) {
  const u = new CognitoUser({ Username: email, Pool: pool });
  u.setAuthenticationFlowType(AUTH_FLOW);
  return u;
}

/** Rejestracja: Cognito wysyla 6-cyfrowy kod na e-mail. */
export function signUp(email, password) {
  return new Promise((resolve, reject) => {
    const attrs = [new CognitoUserAttribute({ Name: 'email', Value: email })];
    pool.signUp(email, password, attrs, null, (err, result) => (err ? reject(err) : resolve(result)));
  });
}

/** Potwierdzenie konta kodem z e-maila. */
export function confirmSignUp(email, code) {
  return new Promise((resolve, reject) => {
    user(email).confirmRegistration(code, true, (err, result) => (err ? reject(err) : resolve(result)));
  });
}

export function resendCode(email) {
  return new Promise((resolve, reject) => {
    user(email).resendConfirmationCode((err, result) => (err ? reject(err) : resolve(result)));
  });
}

/** Logowanie (SRP w AWS / haslem w emulatorze). Sesja (tokeny) laduje w localStorage. */
export function signIn(email, password) {
  return new Promise((resolve, reject) => {
    const details = new AuthenticationDetails({ Username: email, Password: password });
    user(email).authenticateUser(details, {
      onSuccess: (session) => resolve(session),
      onFailure: (err) => reject(err),
      newPasswordRequired: () => reject(new Error('Wymagana zmiana hasła – użyj konsoli Cognito.'))
    });
  });
}

export function signOut() {
  const current = pool?.getCurrentUser();
  if (current) current.signOut();
}

/** Biezaca sesja (odswiezana automatycznie refresh tokenem) albo null, gdy niezalogowany. */
export function getSession() {
  return new Promise((resolve) => {
    const current = pool?.getCurrentUser();
    if (!current) return resolve(null);
    current.getSession((err, session) => resolve(!err && session && session.isValid() ? session : null));
  });
}

/** E-mail zalogowanego uzytkownika (z ID tokena) albo null. */
export async function currentEmail() {
  const session = await getSession();
  return session ? session.getIdToken().payload.email : null;
}

/** Naglowki uwierzytelniajace dolaczane do kazdego zadania do backendu. */
export async function authHeaders() {
  if (AUTH_MODE === 'cognito') {
    const session = await getSession();
    return session ? { Authorization: `Bearer ${session.getIdToken().getJwtToken()}` } : {};
  }
  return { 'X-Username': getNick() };
}
