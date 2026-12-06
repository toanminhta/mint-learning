import { defineConfig, devices } from '@playwright/test';

const channel = process.env.MINT_BROWSER_CHANNEL as 'chrome' | 'msedge' | undefined;
const port = process.env.MINT_TEST_PORT ?? '4173';

export default defineConfig({
  testDir: './tests/e2e',
  fullyParallel: true,
  workers: 2,
  retries: process.env.CI ? 1 : 0,
  use: { baseURL: 'http://127.0.0.1:' + port + '/mint-learning/', trace: 'retain-on-failure' },
  projects: [
    { name: 'desktop', use: { ...devices['Desktop Chrome'], channel } },
    { name: 'mobile', use: { ...devices['Pixel 7'], channel } },
  ],
  globalSetup: './tests/e2e/global-setup.mjs',
});
