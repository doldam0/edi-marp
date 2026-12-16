// Imported only in the Windows integration-test build. Run within WebView2
// without opening a debugging port on the installed application.
import type { Session } from './session'

async function waitFor(label: string, ready: () => boolean) {
  for (let i = 0; i < 200; i++) {
    if (ready()) return
    await new Promise((resolve) => setTimeout(resolve, 50))
  }
  throw new Error(label)
}

export async function verifyEditor(session: Session) {
  const { editor } = session
  await waitFor('initial render', () => !session.busy)
  if (session.error || !session.deck?.slides[0]?.includes('Orbit')) {
    throw new Error(session.error || 'Missing sample slide')
  }
  session.jump(1)
  await waitFor('slide navigation', () => document.querySelector('.nav')?.textContent?.includes('2 / 4') ?? false)
  const reset = (value: string) => {
    editor.setValue(value)
    editor.setPosition(editor.getModel()!.getFullModelRange().getEndPosition())
    editor.focus()
  }
  async function complete(text: string, label: string) {
    await new Promise((resolve) => setTimeout(resolve, 150))
    for (const char of text) {
      editor.trigger('keyboard', 'type', { text: char })
      await new Promise((resolve) => setTimeout(resolve, 50))
    }
    editor.trigger('keyboard', 'editor.action.triggerSuggest', {})
    await waitFor('suggest ' + label, () => {
      const row = document.querySelector('.suggest-widget.visible .monaco-list-row.focused')
      return row?.textContent?.includes(label) ?? false
    })
    editor.trigger('keyboard', 'acceptSelectedSuggestion', {})
  }
  reset('')
  await complete('<im', 'img')
  await complete('orb', 'assets/orbit.svg')
  if (editor.getValue() !== '<img src="assets/orbit.svg" alt="">') throw new Error('image path')
  await waitFor('HTML highlighting', () => {
    const tokens = document.querySelectorAll('.view-lines .view-line span > span')
    const color = (part: string) => {
      const token = Array.from(tokens).find((el) => el.textContent?.includes(part))
      return token && getComputedStyle(token).color
    }
    return (
      color('<img') === 'rgb(131, 60, 182)' &&
      color('src') === 'rgb(0, 102, 184)' &&
      color('orbit.svg') === 'rgb(176, 58, 82)'
    )
  })
  reset('```python\n')
  await complete('pri', 'print')
  editor.trigger('keyboard', 'type', { text: '(42) # test' })
  await waitFor('code highlighting', () => {
    const tokens = document.querySelectorAll('.view-lines .view-line:nth-child(2) span > span')
    return new Set(Array.from(tokens, (el) => getComputedStyle(el).color)).size >= 4
  })
  editor.trigger('keyboard', 'type', { text: '\n```' })
  await new Promise((resolve) => setTimeout(resolve, 250))
  if (document.querySelector('.suggest-widget.visible')) throw new Error('closing fence')
  if (!editor.getValue().includes('print(42)')) throw new Error('keyword completion')
}
