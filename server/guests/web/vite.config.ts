import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

export default defineConfig({
  base: '/meet/',
  plugins: [react()],
  build: { target: 'es2022', chunkSizeWarningLimit: 1200 },
  worker: { format: 'es' },
  // `npm run dev` talks to the guest service that local-up.sh starts.
  server: { proxy: { '/meet/api': 'http://localhost:8020' } },
});
