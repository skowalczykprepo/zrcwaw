import { useEffect, useRef, useState } from 'react';
import { api } from './api.js';
import { AUTH_MODE, currentEmail, getNick, setNick, signOut } from './auth.js';
import AuthScreen from './AuthScreen.jsx';
import Documents from './Documents.jsx';

const POLL_INTERVAL_MS = 3000;

export default function App() {
  // tryb cognito: null = sprawdzanie sesji, false = niezalogowany, string = e-mail zalogowanego
  const [cognitoUser, setCognitoUser] = useState(AUTH_MODE === 'cognito' ? null : false);

  useEffect(() => {
    if (AUTH_MODE === 'cognito') {
      currentEmail().then((email) => setCognitoUser(email || false));
    }
  }, []);

  if (AUTH_MODE === 'cognito') {
    if (cognitoUser === null) return <main className="chat"><p className="empty">Sprawdzanie sesji…</p></main>;
    if (cognitoUser === false) {
      return <AuthScreen onSignedIn={() => currentEmail().then((email) => setCognitoUser(email || false))} />;
    }
    return (
      <Layout
        username={cognitoUser}
        onLogout={() => {
          signOut();
          setCognitoUser(false);
        }}
      />
    );
  }

  return <Layout />;
}

/** Zakladki: czat (Projekt 1) i pliki do automatycznego przetwarzania (Projekt 2). */
function Layout({ username, onLogout }) {
  const [tab, setTab] = useState('chat');
  return (
    <>
      <nav className="tabs">
        <button type="button" className={tab === 'chat' ? 'active' : ''} onClick={() => setTab('chat')}>
          Czat
        </button>
        <button type="button" className={tab === 'documents' ? 'active' : ''} onClick={() => setTab('documents')}>
          Moje pliki
        </button>
      </nav>
      {/* czat zostaje zamontowany (ukryty), zeby nie tracic wiadomosci i odpytywania przy przelaczaniu */}
      <div hidden={tab !== 'chat'}>
        <Chat username={username} onLogout={onLogout} />
      </div>
      {tab === 'documents' && <Documents />}
    </>
  );
}

/** Wlasciwy czat. W trybie none ma edytowalny nick; w trybie cognito dostaje username i przycisk wylogowania. */
function Chat({ username: fixedUsername, onLogout }) {
  const [nick, setNickState] = useState(fixedUsername || getNick());
  const [messages, setMessages] = useState([]);
  const [content, setContent] = useState('');
  const [file, setFile] = useState(null);
  const [error, setError] = useState('');
  const [sending, setSending] = useState(false);
  const listRef = useRef(null);
  const fileInputRef = useRef(null);
  const lastTimestampRef = useRef(new Date(0).toISOString());

  const username = fixedUsername || nick;

  useEffect(() => {
    if (!fixedUsername) setNick(nick);
  }, [nick, fixedUsername]);

  // Dopisuje nowe wiadomosci (bez duplikatow) i zapamietuje znacznik czasu ostatniej.
  function appendMessages(fresh) {
    if (!fresh.length) return;
    setMessages((prev) => {
      const known = new Set(prev.map((m) => m.id));
      const merged = [...prev, ...fresh.filter((m) => !known.has(m.id))];
      lastTimestampRef.current = merged[merged.length - 1].createdAt;
      return merged;
    });
  }

  // Pierwsze zaladowanie: wszystkie wiadomosci. Potem co 3 s dopytujemy tylko o nowsze.
  useEffect(() => {
    let cancelled = false;
    api.getAllMessages()
      .then((data) => !cancelled && appendMessages(data))
      .catch((e) => setError(e.message));

    const timer = setInterval(() => {
      api.getNewMessages(lastTimestampRef.current)
        .then((fresh) => !cancelled && appendMessages(fresh))
        .catch((e) => setError(e.message));
    }, POLL_INTERVAL_MS);

    return () => {
      cancelled = true;
      clearInterval(timer);
    };
  }, []);

  useEffect(() => {
    if (listRef.current) listRef.current.scrollTop = listRef.current.scrollHeight;
  }, [messages]);

  async function handleSend(event) {
    event.preventDefault();
    if (!content.trim() && !file) return;
    setSending(true);
    setError('');
    try {
      let fileId = null;
      if (file) {
        const uploaded = await api.uploadFile(file);
        fileId = uploaded.id;
      }
      const created = await api.sendMessage(content.trim() || file.name, fileId);
      appendMessages([created]);
      setContent('');
      setFile(null);
      if (fileInputRef.current) fileInputRef.current.value = '';
    } catch (e) {
      setError(e.message);
    } finally {
      setSending(false);
    }
  }

  async function handleLike(id) {
    try {
      const updated = await api.toggleLike(id);
      setMessages((prev) => prev.map((m) => (m.id === id ? updated : m)));
    } catch (e) {
      setError(e.message);
    }
  }

  return (
    <main className="chat">
      <header>
        <h1>Chat</h1>
        {fixedUsername ? (
          <div className="user">
            <span>{fixedUsername}</span>
            <button type="button" className="link" onClick={onLogout}>
              Wyloguj
            </button>
          </div>
        ) : (
          <label>
            Nick
            <input value={nick} onChange={(e) => setNickState(e.target.value)} maxLength={64} />
          </label>
        )}
      </header>

      <section className="messages" ref={listRef}>
        {messages.length === 0 && <p className="empty">Brak wiadomości — napisz pierwszą.</p>}
        {messages.map((m) => (
          <article key={m.id} className={m.username === username ? 'message mine' : 'message'}>
            <div className="meta">
              <strong>{m.username}</strong>
              <time dateTime={m.createdAt}>{new Date(m.createdAt).toLocaleTimeString()}</time>
            </div>
            <p>{m.content}</p>
            {m.fileId && <Attachment id={m.fileId} />}
            <button
              type="button"
              className={m.likedByMe ? 'like liked' : 'like'}
              onClick={() => handleLike(m.id)}
              title={m.likedByMe ? 'Cofnij polubienie' : 'Polub'}
            >
              {m.likedByMe ? '♥' : '♡'} {m.likes}
            </button>
          </article>
        ))}
      </section>

      {error && <p className="error">{error}</p>}

      <form className="composer" onSubmit={handleSend}>
        <input
          value={content}
          onChange={(e) => setContent(e.target.value)}
          placeholder="Napisz wiadomość…"
          maxLength={2000}
        />
        <input ref={fileInputRef} type="file" accept="image/*,video/*,audio/*" onChange={(e) => setFile(e.target.files[0] || null)} />
        <button type="submit" disabled={sending}>
          {sending ? 'Wysyłanie…' : 'Wyślij'}
        </button>
      </form>
    </main>
  );
}

function Attachment({ id }) {
  const url = api.fileUrl(id);
  return (
    <a className="attachment" href={url} target="_blank" rel="noreferrer">
      <img src={url} alt="załącznik" onError={(e) => (e.currentTarget.style.display = 'none')} />
      <span>Otwórz załącznik</span>
    </a>
  );
}
