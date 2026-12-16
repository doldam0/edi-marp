import * as monaco from 'monaco-editor/esm/vs/editor/editor.api'
import 'monaco-editor/esm/vs/editor/contrib/suggest/browser/suggestController'
import { conf, language } from 'monaco-editor/esm/vs/basic-languages/markdown/markdown.js'
import vocabulary from '../../../EdiMarp/Resources/EditorVocabulary.json'
import { image, relative, type Project } from './workspace'

const { languages, Range } = monaco
const { keywords, directives, tags, local, aliases } = vocabulary
const words = new Map(Object.entries(keywords).map(([id, text]) => [id, text.split(' ')]))
const names = new Map(Object.entries(aliases))
const fences: monaco.languages.IMonarchLanguageRule[] = []
for (const [id, list] of words) {
  const ids = [
    id,
    ...Array.from(names)
      .filter(([, value]) => value === id)
      .map(([alias]) => alias),
  ]
  const pattern = ids.map((s) => s.replaceAll('+', '\\+')).join('|')
  for (const delimiter of ['```', '~~~']) {
    fences.push([
      new RegExp('^ {0,3}' + delimiter + '[ \\t]*(?:' + pattern + ')(?:\\s.*)?$', 'i'),
      { token: 'string', next: delimiter === '~~~' ? '@tilde' : '@codeblockgh', nextEmbedded: id },
    ])
  }
  if (id === 'css') continue
  languages.register({ id })
  const comments: monaco.languages.IMonarchLanguageRule[] = ['shell', 'python', 'yaml'].includes(id)
    ? [[/#.*/, 'comment']]
    : id === 'json'
      ? []
      : [
          [id === 'sql' ? /--.*/ : /\/\/.*/, 'comment'],
          [/\/\*/, 'comment', '@block'],
        ]
  languages.setMonarchTokensProvider(id, {
    keywords: list,
    ignoreCase: id === 'sql',
    tokenizer: {
      root: [
        ...comments,
        [/"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|`[^`]*`/, 'string'],
        [/\b(?:0x[\da-fA-F]+|\d+(?:\.\d+)?)\b/, 'number'],
        [/[\w$]+/, { cases: { '@keywords': 'keyword.code', '@default': '' } }],
      ],
      block: [
        [/\*\//, 'comment', '@pop'],
        [/[^*]+|\*/, 'comment'],
      ],
    },
  })
}

// Share the Markdown HTML states with explicit HTML fences. Monaco's
// default attribute rule splits data-* names and misses unquoted values.
const tag: monaco.languages.IMonarchLanguageRule[] = [
  [
    /([a-zA-Z_:][\w:.-]*)(\s*=\s*)("[^"]*"|'[^']*'|[^\s"'=<>`]+)/,
    ['attribute.name.html', 'delimiter.html', 'string.html'],
  ],
  [/[a-zA-Z_:][\w:.-]*/, 'attribute.name.html'],
  ...language.tokenizer.tag,
]
languages.register({ id: 'html', aliases: ['HTML', 'htm'] })
languages.setMonarchTokensProvider('html', {
  ...language,
  tokenPostfix: '.html',
  tokenizer: { ...language.tokenizer, root: language.tokenizer.html, tag },
})

languages.register({ id: 'markdown', extensions: ['.md', '.markdown'] })
languages.setLanguageConfiguration('markdown', {
  ...conf,
  autoClosingPairs: conf.autoClosingPairs?.filter((pair) => pair.open !== '<'),
})
languages.setMonarchTokensProvider('markdown', {
  ...language,
  tokenizer: {
    ...language.tokenizer,
    tag,
    root: [
      ...fences,
      [/^ {0,3}```\s*html?\s*$/, { token: 'string', next: '@codeblockgh', nextEmbedded: 'html' }],
      [/^ {0,3}~~~\s*html?\s*$/, { token: 'string', next: '@tilde', nextEmbedded: 'html' }],
      [/^ {0,3}#{1,6}\s+(?=.*<\/?[a-zA-Z])/, 'keyword'],
      [
        /^(\s*<!--\s*)(_?[a-zA-Z]+)(\s*:)(.*?)(-->)/,
        ['comment', 'keyword', 'comment', 'string', 'comment'],
      ],
      ...language.tokenizer.root,
    ],
    tilde: [
      [/^\s*~~~\s*$/, { token: 'string', next: '@pop', nextEmbedded: '@pop' }],
      [/.+/, 'variable.source'],
    ],
  },
})

type Context = () => { project: Project; themes: string[] }
const kind = languages.CompletionItemKind
export function registerAssistance(editor: monaco.editor.IStandaloneCodeEditor, context: Context) {
  const provider = languages.registerCompletionItemProvider(['markdown', 'css'], {
    triggerCharacters: ['<', '/', '(', '"', "'", ':', ' ', '`', '~', '.', '_'],
    provideCompletionItems(model, pos, trigger) {
      if (model !== editor.getModel()) return
      const n = pos.lineNumber,
        col = pos.column
      const line = model.getLineContent(n)
      const before = line.slice(0, col - 1)
      const after = line.slice(col - 1)
      function item(
        prefix: string,
        label: string,
        type: monaco.languages.CompletionItemKind,
        text = label,
      ) {
        return {
          label,
          kind: type,
          insertText: text,
          range: new Range(n, col - prefix.length, n, col),
        }
      }
      // Use Monaco's existing embedded tokens rather than scanning a large deck on each key.
      const tokenModel = model as monaco.editor.ITextModel & {
        getLanguageIdAtPosition(line: number, column: number): string
      }
      const manual = trigger.triggerKind === languages.CompletionTriggerKind.Invoke
      if (!manual && /^ {0,3}(?:```|~~~)\s*$/.test(before)) return
      const lang = tokenModel.getLanguageIdAtPosition(n, Math.max(1, col - 1))
      const list = words.get(lang)
      if (list) {
        const prefix = before.match(lang === 'css' ? /[\w-]*$/ : /\w*$/)![0]
        if ((!prefix && before.length) || list.includes(prefix)) return
        return { suggestions: list.map((word) => item(prefix, word, kind.Keyword)) }
      }
      const path = before.match(/(?:!\[[^\]]*\]\(\s*|<img\b[^>]*?\bsrc\s*=\s*["'])([^"')<>]*)$/i)
      if (path) {
        const { project } = context()
        const suffix = path[0].startsWith('!') && !after.startsWith(')') ? ')' : ''
        const suggestions = []
        for (const file of project.files.keys()) {
          if (!image.test(file)) continue
          const url = relative(project.deck, file)
            .replaceAll('(', '%28')
            .replaceAll(')', '%29')
            .replaceAll("'", '%27')
          const label = decodeURIComponent(url)
          const typed = path[1]
          const query = typed.replace(/^\.\//, '').toLowerCase()
          if (!label.toLowerCase().includes(query) && !url.toLowerCase().includes(query)) continue
          suggestions.push({
            ...item(typed, label, kind.File, url + suffix),
            filterText: typed + label,
          })
        }
        return { suggestions, incomplete: true }
      }
      const tag = before.match(/<(\/?[a-zA-Z0-9]*)$/)
      if (tag) {
        const closing = tag[1].startsWith('/')
        return {
          suggestions: Object.entries(tags).flatMap(([name, template]) => {
            if (closing && !template.includes('</')) return []
            const label = (closing ? '/' : '') + name
            const text = after.startsWith('>') ? label : closing ? label + '>' : template
            return [
              {
                ...item(tag[1], label, kind.Snippet, text),
                insertTextRules: languages.CompletionItemInsertTextRule.InsertAsSnippet,
                command:
                  name === 'img' && text === template
                    ? { id: 'editor.action.triggerSuggest', title: '이미지' }
                    : undefined,
              },
            ]
          }),
        }
      }
      const fence = before.match(/^ {0,3}(?:```|~~~)\s*([\w+#-]*)$/)
      if (fence)
        return { suggestions: [...words.keys()].map((id) => item(fence[1], id, kind.Module)) }
      const comment = before.trimStart().startsWith('<!--')
      const body = before.trimStart().replace(/^<!--\s*/, '')
      if (!/^[\w]*(?:\s*:\s*[\w:.-]*)?$/.test(body)) return
      if (!comment) {
        if (n === 1 || model.getLineContent(1).trim() !== '---') return
        const end = model.findNextMatch(
          '^(---|\\.\\.\\.)\\s*$',
          { lineNumber: 2, column: 1 },
          true,
          false,
          null,
          false,
        )
        if (end && end.range.startLineNumber > 1 && end.range.startLineNumber <= n) return
      }
      const colon = body.indexOf(':')
      if (colon >= 0) {
        const key = body.slice(0, colon).trim().replace(/^_/, '')
        const prefix = body.slice(colon + 1).trimStart()
        const values =
          key === 'theme'
            ? context().themes
            : (Object.entries(directives).find(([k]) => k === key)?.[1] ?? [])
        return { suggestions: values.map((v) => item(prefix, v, kind.Value)) }
      }
      const keys = Object.keys(directives)
      if (comment) keys.push(...local.map((k) => '_' + k))
      return {
        suggestions: keys.map((k) =>
          item(body, k, kind.Property, k + (after.startsWith(':') ? '' : ': ')),
        ),
      }
    },
  })
  editor.onDidDispose(() => provider.dispose())
}
