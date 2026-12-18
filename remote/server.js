import { createServer } from 'node:http'
import { readFileSync } from 'node:fs'
import { timingSafeEqual } from 'node:crypto'
import { WebSocketServer, WebSocket } from 'ws'

export function relay(playerKey, webKey, { staticFiles = true } = {}) {
  if (![playerKey, webKey].every(k => typeof k === 'string' && k.length >= 32) || playerKey === webKey)
    throw Error('Set distinct PLAYER_KEY and WEB_KEY (32+ characters)')
  const files = new Map()
  if (staticFiles) for (const [path, mime] of [['index.html','text/html'],['app.js','text/javascript'],['style.css','text/css']]) {
    files.set('/'+path, [mime, readFileSync(new URL('./public/'+path, import.meta.url))])
  }
  const http = createServer((req,res) => {
    if (req.url === '/favicon.ico') return res.writeHead(204).end()
    const file = files.get(req.url === '/' ? '/index.html' : req.url)
    if (!file) return res.writeHead(404).end()
    res.writeHead(200, {
      'Content-Type': file[0]+'; charset=utf-8', 'Cache-Control':'no-store',
      'Content-Security-Policy': "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; object-src 'none'; form-action 'none'",
      'X-Content-Type-Options':'nosniff'
    }).end(file[1])
  })
  const server = new WebSocketServer({ server:http, maxPayload:4*1024*1024 })
  const peers = new Map()
  function send(role, data) {
    const ws = peers.get(role)
    if (ws?.readyState !== WebSocket.OPEN) return
    if (ws.bufferedAmount > 4*1024*1024) return ws.terminate()
    ws.send(data)
  }
  function sync() {
    if (!peers.has('player')) send('web', '{"offline":true}')
    else send('player', peers.has('web') ? '{"action":"sync"}' : 'idle')
  }
  server.on('connection', (ws,req) => {
    if (!['/','/api/relay'].includes(req.url)) return ws.close(1008)
    let role
    let count = 0
    let last = Date.now()
    const authTimeout = setTimeout(() => ws.terminate(), 5000)
    ws.on('error', () => ws.terminate())
    ws.on('pong', () => { last = Date.now() })
    ws.on('close', () => {
      clearTimeout(authTimeout)
      if (peers.get(role) === ws) {
        peers.delete(role)
        sync()
      }
    })
    ws.on('message', (bytes,binary) => {
      if (binary || (role !== 'player' && bytes.length > 16384)) return ws.close(1008)
      if (!role) {
        const player = bytes.toString().startsWith('player ')
        const origin = req.headers.origin
        const expected = Buffer.from(player ? 'player '+playerKey : 'web '+webKey)
        if (bytes.length !== expected.length || !timingSafeEqual(bytes, expected) ||
            (!player && !['http://'+req.headers.host,'https://'+req.headers.host].includes(origin))) return ws.close(1008)
        const name = player ? 'player' : 'web'
        if (peers.has(name)) return ws.close(4009)
        clearTimeout(authTimeout)
        role = name
        peers.set(role, ws)
        sync()
        return
      }
      if (role === 'player') return send('web',bytes.toString())
      if (++count > 12) return ws.close(1008)
      if (!peers.has('player')) return sync()
      try {
        const data = JSON.parse(bytes)
        if (typeof data.action === 'string') send('player',JSON.stringify(data))
      } catch { ws.close(1008) }
    })
    ws.check = () => {
      count = 0
      if (Date.now()-last > 12000) ws.terminate()
      else ws.ping()
    }
  })
  const timer = setInterval(() => {
    for (const ws of peers.values()) ws.check()
    send('player', peers.has('web') ? '{"action":"tick"}' : 'idle')
  },1000)
  timer.unref()
  http.on('close', () => clearInterval(timer))
  return http
}

if (import.meta.main) {
  const { PLAYER_KEY, WEB_KEY, PORT = 8787, HOST = '127.0.0.1' } = process.env
  relay(PLAYER_KEY, WEB_KEY).listen(Number(PORT),HOST, () => console.log('GeoBox remote listening on',HOST,PORT))
}
