import DOMPurify from 'dompurify'
import { dataURL, resolve, image, type Project } from './workspace'
import paper from '../../../engine/src/themes/paper.css?raw'
import noir from '../../../engine/src/themes/noir.css?raw'

export type Deck = {
  slides: string[]
  width: number
  height: number
  css: string
  notes: string[][]
  themes: string[]
  theme: string
  lines: number[]
}
const worker = new Worker(new URL('render.js', document.baseURI))
let nextId = 0
const pending = new Map<number, { resolve: (d: Deck) => void; reject: (e: Error) => void }>()
worker.onmessage = ({ data }) => {
  const job = pending.get(data.id)
  pending.delete(data.id)
  if (data.error) job?.reject(new Error(data.error))
  else job?.resolve(data)
}
worker.onerror = (e) => {
  pending.forEach((job) => job.reject(new Error(e.message || 'Marp 엔진을 불러오지 못했습니다.')))
  pending.clear()
}

// Markdown-it rejects SVG data URLs. Preserve source paths until after Marp
// has parsed the document. CLI input gets a PNG for SVG images instead.
async function toPNG(url: string) {
  const img = new Image()
  img.src = url
  await img.decode()
  const canvas = document.createElement('canvas')
  canvas.width = 1600
  canvas.height = Math.min(4096, Math.round((1600 * img.naturalHeight) / img.naturalWidth))
  canvas.getContext('2d')!.drawImage(img, 0, 0, canvas.width, canvas.height)
  return canvas.toDataURL()
}

async function assetsFor(p: Project, cli = false) {
  const assets = new Map<string, string>()
  const source = String(p.files.get(p.deck))
  const themes = [paper, noir]
  const cssFiles = [...p.files].filter(
    ([path, css]) => /\.css$/i.test(path) && typeof css === 'string' && /@theme\s+/.test(css),
  )
  const refs = source + '\n' + cssFiles.map(([, css]) => css).join('\n')
  for (const [path, file] of p.files) {
    if (!(file instanceof Blob) || !image.test(path)) continue
    const name = path.split('/').pop()!
    if (!refs.includes(name) && !refs.includes(encodeURIComponent(name))) continue
    const url = await dataURL(file)
    assets.set(path, cli && /\.svg$/i.test(path) ? await toPNG(url) : url)
  }
  function embed(base: string, ref: string) {
    if (/^(?:[a-z]+:|\/|#)/i.test(ref)) return ref
    try {
      return assets.get(resolve(base, decodeURIComponent(ref))) ?? ref
    } catch {
      return ref
    }
  }
  for (const [path, css] of cssFiles)
    themes.push(
      String(css).replace(
        /url\(\s*(['"]?)([^'")]+)\1\s*\)/g,
        (_, q, url) => 'url("' + embed(path, url) + '")',
      ),
    )
  return { embed, source, themes }
}
export async function inputs(p: Project) {
  const { embed, source, themes } = await assetsFor(p, true)
  const markdown = source
    .replace(/(!\[[^\]\n]*\]\(\s*<?)([^)\s>]+)/g, (_, start, url) => start + embed(p.deck, url))
    .replace(/(<img\b[^>]*?\bsrc=["'])([^"']+)/gi, (_, start, url) => start + embed(p.deck, url))
  return { source: markdown, themes }
}

export async function render(p: Project) {
  const { source, themes, embed } = await assetsFor(p)
  const deck = await new Promise<Deck>((resolve, reject) => {
    const id = ++nextId
    pending.set(id, { resolve, reject })
    worker.postMessage({ id, source, themes })
  })
  if (!deck.slides.length) throw new Error('슬라이드를 찾을 수 없습니다.')
  deck.lines = deck.slides.map((s) => Number(s.match(/data-line="(\d+)"/)?.[1] ?? 0) + 1)
  deck.slides = deck.slides.map((s) =>
    DOMPurify.sanitize(
      s.replace(
        /(\bsrc=["']|url\((?:&quot;|["'])?)([^"')&]+)/gi,
        (_, start, path) => start + embed(p.deck, path),
      ),
      {
        FORBID_TAGS: [
          'style',
          'form',
          'input',
          'button',
          'meta',
          'link',
          'base',
          'iframe',
          'object',
          'embed',
          'script',
        ],
        FORBID_ATTR: ['autofocus', 'target', 'srcset', 'action'],
      },
    ),
  )
  return deck
}

// Keep custom CSS and raw Marp HTML outside the editor's DOM and Tauri context.
export function documentFor(d: Deck, index?: number) {
  const standalone = index === undefined
  const slides = standalone ? d.slides : [d.slides[index]]
  const css = d.css.replace(/<\/style/gi, '<\\/style')
  const scale = Math.round((100000 * d.height) / d.width) / 1000
  return `<!doctype html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline' https:; img-src data: https:; font-src data: https:; base-uri 'none'; form-action 'none'">
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>${css}</style>
<style>
html,body{margin:0;padding:0;background:#e5e8ef}
article{margin:0 auto;position:relative;width:100vw;height:${scale}vw;overflow:hidden;background:white}
.marpit{position:absolute;inset:0;transform-origin:top left;transform:scale(calc(100vw / ${d.width}px));width:${d.width}px;height:${d.height}px}
${standalone ? 'html{scroll-snap-type:y proximity}article{scroll-snap-align:start;margin-bottom:14px}' : 'html,body{overflow:hidden}'}
@media print{@page{size:${d.width}px ${d.height}px;margin:0}article{width:${d.width}px;height:${d.height}px;margin:0;break-after:page}article:last-child{break-after:auto}.marpit{transform:none}*{print-color-adjust:exact;-webkit-print-color-adjust:exact}}
</style></head><body>${slides.map((s) => '<article><div class="marpit">' + s + '</div></article>').join('')}</body></html>`
}

export function printDeck(deck: Deck) {
  const frame = document.createElement('iframe')
  frame.setAttribute('sandbox', 'allow-same-origin allow-modals')
  frame.style.cssText = 'position:fixed;top:0;left:-10000px;width:1280px;height:720px;border:0'
  frame.onload = async () => {
    await frame.contentDocument?.fonts.ready
    frame.contentWindow?.addEventListener('afterprint', () => frame.remove(), { once: true })
    frame.contentWindow?.print()
  }
  frame.srcdoc = documentFor(deck)
  document.body.append(frame)
}
