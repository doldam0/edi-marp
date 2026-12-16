import React, { useState, useRef, useEffect, useReducer, memo } from 'react'
import { createRoot } from 'react-dom/client'
import {
  FolderOpen,
  Folder,
  FileText,
  FileImage,
  ImagePlus,
  Plus,
  MessageSquareText,
  Bold,
  Italic,
  Save,
  Play,
  Download,
  ChevronDown,
  ChevronRight,
  ChevronLeft,
  PanelLeft,
  PanelsTopLeft,
  Hammer,
  X,
  Columns2,
  Monitor,
  CodeXml,
  FilePlus2,
  LayoutGrid,
  Settings2,
  History,
  Maximize2,
} from 'lucide-react'
import { Session } from './session'
import {
  restore,
  sample,
  drafts,
  desktop,
  pickDirectory,
  nameOf,
  relative,
  image,
  markdown,
  type Project,
} from './workspace'
import { documentFor, type Deck } from './render'
import { insert, wrap, vim } from './editor'
import './style.css'

const mod = navigator.platform.includes('Mac') ? '⌘' : 'Ctrl+'
const Card = memo(function Card({ deck, i }: { deck: Deck; i: number }) {
  return (
    <div className="card" style={{ aspectRatio: deck.width + '/' + deck.height }}>
      <iframe
        title={'슬라이드 ' + (i + 1)}
        loading="lazy"
        tabIndex={-1}
        sandbox=""
        srcDoc={documentFor(deck, i)}
      />
    </div>
  )
})

function Tree({ s, dir = '' }: { s: Session; dir?: string }) {
  const children = [...s.p.dirs, ...s.p.files.keys()]
    .filter((path) => path.split('/').slice(0, -1).join('/') === dir)
    .sort((a, b) => Number(s.p.dirs.has(b)) - Number(s.p.dirs.has(a)) || a.localeCompare(b))
  return (
    <>
      {children.map((path) => {
        const folder = s.p.dirs.has(path),
          expanded = s.expanded.has(path)
        const Icon = folder ? (expanded ? FolderOpen : Folder) : image.test(path) ? FileImage : FileText
        return (
          <React.Fragment key={path}>
            <button
              className={'entry ' + (s.active === path ? 'selected' : '')}
              title={path}
              draggable={!folder}
              data-dir={folder ? path : dir}
              onDragStart={(e) => {
                e.dataTransfer.effectAllowed = 'move'
                e.dataTransfer.setData('application/x-edi-file', path)
              }}
              onClick={() => {
                if (folder) {
                  expanded ? s.expanded.delete(path) : s.expanded.add(path)
                  s.update()
                } else if (image.test(path)) {
                  s.open(s.p.deck)
                  insert(s.editor, '![](' + relative(s.p.deck, path) + ')')
                } else s.open(path)
              }}
            >
              {folder ? <ChevronRight size={12} className={expanded ? 'down' : ''} /> : <i />}
              <Icon size={15} />
              <span>{nameOf(path)}</span>
            </button>
            {folder && expanded && (
              <div className="indent">
                <Tree dir={path} s={s} />
              </div>
            )}
          </React.Fragment>
        )
      })}
    </>
  )
}

function Files({ s }: { s: Session }) {
  const dest = (e: React.DragEvent) =>
    (e.target as HTMLElement).closest<HTMLElement>('[data-dir]')?.dataset.dir ?? ''
  const [target, set] = useState<string | null>(null)
  return (
    <div
      className="files"
      onDragOver={(e) => {
        e.preventDefault()
        set(dest(e))
      }}
      onDragLeave={(e) => {
        if (!e.currentTarget.contains(e.relatedTarget as Node)) set(null)
      }}
      onDrop={(e) => {
        e.preventDefault()
        set(null)
        const dir = dest(e),
          from = e.dataTransfer.getData('application/x-edi-file')
        if (from) void s.relocate(from, dir)
        else void s.importFiles(Array.from(e.dataTransfer.files), dir)
      }}
    >
      <div className="rootFolder">
        <FolderOpen size={15} />
        {s.p.name}
      </div>
      {target !== null && <div className="dropHint">→ {target || s.p.name}</div>}
      <Tree s={s} />
    </div>
  )
}

function App({ initial }: { initial: Project }) {
  const [, redraw] = useReducer((n) => n + 1, 0)
  const [s] = useState(() => new Session(initial, redraw))
  const host = useRef<HTMLDivElement>(null),
    vimStatus = useRef<HTMLDivElement>(null)
  const folderInput = useRef<HTMLInputElement>(null),
    imageInput = useRef<HTMLInputElement>(null)
  const [layout, layoutTo] = useState<'editor' | 'split' | 'preview'>(
    innerWidth < 760 ? 'editor' : 'split',
  )
  const [recent, history] = useState<string[]>([])
  const [menu, setMenu] = useState('')
  const [grid, setGrid] = useState(false)
  const [vimEnabled, toggleVim] = useState(localStorage.getItem('edi-vim') === '1')
  const [font, setFont] = useState(Number(localStorage.getItem('edi-font')) || 15)
  const [width, resize] = useState(45)
  const [drop, setDrop] = useState(false)
  const [notes, showNotes] = useState(true)
  const current = useRef<HTMLButtonElement>(null)
  const d = s.deck
  function closePresentation() {
    s.presenting = false
    if (document.fullscreenElement) void document.exitFullscreen()
    redraw()
  }
  useEffect(() => {
    if (innerWidth <= 800) s.panel = 'none'
    s.mount(host.current!)
    if (import.meta.env.VITE_WINDOWS_SMOKE === '1') {
      void import('./desktopSmoke')
        .then(({ verifyEditor }) => verifyEditor(s))
        .then(() => 'ok', (err) => String(err))
        .then(async (report) => {
          const { invoke } = await import('@tauri-apps/api/core')
          await invoke('smoke_result', { report })
        })
    }
    const warn = (e: BeforeUnloadEvent) => {
      if (s.hasChanges) {
        e.preventDefault()
        e.returnValue = true
      }
    }
    const full = () => {
      if (!document.fullscreenElement) {
        s.presenting = false
        redraw()
      }
    }
    const keys = (e: KeyboardEvent) => {
      if (e.isComposing) return
      if (s.presenting) {
        if (e.key === 'Escape') closePresentation()
        if (['ArrowRight', 'ArrowDown', 'PageDown', ' '].includes(e.key)) s.jump(s.index + 1, false)
        if (['ArrowLeft', 'ArrowUp', 'PageUp'].includes(e.key)) s.jump(s.index - 1, false)
        e.preventDefault()
        return
      }
      if (e.key === 'Escape') setMenu('')
      if (!e.metaKey && !e.ctrlKey) return
      const actions: Record<string, () => void> = {
        s: s.save,
        r: s.compile,
        b: () => wrap(s.editor, '**'),
        i: () => wrap(s.editor, '*'),
        '/': () => wrap(s.editor, 'comment'),
        enter: () => insert(s.editor, '\n\n---\n\n# '),
        '1': () => layoutTo('editor'),
        '2': () => layoutTo('split'),
        '3': () => layoutTo('preview'),
      }
      const action =
        e.altKey && e.code === 'KeyV'
          ? () => toggleVim((v) => !v)
          : e.altKey || e.shiftKey
            ? undefined
            : actions[e.key.toLowerCase()]
      if (action) {
        e.preventDefault()
        e.stopPropagation()
        action()
      }
    }
    window.addEventListener('keydown', keys, true)
    window.addEventListener('beforeunload', warn)
    document.addEventListener('fullscreenchange', full)
    return () => {
      window.removeEventListener('keydown', keys, true)
      window.removeEventListener('beforeunload', warn)
      document.removeEventListener('fullscreenchange', full)
    }
  }, [])
  useEffect(() => {
    localStorage.setItem('edi-vim', vimEnabled ? '1' : '0')
    if (!vimEnabled) return
    const mode = vim(s.editor, vimStatus.current!)
    return () => mode.dispose()
  }, [vimEnabled])
  useEffect(() => {
    localStorage.setItem('edi-font', String(font))
    s.editor.updateOptions({ fontSize: font, lineHeight: Math.round(font * 1.65) })
  }, [font])
  useEffect(() => {
    current.current?.scrollIntoView({ block: 'nearest' })
  }, [s.index, s.panel, d])
  function openFolder() {
    if (desktop || pickDirectory) void s.switchProject()
    else folderInput.current?.click()
  }
  function compile() {
    if (layout === 'editor') layoutTo(innerWidth < 760 ? 'preview' : 'split')
    setGrid(false)
    void s.compile()
  }
  const nav = (
    <div className="nav">
      <button
        title="이전 슬라이드"
        disabled={!s.index}
        onClick={() => s.jump(s.index - 1, !s.presenting)}
      >
        <ChevronLeft />
      </button>
      <span>
        {s.index + 1} / {d?.slides.length ?? 0}
      </span>
      <button
        title="다음 슬라이드"
        disabled={!d || s.index >= d.slides.length - 1}
        onClick={() => s.jump(s.index + 1, !s.presenting)}
      >
        <ChevronRight />
      </button>
    </div>
  )
  const slideButtons = d?.slides.map((_, i) => (
    <button
      key={i}
      className={'thumb ' + (i === s.index ? 'active' : '')}
      ref={!grid && i === s.index ? current : null}
      onClick={() => {
        s.jump(i)
        setGrid(false)
      }}
      aria-label={i + 1 + '번 슬라이드'}
    >
      <span>{i + 1}</span>
      <Card deck={d} i={i} />
    </button>
  ))
  const menuButton = (id: string) => () => setMenu(menu === id ? '' : id)
  return (
    <main
      onClick={(e) => {
        if (!(e.target as HTMLElement).closest('.menu')) setMenu('')
      }}
    >
      <input
        hidden
        ref={folderInput}
        type="file"
        multiple
        {...{ webkitdirectory: '' }}
        onChange={(e) => {
          const files = Array.from(e.target.files ?? [])
          if (files.length) void s.switchProject(files)
          e.target.value = ''
        }}
      />
      <input
        hidden
        ref={imageInput}
        type="file"
        multiple
        accept="image/*"
        onChange={(e) => {
          void s.importFiles(Array.from(e.target.files ?? []), 'assets', true)
          e.target.value = ''
        }}
      />
      <header>
        <div className="brand">
          <img src="./icon.png" alt="" />
          edi <b>·</b> marp
        </div>
        <button
          title="사이드바"
          onClick={() => {
            s.panel = s.panel === 'none' ? 'slides' : 'none'
            redraw()
          }}
        >
          <PanelLeft />
        </button>
        <button title="폴더 열기" onClick={openFolder} disabled={s.busy}>
          <FolderOpen />
          <span>폴더 열기</span>
        </button>
        <button
          title="파일 가져오기"
          onClick={() => {
            const input = document.createElement('input')
            input.type = 'file'
            input.multiple = true
            input.accept = '.md,.markdown,.css,image/*'
            input.onchange = () => {
              if (input.files?.length) void s.switchProject(Array.from(input.files))
            }
            input.click()
          }}
        >
          <FileText />
        </button>
        <div className="menu history">
          <button
            title="브라우저에 저장한 문서"
            disabled={s.busy}
            onClick={async () => {
              try {
                await s.flush()
                history(await drafts())
                menuButton('history')()
              } catch (e) {
                s.report(e)
              }
            }}
          >
            <History />
          </button>
          {menu === 'history' && (
            <div className="popup">
              {!recent.length && <small>브라우저에 저장한 문서가 없습니다.</small>}
              {recent.map((key) => (
                <button
                  key={key}
                  disabled={s.busy}
                  onClick={() => {
                    setMenu('')
                    void s.switchProject(key)
                  }}
                >
                  {key.split(':').slice(3).join(':')}
                </button>
              ))}
            </div>
          )}
        </div>
        <button title={'저장 후 컴파일 ' + mod + 'S'} onClick={s.save} disabled={s.busy}>
          <Save />
          <span>저장</span>
        </button>
        <div className="spacer" />
        <div className="group layouts">
          {(
            [
              ['editor', '편집기', CodeXml],
              ['split', '분할 보기', Columns2],
              ['preview', '미리보기', Monitor],
            ] as const
          ).map(([id, title, Icon]) => (
            <button key={id} title={title} aria-pressed={layout === id} onClick={() => layoutTo(id)}>
              <Icon />
            </button>
          ))}
        </div>
        <div className="spacer" />
        <button className="primary" onClick={compile} disabled={s.busy} title={'컴파일 ' + mod + 'R'}>
          <Hammer />
          컴파일
        </button>
        <button title="발표" disabled={!d || s.busy} onClick={s.present}>
          <Play />
          <span>발표</span>
        </button>
        <div className="menu">
          <button onClick={menuButton('export')} disabled={s.busy} title="내보내기">
            <Download />
            <span>내보내기</span>
            <ChevronDown size={13} />
          </button>
          {menu === 'export' && (
            <div className="popup">
              {[
                ['md', '현재 파일 저장'],
                ['html', 'HTML 슬라이드'],
                ['pdf', desktop ? 'PDF 내보내기' : '인쇄 / PDF 저장'],
                ['zip', '워크스페이스 ZIP'],
              ].map(([id, label]) => (
                <button
                  key={id}
                  onClick={() => {
                    setMenu('')
                    void s.export(id)
                  }}
                >
                  {label}
                </button>
              ))}
            </div>
          )}
        </div>
        <div className="menu">
          <button title="설정" onClick={menuButton('settings')}>
            <Settings2 />
          </button>
          {menu === 'settings' && (
            <div className="popup settings">
              <label>
                글자 크기 {font}px
                <input
                  type="range"
                  min={11}
                  max={24}
                  value={font}
                  onChange={(e) => setFont(+e.target.value)}
                />
              </label>
              <label>
                <input type="checkbox" checked={vimEnabled} onChange={() => toggleVim(!vimEnabled)} />
                Vim 모드
              </label>
              <label>
                <input type="checkbox" checked={notes} onChange={() => showNotes(!notes)} />
                발표자 노트
              </label>
            </div>
          )}
        </div>
      </header>
      <div className="work">
        {s.panel !== 'none' && (
          <button
            className="scrim"
            aria-label="사이드바 닫기"
            onClick={() => {
              s.panel = 'none'
              redraw()
            }}
          />
        )}
        {s.panel !== 'none' && (
          <aside>
            <div className="tabs">
              <button
                aria-pressed={s.panel === 'slides'}
                onClick={() => {
                  s.panel = 'slides'
                  redraw()
                }}
              >
                <PanelsTopLeft />
                슬라이드
              </button>
              <button
                aria-pressed={s.panel === 'files'}
                onClick={() => {
                  s.panel = 'files'
                  redraw()
                }}
              >
                <Folder />
                파일
              </button>
            </div>
            {s.panel === 'slides' ? <div className="thumbs">{slideButtons}</div> : <Files s={s} />}
            {s.panel === 'slides' ? (
              <button
                className="add"
                title="새 슬라이드"
                onClick={() => {
                  s.open(s.p.deck)
                  s.editor.setPosition(s.editor.getModel()!.getFullModelRange().getEndPosition())
                  insert(s.editor, '\n\n---\n\n# ')
                  void s.compile()
                }}
              >
                <Plus />새 슬라이드
              </button>
            ) : (
              <button className="add" onClick={s.newDeck}>
                <FilePlus2 />새 문서
              </button>
            )}
          </aside>
        )}
        <div
          className={'panes ' + layout}
          style={{ '--split': width + '%' } as React.CSSProperties}
          onDragOver={(e) => {
            if (e.dataTransfer.types.includes('Files')) {
              e.preventDefault()
              setDrop(true)
            }
          }}
          onDragLeave={(e) => {
            if (!e.currentTarget.contains(e.relatedTarget as Node)) setDrop(false)
          }}
          onDrop={(e) => {
            e.preventDefault()
            setDrop(false)
            void s.importFiles(Array.from(e.dataTransfer.files), 'assets', true)
          }}
        >
          <section className="editor">
            <div className="tools">
              <button className="filename" title={s.active} onClick={() => s.open(s.p.deck)}>
                <FileText />
                <strong>{nameOf(s.active)}</strong>
                {s.hasChanges ? '•' : ''}
              </button>
              <div className="spacer" />
              <button title={'굵게 ' + mod + 'B'} onClick={() => wrap(s.editor, '**')}>
                <Bold />
              </button>
              <button title={'기울임 ' + mod + 'I'} onClick={() => wrap(s.editor, '*')}>
                <Italic />
              </button>
              <button title="이미지 추가" onClick={() => imageInput.current?.click()}>
                <ImagePlus />
              </button>
              <button title={'주석 ' + mod + '/'} onClick={() => wrap(s.editor, 'comment')}>
                <MessageSquareText />
              </button>
            </div>
            <div ref={host} className="monaco" />
            <div ref={vimStatus} className="vim" />
          </section>
          <div
            className="divider"
            onPointerDown={(e) => e.currentTarget.setPointerCapture(e.pointerId)}
            onPointerMove={(e) => {
              if (e.currentTarget.hasPointerCapture(e.pointerId)) {
                const box = e.currentTarget.parentElement!.getBoundingClientRect()
                resize(Math.max(30, Math.min(70, ((e.clientX - box.left) / box.width) * 100)))
              }
            }}
          />
          <section className="preview">
            <div className="tools">
              <strong>미리보기</strong>
              {s.stale && <em>컴파일 필요</em>}
              <div className="spacer" />
              {d && (
                <select
                  title="테마"
                  value={d.theme}
                  onChange={(e) => s.setTheme(e.target.value)}
                  disabled={s.busy}
                >
                  {d.themes.map((t) => (
                    <option key={t}>{t}</option>
                  ))}
                </select>
              )}
              <button onClick={() => setGrid(!grid)} aria-pressed={grid} title="격자 보기">
                <LayoutGrid />
              </button>
              <button title="전체 화면 발표" onClick={s.present}>
                <Maximize2 />
              </button>
            </div>
            {grid ? (
              <div className="grid">{slideButtons}</div>
            ) : (
              <>
                <div className="stage">
                  {d ? (
                    <div style={{ width: `min(100%, calc((100cqh - 48px) * ${d.width / d.height}))` }}>
                      <Card deck={d} i={s.index} />
                    </div>
                  ) : s.busy ? (
                    '컴파일 중…'
                  ) : (
                    '컴파일을 눌러 주세요.'
                  )}
                </div>
                {nav}
                {notes && (
                  <div className="notes">
                    <strong>발표자 노트</strong>
                    <p>{d?.notes[s.index]?.join('\n') || '이 슬라이드에 노트가 없습니다.'}</p>
                  </div>
                )}
              </>
            )}
          </section>
          {drop && <div className="drop">이미지를 놓아 삽입</div>}
        </div>
      </div>
      <footer>
        <span>
          {s.busy
            ? '처리 중…'
            : s.hasChanges
              ? '저장 중…'
              : s.saved || (s.p.kind === 'local' ? '브라우저 작업 공간' : s.p.name)}
        </span>
        <div className="spacer" />
        {vimEnabled && <span>VIM</span>}
        <span>줄 {s.line}</span>
        <span>{markdown.test(s.active) ? 'Markdown' : nameOf(s.active).split('.').pop()}</span>
        <span>{d?.theme}</span>
        <span>{desktop ? 'Windows' : 'Web'}</span>
      </footer>
      {s.error && (
        <div className="alert" role="alert">
          {s.error}
          <button
            onClick={() => {
              s.error = ''
              redraw()
            }}
          >
            <X />
          </button>
        </div>
      )}
      {s.presenting && d && (
        <div className="present">
          <div
            style={{ width: `min(100vw, ${(100 * d.width) / d.height}vh)` }}
            onClick={() => s.jump(s.index + 1, false)}
          >
            <Card deck={d} i={s.index} />
          </div>
          {nav}
          <button title="발표 종료" onClick={closePresentation}>
            <X />
          </button>
        </div>
      )}
    </main>
  )
}
restore()
  .catch(() => sample())
  .then((p) => createRoot(document.getElementById('root')!).render(<App initial={p} />))

if (import.meta.env.PROD && !desktop && 'serviceWorker' in navigator)
  navigator.serviceWorker.register('./sw.js').catch(console.error)
