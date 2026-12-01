// Vite: the packages' browser entries as they are. Vite copies the .wasm
// (`new URL('./x.wasm', import.meta.url)`) and bundles the thread worker
// (`new Worker(new URL(...), { type: 'module' })`); workers must be ES
// modules, since the threads' worker imports emnapi.
//
// (tests/bundlers/run.mjs: `vite build --outDir <dir>`, and the dev
// server.)
import { defineConfig } from 'vite'

// Cross-origin isolation, for the threaded module's SharedArrayBuffer.
const headers = {
  'Cross-Origin-Opener-Policy': 'same-origin',
  'Cross-Origin-Embedder-Policy': 'require-corp',
}

export default defineConfig({
  worker: { format: 'es' },
  server: { headers },
  preview: { headers },
  build: {
    emptyOutDir: true,
    rollupOptions: { input: { single: 'single.html', threads: 'threads.html' } },
  },
  logLevel: 'warn',
})
