import { useEffect, useRef, useState } from 'react';
import { api } from './api.js';

const REFRESH_MS = 5000;
const ACCEPT = '.pdf,.jpg,.jpeg,.png,.csv';
const MAX_BYTES = 10 * 1024 * 1024;

const STATUS_LABELS = {
  UPLOADING: 'Wysyłanie',
  UPLOADED: 'Oczekuje na przetworzenie',
  PROCESSING: 'Przetwarzanie',
  DONE: 'Gotowe',
  FAILED: 'Błąd'
};

/** Pliki do automatycznego przetwarzania: wysyłanie (PDF, JPG, PNG, CSV) i lista ze statusem. */
export default function Documents() {
  const [docs, setDocs] = useState([]);
  const [file, setFile] = useState(null);
  const [error, setError] = useState('');
  const [uploading, setUploading] = useState(false);
  const [result, setResult] = useState(null);
  const inputRef = useRef(null);

  function refresh() {
    return api.listDocuments().then(setDocs).catch((e) => setError(e.message));
  }

  // lista odswiezana co 5 s - status zmienia sie w tle (przetwarzanie w kolejnych etapach)
  useEffect(() => {
    refresh();
    const timer = setInterval(refresh, REFRESH_MS);
    return () => clearInterval(timer);
  }, []);

  async function handleUpload(event) {
    event.preventDefault();
    if (!file) return;
    if (file.size > MAX_BYTES) {
      setError('Maksymalny rozmiar pliku to 10 MB.');
      return;
    }
    setUploading(true);
    setError('');
    try {
      await api.uploadDocument(file);
      setFile(null);
      if (inputRef.current) inputRef.current.value = '';
      await refresh();
    } catch (e) {
      setError(e.message);
    } finally {
      setUploading(false);
    }
  }

  async function showResult(doc) {
    setError('');
    try {
      const data = await api.getDocumentResult(doc.id);
      setResult({ name: doc.name, data });
    } catch (e) {
      setError(e.message);
    }
  }

  return (
    <main className="chat documents">
      <header>
        <h1>Moje pliki</h1>
      </header>

      <form className="composer" onSubmit={handleUpload}>
        <input ref={inputRef} type="file" accept={ACCEPT} onChange={(e) => setFile(e.target.files[0] || null)} />
        <span className="hint">PDF, JPG, PNG lub CSV, do 10 MB</span>
        <button type="submit" disabled={!file || uploading}>
          {uploading ? 'Wysyłanie…' : 'Wyślij do przetworzenia'}
        </button>
      </form>

      {error && <p className="error">{error}</p>}

      <section className="doc-list">
        {docs.length === 0 && <p className="empty">Nie masz jeszcze żadnych plików.</p>}
        {docs.length > 0 && (
          <table>
            <thead>
              <tr>
                <th>Plik</th>
                <th>Typ</th>
                <th className="num">Rozmiar</th>
                <th>Dodano</th>
                <th>Status</th>
                <th aria-label="Wynik" />
              </tr>
            </thead>
            <tbody>
              {docs.map((d) => (
                <tr key={d.id}>
                  <td className="name" title={d.name}>{d.name}</td>
                  <td>{d.type}</td>
                  <td className="num">{formatSize(d.size)}</td>
                  <td>{d.createdAt ? new Date(d.createdAt).toLocaleString() : ''}</td>
                  <td>
                    <span className={`status status-${(d.status || '').toLowerCase()}`} title={d.error || ''}>
                      {STATUS_LABELS[d.status] || d.status}
                    </span>
                  </td>
                  <td>
                    {d.hasResult && (
                      <button type="button" className="link" onClick={() => showResult(d)}>
                        Wynik
                      </button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>

      {result && (
        <section className="result">
          <div className="result-head">
            <strong>Wynik: {result.name}</strong>
            <button type="button" className="link" onClick={() => setResult(null)}>
              Zamknij
            </button>
          </div>
          <pre>{JSON.stringify(result.data, null, 2)}</pre>
        </section>
      )}
    </main>
  );
}

function formatSize(bytes) {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}
