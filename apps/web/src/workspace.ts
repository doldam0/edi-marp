import { get, setMany, keys } from 'idb-keyval'
import { invoke, isTauri } from '@tauri-apps/api/core'
import { strToU8, zipSync } from 'fflate'
import { example } from './welcome'

export const desktop = isTauri()
export const markdown = /\.(md|markdown)$/i
export const image = /\.(png|jpe?g|gif|webp|svg|avif)$/i
export const textFile = /\.(md|markdown|css|txt|json|ya?ml)$/i
const skip = /^(\.|node_modules$|target$|build$|dist$|out$|DerivedData$)/
export const nameOf = (path: string) => path.split('/').at(-1)!
export const parent = (path: string) => path.split('/').slice(0, -1).join('/')
export const join = (dir: string, file: string) => (dir ? dir + '/' + file : file)
export function relative(deck: string, file: string) {
  const a = deck.split('/').slice(0, -1),
    b = file.split('/')
  while (a.length && a[0] === b[0]) {
    a.shift()
    b.shift()
  }
  return '../'.repeat(a.length) + b.map(encodeURIComponent).join('/')
}
export function resolve(from: string, ref: string) {
  const parts = from.split('/').slice(0, -1)
  for (const bit of ref.split('/')) {
    if (bit === '..') {
      if (!parts.length) return ''
      parts.pop()
    } else if (bit && bit !== '.') parts.push(bit)
  }
  return parts.join('/')
}

export type Files = Map<string, string | Blob>
export type Project = {
  name: string
  files: Files
  dirs: Set<string>
  deck: string
  id?: string
  kind: 'local' | 'disk' | 'native'
  handle?: FileSystemDirectoryHandle
}
type FolderHandle = FileSystemDirectoryHandle & {
  values(): AsyncIterableIterator<FileSystemDirectoryHandle | FileSystemFileHandle>
}
type Picker = { showDirectoryPicker?: (opts: { mode: string }) => Promise<FolderHandle> }
export const pickDirectory = (window as Picker).showDirectoryPicker?.bind(window)
const prefix = 'edi-marp:draft:'
const current = 'edi-marp:current'
export async function restore(id?: string): Promise<Project> {
  const key = id ?? (await get<string>(current))
  return (key && (await get<Project>(key))) || sample()
}
export async function drafts() {
  const names = (await keys()).filter((k): k is string => typeof k === 'string' && k.startsWith(prefix))
  return names.reverse()
}
export const sample = (): Project => ({
  name: 'Studio',
  kind: 'local',
  dirs: new Set(['assets']),
  deck: 'Orbit.md',
  files: new Map(example),
})
export function draft(p: Project) {
  if (p.kind !== 'local') return
  p.id ??= prefix + Date.now() + ':' + p.deck
  return setMany([
    [p.id, { ...p, files: new Map(p.files) }],
    [current, p.id],
  ])
}
export function unique(files: Files, path: string) {
  const dot = path.lastIndexOf('.')
  const [base, ext] = dot > path.lastIndexOf('/') ? [path.slice(0, dot), path.slice(dot)] : [path, '']
  let n = 1,
    next = path
  while (files.has(next)) next = base + '-' + n++ + ext
  return next
}
export function dataURL(blob: Blob) {
  return new Promise<string>((ok, fail) => {
    const reader = new FileReader()
    reader.onload = () => ok(String(reader.result))
    reader.onerror = () => fail(reader.error)
    reader.readAsDataURL(blob)
  })
}
const b64 = async (file: Blob | string) => (await dataURL(new Blob([file]))).split(',')[1]
async function directory(root: FileSystemDirectoryHandle, path: string, create = false) {
  let dir = root
  for (const part of path.split('/').filter(Boolean))
    dir = await dir.getDirectoryHandle(part, { create })
  return dir
}
export async function write(p: Project, path: string, data: Blob | string, create = false) {
  if (p.kind === 'native') {
    await invoke('write_file', { path, data: await b64(data), create })
  } else if (p.handle) {
    const dir = await directory(p.handle, parent(path), true)
    if (create) {
      try {
        await dir.getFileHandle(nameOf(path))
        throw new Error('이미 같은 이름의 파일이 있어요.')
      } catch (e) {
        if (!(e instanceof DOMException && e.name === 'NotFoundError')) throw e
      }
    }
    const file = await dir.getFileHandle(nameOf(path), { create })
    const stream = await file.createWritable()
    await stream.write(data)
    await stream.close()
  }
  if (create) p.files.set(path, data)
}
export async function move(p: Project, from: string, dir: string) {
  const to = join(dir, nameOf(from))
  if (from === to) return from
  if (p.files.has(to) || p.dirs.has(to)) throw new Error('같은 이름의 파일이 있습니다.')
  const data = p.files.get(from)!
  if (p.kind === 'native') await invoke('move_file', { from, to })
  else if (p.handle) {
    const source = await directory(p.handle, parent(from))
    const file = await (await source.getFileHandle(nameOf(from))).getFile()
    await write(p, to, file, true)
    // Only remove the old file after a verified copy. Never remove a changed source.
    const saved = await (await (await directory(p.handle, dir)).getFileHandle(nameOf(to))).getFile()
    const current = await (await source.getFileHandle(nameOf(from))).getFile()
    if (
      file.size !== saved.size ||
      current.lastModified !== file.lastModified ||
      current.size !== file.size
    )
      throw new Error('파일이 변경되어 원본을 보존했습니다.')
    if (data instanceof Blob) p.files.set(to, saved)
    await source.removeEntry(nameOf(from))
  }
  p.files.delete(from)
  p.files.set(to, p.handle && data instanceof Blob ? p.files.get(to)! : data)
  if (p.deck === from) p.deck = to
  await draft(p)
  return to
}
export async function readInput(file: File) {
  return textFile.test(file.name) ? file.text() : file
}
function mime(path: string) {
  const ext = path.split('.').pop()!.toLowerCase()
  return 'image/' + (ext === 'svg' ? 'svg+xml' : ext === 'jpg' ? 'jpeg' : ext)
}
export async function openProject(selection?: File[]): Promise<Project | undefined> {
  const files: Files = new Map(),
    dirs = new Set<string>()
  let name = 'Workspace',
    handle: FolderHandle | undefined
  const supported = (path: string) => textFile.test(path) || image.test(path)
  if (selection) {
    for (const file of selection) {
      const [root, ...rest] = file.webkitRelativePath.split('/')
      const path = rest.join('/') || file.name
      if (!supported(path) || path.split('/').some((x) => skip.test(x))) continue
      if (rest.length) name = root
      for (let dir = parent(path); dir; dir = parent(dir)) dirs.add(dir)
      files.set(path, await readInput(file))
    }
  } else if (desktop) {
    const result = await invoke<{ name: string; files: string[]; dirs: string[] } | null>(
      'choose_folder',
    )
    if (!result) return
    name = result.name
    result.dirs.forEach((dir) => dirs.add(dir))
    for (const path of result.files.filter(supported)) {
      const raw = await invoke<string>('read_file', { path })
      const bytes = Uint8Array.from(atob(raw), (c) => c.charCodeAt(0))
      files.set(
        path,
        image.test(path) ? new Blob([bytes], { type: mime(path) }) : new TextDecoder().decode(bytes),
      )
    }
  } else {
    handle = await pickDirectory!({ mode: 'readwrite' })
    name = handle.name
    async function visit(dir: FolderHandle, base: string) {
      for await (const item of dir.values()) {
        if (skip.test(item.name)) continue
        const path = join(base, item.name)
        if (item.kind === 'directory') {
          dirs.add(path)
          await visit(item as FolderHandle, path)
        } else if (supported(path)) files.set(path, await readInput(await item.getFile()))
      }
    }
    await visit(handle, '')
  }
  if (selection && !files.size) throw new Error('열 수 있는 마크다운, CSS 또는 이미지가 없습니다.')
  const decks = [...files.keys()]
    .filter((path) => markdown.test(path))
    .sort((a, b) => a.split('/').length - b.split('/').length || a.localeCompare(b))
  const deck = decks[0] ?? 'deck.md'
  if (!decks.length) files.set(deck, '---\nmarp: true\n---\n\n# 새 프레젠테이션\n')
  const kind = handle ? 'disk' : desktop && !selection ? 'native' : 'local'
  const project: Project = { files, dirs, name, handle, deck, kind }
  if (!decks.length && kind !== 'local') await write(project, deck, files.get(deck)!, true)
  return project
}
export async function download(name: string, blob: Blob) {
  if (desktop) return invoke('download', { name, data: await b64(blob) })
  const a = document.createElement('a')
  a.download = name
  a.href = URL.createObjectURL(blob)
  a.click()
  setTimeout(() => URL.revokeObjectURL(a.href), 30000)
}
export async function zip(p: Project) {
  const entries: Record<string, Uint8Array> = Object.create(null)
  for (const [name, data] of p.files)
    entries[name] = typeof data === 'string' ? strToU8(data) : new Uint8Array(await data.arrayBuffer())
  await download(p.name + '.zip', new Blob([zipSync(entries, { level: 0 }) as BlobPart]))
}
