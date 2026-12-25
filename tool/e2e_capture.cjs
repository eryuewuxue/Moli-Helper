/**
 * Optional browser preview walkthrough. Not part of the app runtime.
 *
 *   node tool/e2e_capture.cjs [output-dir] [base-url]
 *
 * Drives the built local web preview in headless Edge, captures screenshots
 * and exercises sample import, reader paging, typography and reload
 * persistence against the real Drift WASM database.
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
const edge =
  process.env.MOLI_EDGE_PATH ||
  'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';

async function enableSemantics(page) {
  await page.evaluate(() => {
    document.querySelector('flt-semantics-placeholder')?.click();
  });
  await page.waitForTimeout(900);
}

function button(page, text) {
  return page.locator('flt-semantics[role="button"]').filter({ hasText: text }).first();
}

async function shot(page, name) {
  await page.screenshot({ path: path.join(outDir, name) });
  console.log('screenshot', name);
}

(async () => {
  fs.mkdirSync(outDir, { recursive: true });
  const browser = await chromium.launch({
    executablePath: edge,
    headless: true,
    args: ['--no-sandbox', '--disable-dev-shm-usage'],
  });
  const errors = [];
  const logs = [];
  try {
    // ---------------------------------------------------------------- desktop
    const desktop = await browser.newContext({
      viewport: { width: 1440, height: 960 },
      deviceScaleFactor: 1,
      locale: 'zh-CN',
    });
    const page = await desktop.newPage();
    page.on('console', (m) => logs.push(`[${m.type()}] ${m.text()}`));
    page.on('pageerror', (e) => errors.push(e.message));
    await page.goto(baseUrl, { waitUntil: 'load', timeout: 60000 });
    await page.waitForTimeout(6500);
    await enableSemantics(page);
    await shot(page, '01-empty.png');

    await button(page, '试读示例').click({ force: true });
    await page.waitForTimeout(4700);
    await enableSemantics(page);
    await shot(page, '02-shelf.png');
    console.log('shelf text:', (await page.locator('flt-semantics').first().innerText()).slice(0, 130).replace(/\n/g, ' | '));

    // Open the first book (single grid item on a 1440 desktop).
    await page.mouse.click(220, 430);
    await page.waitForTimeout(2800);
    await enableSemantics(page);
    await shot(page, '03-reader-chrome.png');

    // With the chrome visible, tap the third floating action (排版).
    // Coordinates are for the 1440x960 capture viewport.
    await page.mouse.click(788, 920);
    await page.waitForTimeout(1000);
    await shot(page, '05-typography.png');
    // Dismiss the sheet (barrier tap near the top-left corner) and hide chrome.
    await page.mouse.click(120, 120);
    await page.waitForTimeout(700);
    await page.mouse.click(720, 500);
    await page.waitForTimeout(700);
    await shot(page, '04-reader-pure.png');
    await page.mouse.click(720, 500);
    await page.waitForTimeout(500);

    // Reload: IndexedDB should restore the shelf and saved progress.
    await page.waitForTimeout(700);
    await page.reload({ waitUntil: 'load' });
    await page.waitForTimeout(7500);
    await enableSemantics(page);
    const shelfText = await page.locator('flt-semantics').first().innerText();
    console.log('after-reload shelf has continue:', shelfText.includes('继续阅读'), 'has book:', shelfText.includes('茉莉与旧书页'));
    await shot(page, '08-shelf-after-reload.png');
    await desktop.close();

    // ----------------------------------------------------------------- mobile
    const mobile = await browser.newContext({
      viewport: { width: 390, height: 844 },
      deviceScaleFactor: 2,
      locale: 'zh-CN',
    });
    const m = await mobile.newPage();
    m.on('console', (msg) => logs.push(`[mobile:${msg.type()}] ${msg.text()}`));
    m.on('pageerror', (e) => errors.push('mobile: ' + e.message));
    await m.goto(baseUrl, { waitUntil: 'load', timeout: 60000 });
    await m.waitForTimeout(6500);
    await enableSemantics(m);
    await shot(m, '10-mobile-empty.png');
    await button(m, '试读示例').click({ force: true });
    await m.waitForTimeout(3700);
    await enableSemantics(m);
    await shot(m, '11-mobile-shelf.png');
    await m.mouse.click(110, 470);
    await m.waitForTimeout(2600);
    await enableSemantics(m);
    await shot(m, '12-mobile-reader.png');
    await m.mouse.click(195, 400);
    await m.waitForTimeout(700);
    await shot(m, '13-mobile-reader-pure.png');
    await m.mouse.click(195, 400);
    await m.waitForTimeout(500);
    await enableSemantics(m);
    await mobile.close();
  } finally {
    console.log('pageerrors:', JSON.stringify(errors));
    console.log('console-tail:', JSON.stringify(logs.slice(-5)));
    await browser.close();
  }
})().catch((error) => {
  console.error(error);
  process.exit(1);
});
