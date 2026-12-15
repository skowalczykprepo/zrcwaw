// Cienka warstwa nad fetch - wszystkie wywolania backendu w jednym miejscu.
import { authHeaders } from './auth.js';

// pusty napis = zapytania wzgledne (/api/...) do tego samego adresu, z ktorego zaladowano frontend
export const API_BASE_URL = (window.APP_CONFIG || {}).API_BASE_URL ?? 'http://localhost:8080';

async function request(path, options = {}) {
  const headers = { ...(await authHeaders()), ...(options.headers || {}) };
  const response = await fetch(`${API_BASE_URL}${path}`, { ...options, headers });
  if (response.status === 401) {
    // Spring podaje powod w WWW-Authenticate: Bearer error="invalid_token", error_description="..."
    const reason = /error_description="([^"]*)"/.exec(response.headers.get('WWW-Authenticate') || '');
    throw new Error(reason ? `Token odrzucony: ${reason[1]}` : 'Brak ważnej sesji – zaloguj się ponownie.');
  }
  if (!response.ok) {
    const text = await response.text().catch(() => '');
    throw new Error(`${response.status} ${response.statusText} ${text}`.trim());
  }
  return response.status === 204 ? null : response.json();
}

const json = (body) => ({
  method: 'POST',
  headers: { 'Content-Type': 'application/json' },
  body: JSON.stringify(body)
});

export const api = {
  // GET /api/messages - wszystkie wiadomosci
  getAllMessages: () => request('/api/messages'),

  // GET /api/messages/new?after=... - tylko nowsze niz podany znacznik czasu
  getNewMessages: (after) => request(`/api/messages/new?after=${encodeURIComponent(after)}`),

  // POST /api/messages - nowa wiadomosc (autor z tokenu / naglowka, nie z body)
  sendMessage: (content, fileId) => request('/api/messages', json({ content, fileId })),

  // POST /api/messages/{id}/like - przelacznik polubienia (1 na uzytkownika)
  toggleLike: (id) => request(`/api/messages/${id}/like`, { method: 'POST' }),

  // POST /api/files - wyslanie pliku (multipart)
  uploadFile: (file) => {
    const form = new FormData();
    form.append('file', file);
    return request('/api/files', { method: 'POST', body: form });
  },

  // GET /api/files/{id} - adres do pobrania pliku (publiczny, id = losowy UUID)
  fileUrl: (id) => `${API_BASE_URL}/api/files/${id}`,

  // ---------- Projekt 2: pliki do automatycznego przetwarzania ----------

  // GET /api/documents - moje pliki ze statusem przetwarzania
  listDocuments: () => request('/api/documents'),

  // POST /api/documents - wyslanie pliku PDF/JPG/PNG/CSV (multipart)
  uploadDocument: (file) => {
    const form = new FormData();
    form.append('file', file);
    return request('/api/documents', { method: 'POST', body: form });
  },

  // GET /api/documents/{id}/result - wynik przetwarzania (JSON)
  getDocumentResult: (id) => request(`/api/documents/${id}/result`)
};
