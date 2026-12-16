import { invoke } from '@tauri-apps/api/core'
import * as edit from './editor'
import { render, inputs, documentFor, printDeck, type Deck } from './render'
import {
  desktop,
  restore,
  type Project,
  openProject,
  markdown,
  nameOf,
  parent,
  draft,
  write,
  move,
  readInput,
  unique,
  relative,
  download,
  zip,
  join,
  image,
} from './workspace'

export class Session {
  editor!: edit.Editor
  active = ''
  deck?: Deck
  index = 0
  stale = true
  line = 1
  busy = false
  error = ''
  saved = ''
  presenting = false
  panel: 'slides' | 'files' | 'none' = 'slides'
  expanded = new Set<string>()
  private models = new Map<string, ReturnType<typeof edit.model>>()
  private dirty = new Set<string>()
  private views = new Map<string, ReturnType<edit.Editor['saveViewState']>>()
  private revision = 0
  private timer = 0
  private writes = Promise.resolve()
  constructor(
    public p: Project,
    public update: () => void,
  ) {}
  get text() {
    return String(this.p.files.get(this.p.deck))
  }
  get hasChanges() {
    return !!this.dirty.size
  }
  report = (e: unknown) => {
    if (e instanceof DOMException && e.name === 'AbortError') return
    this.error = e instanceof Error ? e.message : String(e)
    this.update()
  }
  run = async (task: () => Promise<unknown>) => {
    if (this.busy) return
    this.busy = true
    this.error = ''
    this.update()
    try {
      await task()
    } catch (e) {
      this.report(e)
    } finally {
      this.busy = false
      this.update()
    }
  }
  mount(el: HTMLElement) {
    this.editor = edit.mount(
      el,
      () => {
        if (!this.active) return
        this.p.files.set(this.active, this.editor.getValue())
        this.dirty.add(this.active)
        this.revision++
        this.saved = ''
        this.stale = true
        clearTimeout(this.timer)
        this.timer = window.setTimeout(() => this.flush().catch(this.report), 700)
        this.update()
      },
      (line) => {
        this.line = line
        if (
          !this.stale &&
          this.deck &&
          this.active === this.p.deck &&
          this.editor.getSelection()?.isEmpty()
        ) {
          this.index = Math.max(
            0,
            this.deck.lines.findLastIndex((start) => start <= line),
          )
        }
        this.update()
      },
      () => this.save(),
      () => ({
        project: this.p,
        themes: this.deck?.themes ?? ['default', 'gaia', 'uncover', 'paper', 'noir'],
      }),
    )
    this.open(this.p.deck)
    void this.compile()
  }
  private async persist() {
    const p = this.p
    if (p.kind === 'local') {
      const rev = this.revision
      await draft(p)
      if (rev === this.revision) this.dirty.clear()
    } else {
      for (const path of Array.from(this.dirty)) {
        const data = p.files.get(path)!
        await write(p, path, data)
        if (p.files.get(path) === data) this.dirty.delete(path)
      }
    }
    if (!this.dirty.size) this.saved = p.kind === 'local' ? '브라우저에 저장됨' : '폴더에 저장됨'
    this.update()
  }
  flush() {
    clearTimeout(this.timer)
    this.writes = this.writes.catch(() => {}).then(() => this.persist())
    return this.writes
  }
  private async build() {
    const rev = this.revision
    const deck = await render(this.p)
    this.deck = deck
    this.stale = rev !== this.revision
    this.index =
      this.active === this.p.deck
        ? Math.max(
            0,
            deck.lines.findLastIndex((start) => start <= this.line),
          )
        : Math.min(this.index, deck.slides.length - 1)
    this.update()
    return deck
  }
  compile = () => this.run(() => this.build())
  save = () =>
    this.run(async () => {
      await this.flush()
      await this.build()
    })
  open(path: string) {
    if (this.active === path || (this.busy && markdown.test(path) && path !== this.p.deck)) return
    if (this.active) this.views.set(this.active, this.editor.saveViewState())
    const value = this.p.files.get(path)
    if (typeof value !== 'string') return
    this.active = path
    const model = this.models.get(path) ?? edit.model(path, value)
    this.models.set(path, model)
    this.editor.setModel(model)
    this.editor.restoreViewState(this.views.get(path) ?? null)
    this.line = this.editor.getPosition()?.lineNumber ?? 1
    if (markdown.test(path) && this.p.deck !== path) {
      this.p.deck = path
      this.deck = undefined
      this.stale = true
      this.index = 0
      void this.compile()
    }
    this.update()
  }
  switchProject = (selection?: File[] | string) =>
    this.run(async () => {
      await this.flush()
      this.editor.updateOptions({ readOnly: true })
      let project
      try {
        project =
          typeof selection === 'string' ? await restore(selection) : await openProject(selection)
      } finally {
        this.editor.updateOptions({ readOnly: false })
      }
      if (!project) return
      this.active = ''
      this.editor.setModel(null)
      this.models.forEach((m) => m.dispose())
      this.models.clear()
      this.views.clear()
      this.p = project
      this.expanded.clear()
      this.index = 0
      this.deck = undefined
      this.saved = ''
      this.panel = 'files'
      this.stale = true
      this.open(project.deck)
      await draft(project)
      await this.build()
    })
  jump = (n: number, focus = true) => {
    const deck = this.deck
    if (!deck || n < 0 || n >= deck.slides.length) return
    if (focus && !this.stale) {
      this.open(this.p.deck)
      this.editor.setPosition({ lineNumber: deck.lines[n], column: 1 })
      this.editor.revealLineInCenterIfOutsideViewport(deck.lines[n])
    }
    this.index = n
    this.update()
  }
  setTheme = (value: string) => {
    this.open(this.p.deck)
    edit.theme(this.editor, value)
    void this.compile()
  }
  newDeck = () =>
    this.run(async () => {
      const name = prompt('새 마크다운 파일 이름', unique(this.p.files, 'slides.md'))?.trim()
      if (!name) return
      if (/[\\/:*?"<>|]/.test(name) || name.startsWith('.'))
        throw Error('파일 이름을 확인해 주세요.')
      const path = unique(this.p.files, markdown.test(name) ? name : name + '.md')
      await write(
        this.p,
        path,
        '---\nmarp: true\n---\n\n# ' + path.replace(markdown, '') + '\n',
        true,
      )
      this.p.deck = path
      this.deck = undefined
      this.stale = true
      this.index = 0
      this.open(path)
      await draft(this.p)
      await this.build()
    })
  importFiles = (files: File[], dir: string, embed = false) =>
    this.run(async () => {
      if (!files.length) return
      if (embed) this.open(this.p.deck)
      const links = []
      for (const file of files) {
        if (embed && !image.test(file.name)) throw Error('이미지 파일을 선택해 주세요.')
        const path = unique(this.p.files, join(dir, file.name))
        await write(this.p, path, await readInput(file), true)
        if (dir) {
          this.p.dirs.add(dir)
          this.expanded.add(dir)
        }
        if (embed) links.push('![](' + relative(this.p.deck, path) + ')')
      }
      if (links.length) edit.insert(this.editor, links.join('\n'))
      await draft(this.p)
      this.stale = true
    })
  relocate = (from: string, dir: string) =>
    this.run(async () => {
      if (!this.p.files.has(from) || parent(from) === dir) return
      this.editor.updateOptions({ readOnly: true })
      try {
        await this.flush()
        const to = await move(this.p, from, dir)
        const model = this.models.get(from)
        if (model) {
          this.models.set(to, model)
          this.models.delete(from)
        }
        if (this.active === from) this.active = to
        if (dir) this.expanded.add(dir)
        this.stale = true
      } finally {
        this.editor.updateOptions({ readOnly: false })
      }
    })
  present = () =>
    this.run(async () => {
      if (this.stale) await this.build()
      this.presenting = true
      document.documentElement.requestFullscreen?.().catch(() => {})
    })
  export = (type: string) =>
    this.run(async () => {
      const name = nameOf(this.p.deck)
      if (type === 'zip') return zip(this.p)
      if (type === 'md')
        return download(
          nameOf(this.active),
          new Blob([this.editor.getValue()], { type: 'text/plain;charset=utf-8' }),
        )
      const d = this.stale || !this.deck ? await this.build() : this.deck
      if (type === 'html')
        return download(
          name.replace(markdown, '.html'),
          new Blob([documentFor(d)], { type: 'text/html' }),
        )
      if (desktop) return invoke('pdf', await inputs(this.p))
      printDeck(d)
    })
}
