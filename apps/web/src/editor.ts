import * as monaco from 'monaco-editor/esm/vs/editor/editor.api'
import { registerAssistance } from './assistance'
import 'monaco-editor/esm/vs/basic-languages/css/css.contribution'
import EditorWorker from 'monaco-editor/esm/vs/editor/editor.worker?worker'
import { initVimMode, VimMode } from 'monaco-vim'
import { markdown } from './workspace'

Object.assign(self, { MonacoEnvironment: { getWorker: () => new EditorWorker() } })
monaco.editor.defineTheme('edi', {
  base: 'vs',
  inherit: true,
  rules: [
    { token: 'keyword', foreground: '244cc6', fontStyle: 'bold' },
    { token: 'keyword.code', foreground: '833cb6', fontStyle: '' },
    { token: 'tag', foreground: '833cb6' },
    { token: 'attribute.name', foreground: '0066b8' },
    { token: 'string.html', foreground: 'b03a52' },
    { token: 'number', foreground: '0066b8' },
    { token: 'strong', fontStyle: 'bold' },
    { token: 'emphasis', fontStyle: 'italic' },
    { token: 'comment', foreground: '70838b' },
    { token: 'string', foreground: 'b03a52' },
  ],
  colors: {
    'editor.lineHighlightBackground': '#f4f7fd',
    'editorLineNumber.foreground': '#9099aa',
    'editor.selectionBackground': '#d6e2ff',
  },
})
export type Editor = monaco.editor.IStandaloneCodeEditor
export function mount(
  el: HTMLElement,
  changed: () => void,
  cursor: (line: number) => void,
  save: () => void,
  context: Parameters<typeof registerAssistance>[1],
) {
  const editor = monaco.editor.create(el, {
    model: null,
    automaticLayout: true,
    wordBasedSuggestions: 'off',
    quickSuggestions: { other: true, comments: true, strings: true },
    suggest: { showWords: false, preview: false },
    quickSuggestionsDelay: 90,
    theme: 'edi',
    fontSize: 15,
    lineHeight: 25,
    fontFamily: '"SF Mono", Consolas, "Liberation Mono", monospace',
    minimap: { enabled: false },
    wordWrap: 'on',
    lineNumbersMinChars: 3,
    folding: false,
    scrollBeyondLastLine: false,
    padding: { top: 19, bottom: 48 },
    tabSize: 2,
    links: false,
    stickyScroll: { enabled: false },
    overviewRulerLanes: 0,
    renderLineHighlight: 'line',
    unicodeHighlight: { ambiguousCharacters: false, nonBasicASCII: false },
    scrollbar: { verticalScrollbarSize: 8 },
    ariaLabel: '마크다운 편집기',
  })
  registerAssistance(editor, context)
  editor.onDidChangeModelContent(changed)
  editor.onDidChangeCursorPosition((e) => cursor(e.position.lineNumber))
  VimMode.Vim.defineEx('write', 'w', save)
  return editor
}
export function vim(editor: Editor, status: HTMLElement) {
  status.replaceChildren()
  return initVimMode(editor, status)
}
export function model(path: string, value: string) {
  return monaco.editor.createModel(
    value,
    markdown.test(path) ? 'markdown' : path.endsWith('.css') ? 'css' : 'plaintext',
  )
}
export function insert(
  editor: Editor,
  text: string,
  range: monaco.Range | null = editor.getSelection(),
) {
  if (!range) return
  editor.pushUndoStop()
  editor.executeEdits('edi', [{ range, text, forceMoveMarkers: true }])
  editor.pushUndoStop()
  editor.focus()
}
export function wrap(editor: Editor, mark: string) {
  const m = editor.getModel()
  let r = editor.getSelection() as monaco.Range | null
  if (!m || !r) return
  const [a, b] = mark === 'comment' ? ['<!-- ', ' -->'] : [mark, mark]
  if (r.isEmpty()) {
    const n = r.startLineNumber,
      line = m.getLineContent(n)
    const start = line.match(
      mark === 'comment' ? /^\s*/ : /^\s*(?:(?:#{1,6}|[-*+]|\d+[.)])\s+)?/,
    )![0].length
    r = new monaco.Range(n, start + 1, n, Math.max(start, line.trimEnd().length) + 1)
  }
  const body = m.getValueInRange(r)
  const lo = m.getOffsetAt(r.getStartPosition()),
    hi = m.getOffsetAt(r.getEndPosition())
  const wrapped =
    body.startsWith(a) &&
    body.endsWith(b) &&
    body.length >= a.length + b.length &&
    !(mark === '*' && body.startsWith('**') && !body.startsWith('***'))
  const around =
    !wrapped &&
    lo >= a.length &&
    m.getValue().slice(lo - a.length, lo) === a &&
    m.getValue().slice(hi, hi + b.length) === b
  if (around)
    r = monaco.Range.fromPositions(m.getPositionAt(lo - a.length), m.getPositionAt(hi + b.length))
  const inner = wrapped ? body.slice(a.length, -b.length) : body
  insert(editor, wrapped || around ? inner : a + body + b, r)
  const start = lo + (around ? -a.length : wrapped ? 0 : a.length)
  editor.setSelection(
    monaco.Range.fromPositions(m.getPositionAt(start), m.getPositionAt(start + inner.length)),
  )
}
export function theme(editor: Editor, value: string) {
  const m = editor.getModel()!
  const old = m.getValue()
  const head = old.match(/^---\r?\n[\s\S]*?\r?\n---(?=\s|$)/)?.[0]
  const next = head
    ? /^theme\s*:/m.test(head)
      ? head.replace(/^theme\s*:.*$/m, 'theme: ' + value)
      : head.replace(/^---/, '---\ntheme: ' + value)
    : '---\nmarp: true\ntheme: ' + value + '\n---\n\n'
  insert(
    editor,
    next,
    monaco.Selection.fromPositions(m.getPositionAt(0), m.getPositionAt(head?.length ?? 0)),
  )
}
