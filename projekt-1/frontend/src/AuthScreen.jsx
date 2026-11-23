import { useState } from 'react';
import { PASSWORD_RULES, confirmSignUp, resendCode, signIn, signUp } from './auth.js';

const MODES = {
  login: { title: 'Logowanie', button: 'Zaloguj' },
  register: { title: 'Rejestracja', button: 'Zarejestruj' },
  confirm: { title: 'Potwierdź adres e-mail', button: 'Potwierdź' }
};

/** Ekran logowania/rejestracji dla trybu cognito. Po sukcesie wola onSignedIn(). */
export default function AuthScreen({ onSignedIn }) {
  const [mode, setMode] = useState('login');
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [code, setCode] = useState('');
  const [info, setInfo] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  async function handleSubmit(event) {
    event.preventDefault();
    setBusy(true);
    setError('');
    setInfo('');
    try {
      if (mode === 'register') {
        if (!PASSWORD_RULES.pattern.test(password)) {
          throw new Error(`Hasło nie spełnia wymagań: ${PASSWORD_RULES.hint}`);
        }
        await signUp(email.trim(), password);
        setInfo(`Wysłaliśmy kod na ${email.trim()}.`);
        setMode('confirm');
      } else if (mode === 'confirm') {
        await confirmSignUp(email.trim(), code.trim());
        await signIn(email.trim(), password);
        onSignedIn();
      } else {
        await signIn(email.trim(), password);
        onSignedIn();
      }
    } catch (e) {
      if (e.code === 'UserNotConfirmedException') {
        setMode('confirm');
        setInfo('Konto nie jest potwierdzone – wpisz kod z e-maila.');
      } else {
        setError(e.message || String(e));
      }
    } finally {
      setBusy(false);
    }
  }

  async function handleResend() {
    try {
      await resendCode(email.trim());
      setInfo('Wysłano nowy kod.');
    } catch (e) {
      setError(e.message || String(e));
    }
  }

  return (
    <main className="auth">
      <form className="auth-card" onSubmit={handleSubmit}>
        <h1>Chat</h1>
        <h2>{MODES[mode].title}</h2>

        <label>
          E-mail
          <input type="email" value={email} onChange={(e) => setEmail(e.target.value)} required autoComplete="email" />
        </label>

        {mode !== 'confirm' && (
          <label>
            Hasło
            <input
              type="password"
              value={password}
              onChange={(e) => setPassword(e.target.value)}
              required
              minLength={PASSWORD_RULES.minLength}
              autoComplete={mode === 'register' ? 'new-password' : 'current-password'}
            />
          </label>
        )}

        {mode === 'confirm' && (
          <>
            <label>
              Kod z e-maila
              <input value={code} onChange={(e) => setCode(e.target.value)} required inputMode="numeric" />
            </label>
            {!password && (
              <label>
                Hasło (do zalogowania po potwierdzeniu)
                <input type="password" value={password} onChange={(e) => setPassword(e.target.value)} required />
              </label>
            )}
          </>
        )}

        {mode === 'register' && <p className="hint">{PASSWORD_RULES.hint}</p>}
        {info && <p className="info">{info}</p>}
        {error && <p className="error">{error}</p>}

        <button type="submit" disabled={busy}>
          {busy ? 'Chwila…' : MODES[mode].button}
        </button>

        <div className="auth-links">
          {mode === 'login' && (
            <button type="button" className="link" onClick={() => setMode('register')}>
              Nie masz konta? Zarejestruj się
            </button>
          )}
          {mode === 'register' && (
            <button type="button" className="link" onClick={() => setMode('login')}>
              Masz konto? Zaloguj się
            </button>
          )}
          {mode === 'confirm' && (
            <>
              <button type="button" className="link" onClick={handleResend}>
                Wyślij kod ponownie
              </button>
              <button type="button" className="link" onClick={() => setMode('login')}>
                Wróć do logowania
              </button>
            </>
          )}
        </div>
      </form>
    </main>
  );
}
