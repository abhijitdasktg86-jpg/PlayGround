#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"

run() { /usr/bin/time -p "$@"; }
: "${CAPTURE_URL:?Set CAPTURE_URL to the exact preview URL}"
: "${CAPTURE_DIR:?Set CAPTURE_DIR to an evidence directory outside the project}"
run node --input-type=module <<'NODE'
import { createRequire } from 'node:module';
import { mkdirSync } from 'node:fs';
import { resolve, join } from 'node:path';

const project = process.cwd();
const url = process.env.CAPTURE_URL;
const output = resolve(process.env.CAPTURE_DIR);
const runtime = join(process.env.HOME, '.local/share/omgithub-playwright');
const require = createRequire(join(runtime, 'package.json'));
const log = (label, start) => console.log(`[timing] ${label}: ${Math.round(performance.now() - start)} ms`);
const transient = error => Object.assign(error instanceof Error ? error : new Error(String(error)), { exitCode: 75 });
let browser;
let exitCode = 0;
try {
  const parsed = new URL(url);
  if (!['http:', 'https:'].includes(parsed.protocol)) throw new Error('CAPTURE_URL must use HTTP or HTTPS.');
  if (output === project || output.startsWith(project + '/')) throw new Error('CAPTURE_DIR must be outside the project source tree.');
  const start = performance.now();
  mkdirSync(output, { recursive: true });
  log('create capture directory', start);

  const { chromium } = require('playwright');
  const configPath = join(runtime, process.platform === 'darwin' ? 'metal.json' : 'linux.json');
  const config = require('node:fs').readFileSync(configPath, 'utf8');
  const browserConfig = JSON.parse(config).browser;
  if (process.platform === 'linux') {
    process.env.DISPLAY ||= ':' + require('node:fs').readFileSync(join(runtime, 'display'), 'utf8').trim();
  }
  let stamp = performance.now();
  try {
    browser = await chromium.launch({ ...browserConfig.launchOptions, timeout: 30000 });
  } catch (error) {
    throw transient(`Browser launch failed: ${error.message}`);
  } finally { log('launch browser', stamp); }

  for (const [name, width, height] of [['desktop', 1440, 900], ['mobile', 390, 844]]) {
    stamp = performance.now();
    const page = await browser.newPage({ viewport: { width, height } }).catch(error => { throw transient(`Could not create ${name} page: ${error.message}`); });
    try {
      page.setDefaultTimeout(30000);
      const pageErrors = [];
      page.on('pageerror', error => pageErrors.push(error.message));
      let response;
      try {
        response = await page.goto(url, { waitUntil: 'load', timeout: 45000 });
      } catch (error) {
        throw transient(`Navigation failed for ${name}: ${error.message}`);
      }
      if (!response) throw transient(`Navigation returned no response for ${name}.`);
      if (!response.ok()) {
        const status = response.status();
        if ([408, 425, 429, 500, 502, 503, 504].includes(status)) throw transient(`Temporary HTTP ${status} response at ${url}`);
        throw new Error(`Preview returned HTTP ${status} at ${url}`);
      }
      try {
        await page.locator('body').waitFor({ state: 'visible', timeout: 15000 });
        await page.waitForFunction(() => document.fonts.status === 'loaded', undefined, { timeout: 15000 });
        await page.waitForFunction(() => {
          const app = document.querySelector('#app');
          const canvas = app?.querySelector('canvas');
          return !!app && !!canvas && canvas.width > 0 && canvas.height > 0 && app.getBoundingClientRect().width > 0;
        }, undefined, { timeout: 20000 });
        await page.waitForTimeout(1200);
      } catch (error) {
        if (pageErrors.length) throw new Error(`Application rendering failed: ${pageErrors.join('; ')}`);
        throw new Error(`Page loaded but rendered app did not become ready: ${error.message}`);
      }
      if (pageErrors.length) throw new Error(`Application JavaScript error: ${pageErrors.join('; ')}`);
      const title = await page.title();
      if (!title.trim()) throw new Error('Rendered page has no document title.');
      try {
        await page.screenshot({ path: join(output, `final-${name}.png`), timeout: 30000 });
      } catch (error) {
        if (!browser.isConnected() || /timeout|closed|target.*destroyed/i.test(error.message)) throw transient(`Screenshot infrastructure failed for ${name}: ${error.message}`);
        throw error;
      }
      console.log(`Captured ${name} ${width}x${height}: ${title}`);
    } finally {
      await page.close().catch(error => { throw transient(`Could not close ${name} page: ${error.message}`); });
      log(`navigate/render/capture ${name}`, stamp);
    }
  }
} catch (error) {
  console.error(error?.stack || error);
  exitCode = error?.exitCode || 1;
} finally {
  if (browser) {
    const stamp = performance.now();
    try { await browser.close(); }
    catch (error) { console.error(`Browser cleanup failed: ${error.message}`); exitCode ||= 75; }
    log('close browser', stamp);
  }
}
process.exitCode = exitCode;
NODE
