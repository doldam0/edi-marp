import { defineConfig } from '@playwright/test'
export default defineConfig({
  use: {
    baseURL: 'http://127.0.0.1:4318',
    channel: process.env.BROWSER_CHANNEL || undefined,
    viewport: { width: 1360, height: 840 },
  },
  webServer: {
    command: 'npm exec vite -- preview --port 4318 --strictPort',
    url: 'http://127.0.0.1:4318',
  },
  workers: 1,
  timeout: 25000,
  expect: { timeout: 7000 },
})
