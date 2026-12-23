import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

/** The sign-in server's pages ask for these under one fixed name (see
 * server/Caddyfile), so they get no mark of their version in it. */
const fixedNames = ['wren.css', 'account.css'];

export default defineConfig({
  base: '/meet/',
  plugins: [react()],
  build: {
    target: 'es2022',
    chunkSizeWarningLimit: 1200,
    // Those pages allow no pictures inside a stylesheet.
    assetsInlineLimit: (file) => (file.endsWith('.svg') ? false : undefined),
    rollupOptions: {
      input: ['index.html', 'src/signin/wren.css', 'src/signin/account.css'],
      output: {
        assetFileNames: ({ names }) => (names.some((name) => fixedNames.includes(name)) ? 'signin/[name][extname]' : 'assets/[name]-[hash][extname]'),
      },
    },
  },
  worker: { format: 'es' },
  // `npm run dev` talks to the guest service that local-up.sh starts.
  server: { proxy: { '/meet/api': 'http://localhost:8020' } },
});
