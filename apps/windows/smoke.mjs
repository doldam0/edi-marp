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
  const lines = page.locator('.view-lines')
  await lines.locator('.view-line').first().click()
  async function complete(input, choice) {
    await page.keyboard.type(input, { delay: 50 })
    await page.locator('.suggest-widget.visible .monaco-list-row.focused')
      .filter({ hasText: choice }).waitFor({ timeout: 8000 })
    await page.keyboard.press('Tab')
  }
  await page.keyboard.press('Control+a')
  await page.keyboard.press('Backspace')
  await complete('<im', 'img')
  await complete('orb', 'assets/orbit.svg')
  assert.match((await lines.innerText()).replaceAll('\u00a0', ' '), /<img src="assets\/orbit.svg" alt="">/)
  await page.keyboard.press('Control+a')
  await page.keyboard.insertText('```python\n')
  await complete('pri', 'print')
  await page.keyboard.insertText('(42) # test\n```')
  const colors = await lines.locator('.view-line').nth(1).locator('span > span').evaluateAll(
    tokens => tokens.map(t => getComputedStyle(t).color),
  )
  assert(new Set(colors).size >= 4)
  console.log('WebView2 passed slide navigation, HTML, image completion and code highlighting')
} finally {
  await browser.close()
}

