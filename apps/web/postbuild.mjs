import { readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { createHash } from 'node:crypto'
const assets = readdirSync('dist', { recursive: true, withFileTypes: true })
  .filter((file) => file.isFile() && file.name !== 'sw.js')
  .map((file) => (file.parentPath.replaceAll('\\', '/') + '/' + file.name).replace(/^dist\//, ''))
  .sort()
const hash = createHash('sha256')
for (const path of assets) hash.update(readFileSync('dist/' + path))
const cache = 'edi-editor-' + hash.digest('hex').slice(0, 16)
writeFileSync(
  'dist/sw.js',
  `
const cache = '${cache}'
const files = ${JSON.stringify(assets)}
const scope = self.registration.scope
self.addEventListener('install', e=>e.waitUntil(caches.open(cache).then(c=>c.addAll(files))))
self.addEventListener('activate', e=>e.waitUntil((async()=>{
  for(const key of await caches.keys())
    if(key.startsWith('edi-editor-') && key!==cache)await caches.delete(key)
  await self.clients.claim()
})()))
self.addEventListener('fetch', e=>{
  const url = new URL(e.request.url)
  if(e.request.method!=='GET'||!url.href.startsWith(scope))return
  const path=url.pathname.slice(new URL(scope).pathname.length)||'index.html'
  if(files.includes(path))e.respondWith(caches.open(cache).then(async c=>(await c.match(path))||fetch(e.request)))
})`,
)
