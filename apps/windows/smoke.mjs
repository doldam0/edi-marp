// This script runs only on an isolated Windows Actions worker.
import { chromium } from '../web/node_modules/playwright/index.mjs'
import { setTimeout as delay } from 'node:timers/promises'
import assert from 'node:assert/strict'

let browser
for (let n = 0; n < 40 && !browser; n++) {
  try {
    browser = await chromium.connectOverCDP('http://127.0.0.1:9322', { timeout: 1500 })
  } catch {
    await delay(500)
  }
}
assert(browser, 'WebView2 did not start')
try {
  const context = browser.contexts()[0]
  const page = context.pages()[0] ?? await context.waitForEvent('page', {timeout: 15000})
  page.on('pageerror', err => console.error(err.message))
  page.on('console', msg => { if (msg.type() === 'error') console.error(msg.text().slice(0,300)) })
  await page.locator('footer').getByText('Windows').waitFor({timeout: 20000})
  const title = page.frameLocator('.stage iframe').locator('h1')
  assert.equal(await title.innerText({ timeout: 20000 }), 'Orbit')
  await page.getByTitle('다음 슬라이드').click()
  await page.locator('.nav').getByText('2 / 4').waitFor({timeout: 10000})
  console.log('WebView2 rendered the deck and advanced to slide 2')
} finally {
  await browser.close()
}

