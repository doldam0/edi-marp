import { test, expect } from '@playwright/test'

test.beforeEach(async ({ page }) => {
  await page.goto('/')
  await expect(page.locator('.thumbs iframe')).toHaveCount(4)
})
test('Marp, manual compilation, autosave, undo and keyboard save', async ({ page }) => {
  const slide = page.frameLocator('.stage iframe')
  await expect(slide.locator('h1')).toHaveText('Orbit')
  await expect(slide.locator('section')).toHaveCSS('background-image', /data:image\/svg/)
  await page.locator('.view-lines').getByText('Orbit', { exact: false }).last().click()
  await page.keyboard.press(process.platform === 'darwin' ? 'Meta+ArrowUp' : 'Control+Home')
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.insertText('# 편집 중\n\n---\n\n# 슬라이드 2')
  await expect(page.getByText('브라우저에 저장됨')).toBeVisible()
  await expect(slide.locator('h1')).toHaveText('Orbit')
  await page.keyboard.press(process.platform === 'darwin' ? 'Meta+ArrowUp' : 'Control+Home')
  await page.keyboard.press('Control+r')
  await expect(slide.locator('h1')).toHaveText('편집 중')
  await expect(page.locator('.thumbs iframe')).toHaveCount(2)
  await page.keyboard.press('Control+b')
  await page.keyboard.press('Control+s')
  await expect(slide.locator('h1 strong')).toHaveText('편집 중')
  await page.keyboard.press('ControlOrMeta+z')
  await page.keyboard.press('Control+s')
  await expect(slide.locator('h1 strong')).toHaveCount(0)
  await page.reload()
  await expect(slide.locator('h1')).toHaveText('편집 중')
})
test('file move, custom theme, presentation and exports', async ({ page }) => {
  await page.getByRole('button', { name: '파일', exact: true }).click()
  await page
    .getByTitle('orbit.css', { exact: true })
    .dragTo(page.getByTitle('assets', { exact: true }))
  await expect(page.getByTitle('assets/orbit.css')).toBeVisible()
  await page.getByTitle('테마').selectOption('paper')
  await expect(page.locator('.tools em')).toHaveCount(0)
  await page.getByTitle('발표', { exact: true }).click()
  await page.keyboard.press('ArrowRight')
  await expect(page.locator('.present .nav span')).toHaveText('2 / 4')
  await page.keyboard.press('Escape')
  await expect(page.locator('.present')).toHaveCount(0)
  for (const [label, ext] of [
    ['HTML 슬라이드', 'html'],
    ['워크스페이스 ZIP', 'zip'],
    ['현재 파일 저장', 'md'],
  ]) {
    await page.getByTitle('내보내기').click()
    const downloaded = page.waitForEvent('download')
    await page.getByText(label, { exact: true }).click()
    const file = await downloaded
    expect(file.suggestedFilename()).toMatch(new RegExp('[.]' + ext + '$'))
    expect(await file.failure()).toBeNull()
  }
})
test('Vim, offline reload, file import and script isolation', async ({ page, context }) => {
  await page.getByTitle('설정').click()
  await page.getByText('Vim 모드').click()
  await expect(page.locator('.vim')).toContainText('NORMAL')
  await page.evaluate(async () => {
    await navigator.serviceWorker.ready
  })
  await context.setOffline(true)
  await page.reload()
  await expect(page.locator('.thumbs iframe')).toHaveCount(4)
  const chooser = page.waitForEvent('filechooser')
  await page.getByTitle('파일 가져오기').click()
  await (
    await chooser
  ).setFiles({
    name: 'test.md',
    mimeType: 'text/markdown',
    buffer: Buffer.from('# Hello\n\n<script>parent.location="https://example.org"</script>'),
  })
  await expect(page.frameLocator('.stage iframe').locator('h1')).toHaveText('Hello')
  await expect(page.frameLocator('.stage iframe').locator('script')).toHaveCount(0)
  await expect(page.locator('.filename')).toContainText('test.md')
})

test('imported drafts remain available and filenames survive reload', async ({ page }) => {
  const chooser = page.waitForEvent('filechooser')
  await page.getByTitle('파일 가져오기').click()
  await (
    await chooser
  ).setFiles({ name: '한글.md', mimeType: 'text/markdown', buffer: Buffer.from('# 저장 테스트') })
  await expect(page.frameLocator('.stage iframe').locator('h1')).toHaveText('저장 테스트')
  await page.reload()
  await expect(page.locator('.filename')).toHaveText('한글.md')
  await page.getByTitle('브라우저에 저장한 문서').click()
  await page.locator('.history .popup').getByText('Orbit.md').click()
  await expect(page.frameLocator('.stage iframe').locator('h1')).toHaveText('Orbit')
})

test('narrow screen shows an accessible compile button and slide', async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 })
  await page.reload()
  await page.locator('header .primary').click()
  await expect(page.locator('.stage iframe')).toBeVisible()
  await expect(page.locator('aside')).toHaveCount(0)
  expect(await page.locator('header').evaluate((el) => el.scrollWidth <= el.clientWidth)).toBe(true)
})

test('a writable folder loads nested assets and saves the active deck', async ({ page }) => {
  await page.addInitScript(() => {
    Object.defineProperty(window, 'showDirectoryPicker', {
      value: async () => {
        const root = await navigator.storage.getDirectory()
        const dir = await root.getDirectoryHandle('강의', { create: true })
        const file = await dir.getFileHandle('deck.md', { create: true })
        const stream = await file.createWritable()
        await stream.write('# Workspace')
        await stream.close()
        return root
      },
    })
  })
  await page.reload()
  await page.getByTitle('폴더 열기').click()
  await expect(page.frameLocator('.stage iframe').locator('h1')).toHaveText('Workspace')
  await page.getByTitle('강의', { exact: true }).click()
  await expect(page.getByTitle('강의/deck.md', { exact: true }).first()).toBeVisible()
  await page.locator('.view-lines').getByText('Workspace', { exact: false }).first().click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.insertText('# Updated')
  await page.keyboard.press('Control+s')
  await expect(page.frameLocator('.stage iframe').locator('h1')).toHaveText('Updated')
  expect(
    await page.evaluate(async () => {
      const root = await navigator.storage.getDirectory()
      const dir = await root.getDirectoryHandle('강의')
      const file = await dir.getFileHandle('deck.md')
      return (await file.getFile()).text()
    }),
  ).toBe('# Updated')
})

test('Marp, HTML, image paths and fenced programming languages', async ({ page }) => {
  const keys = page.keyboard
  const lines = page.locator('.view-lines')
  const widget = page.locator('.suggest-widget.visible')
  await lines.getByText('Orbit', { exact: false }).last().click()
  async function reset(text = '') {
    await keys.press('Escape')
    await keys.press('ControlOrMeta+a')
    await keys.press('Backspace')
    if (text) await keys.insertText(text)
  }
  async function complete(input: string, choice: string) {
    await keys.type(input, { delay: 50 })
    await expect(widget.locator('.monaco-list-row.focused')).toContainText(choice)
    await keys.press('Tab')
  }
  await reset('---\nmarp: true\n')
  await complete('the', 'theme')
  await complete('or', 'orbit')
  await expect(lines).toContainText('theme: orbit')
  await reset()
  await complete('<!-- _cl', '_class')
  await expect(lines).toContainText('<!-- _class:')
  await reset()
  await complete('<di', 'div')
  await keys.insertText('한글')
  await expect(lines).toHaveText('<div>한글</div>')
  await reset()
  await complete('<im', 'img')
  await complete('orb', 'assets/orbit.svg')
  await expect(lines).toHaveText('<img src="assets/orbit.svg" alt="">')
  await reset()
  await complete('![](or', 'assets/orbit.svg')
  await expect(lines).toHaveText('![](assets/orbit.svg)')
  await reset('```python\n')
  await complete('pri', 'print')
  await keys.insertText('(42) # test\n```')
  const colors = await lines
    .locator('.view-line')
    .nth(1)
    .locator('span > span')
    .evaluateAll((tokens) => tokens.map((t) => getComputedStyle(t).color))
  expect(new Set(colors).size).toBeGreaterThanOrEqual(4)
  await reset('```python\nprint(42)\n')
  await keys.type('```')
  await page.waitForTimeout(250)
  await expect(widget).toHaveCount(0)
  await keys.press('Enter')
  await expect(lines.locator('.view-line').nth(2)).toHaveText('```')
  await reset()
  await keys.type('pri')
  await page.waitForTimeout(250)
  await expect(widget).toHaveCount(0)
})

test('HTML in Markdown separates tag, attribute, value and body colors', async ({ page }) => {
  const lines = page.locator('.view-lines')
  await lines.getByText('Orbit', { exact: false }).last().click()
  await page.keyboard.press('ControlOrMeta+a')
  await page.keyboard.insertText(
    [
      '한글 <div data-id="a > b">본문</div>',
      '<img',
      "  src='a.png' width=300 />",
      '`<span>` <!-- <br> -->',
      '```html',
      '<strong>HTML</strong>',
      '```',
      '# <em>Title</em>',
    ].join('\n'),
  )
  const tokenSpan = (token: string) =>
    lines.locator('.view-line span > span').filter({ hasText: token }).first()
  await expect(lines).toContainText('Title')
  for (const token of ['<div', '</div>', '<img', '<strong', '<em>']) {
    await expect(tokenSpan(token), token).toHaveCSS('color', 'rgb(131, 60, 182)')
  }
  for (const token of ['data-id', 'src', 'width']) {
    await expect(tokenSpan(token), token).toHaveCSS('color', 'rgb(0, 102, 184)')
  }
  for (const token of ['a.png', '300']) {
    await expect(tokenSpan(token), token).toHaveCSS('color', 'rgb(176, 58, 82)')
  }
  for (const token of ['본문', '<span>', '<br>']) {
    await expect(tokenSpan(token), token).not.toHaveCSS('color', 'rgb(131, 60, 182)')
  }
})
