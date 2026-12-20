// Проверки адаптивности интерфейса на фикстурах, без API и тестовых аккаунтов.
import { defineConfig } from '@playwright/test'

const url = 'http://127.0.0.1:4176'
export default defineConfig({
  testDir: './e2e-fixtures',
  use: {
    baseURL: url,
    launchOptions: { executablePath: process.env.E2E_CHROMIUM_PATH },
  },
  webServer: {
    command: 'npm run dev -- --host 127.0.0.1 --port 4176 --strictPort',
    url,
    env: { VITE_API_BASE_URL: '' },
  },
})
