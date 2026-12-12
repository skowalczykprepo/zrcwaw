import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

export default defineConfig({
  plugins: [react()],
  // amazon-cognito-identity-js odwoluje sie do zmiennej "global" z Node - w przegladarce to globalThis
  define: {
    global: 'globalThis'
  },
  server: {
    port: 5173,
    host: true
  }
});
