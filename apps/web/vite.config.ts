import { defineConfig } from 'vite'
export default defineConfig({
  base: './',
  build: { target: 'es2022', chunkSizeWarningLimit: 3500 },
  server: { host: '127.0.0.1' },
})
