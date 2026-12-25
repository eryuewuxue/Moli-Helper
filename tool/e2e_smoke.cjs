/**
 * Browser smoke screenshot helper for the local web preview.
 *
 * Usage:
 *   node tool/e2e_smoke.cjs <output-directory> [base-url]
 *
 * Requires playwright-core (resolved from MOLI_PLAYWRIGHT_PATH or installed
 * next to this project) and Microsoft Edge. This script only drives the local
 * preview; the app itself has no network code.
 */
const fs = require('fs');
const path = require('path');

let chromium;
try {
  ({ chromium } = require('playwright-core'));
} catch (_) {
  const candidate =
    process.env.MOLI_PLAYWRIGHT_PATH ||
    'D:/tools/moli-e2e/node_modules/playwright-core';
  ({ chromium } = require(candidate));
}

const outDir = path.resolve(process.argv[2] || 'build/preview');
const baseUrl = process.argv[3] || 'http://127.0.0.1:8765/';
const edge = 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';

(async () => {
  fs.mkdirSync(outDir, { recursive: true });
  const browser = await chromium.launch({
    executablePath: edge,
    headless: true,
    args: ['--no-sandbox', '--disable-dev-shm-usage'],
  });
  const context = await browser.newContext({
    viewport: { width: 1440, height: 960 },
    deviceScaleFactor: 1,
    locale: 'zh-CN',
  });
  const page = await context.newPage();
  const logs = [];
  page.on('console', (m) => logs.push(`[console:${m.type()}] ${m.text()}`));
  page.on('pageerror', (e) => logs.push(`[pageerror] ${e.message}`));
  await page.goto(baseUrl, { waitUntil: 'load', timeout: 60000 });
  await page.waitForTimeout(9000);
  await page.screenshot({ path: path.join(outDir, '01-empty.png') });
  console.log('title:', await page.title());
  console.log('logs:\n' + logs.join('\n'));
  console.log('screenshot:', path.join(outDir, '01-empty.png'));
  await browser.close();
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
