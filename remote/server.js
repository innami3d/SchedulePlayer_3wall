import { createServer } from 'node:http'
import { readFileSync } from 'node:fs'
import { randomUUID, createHmac, timingSafeEqual } from 'node:crypto'
import { WebSocketServer, WebSocket } from 'ws'

export function relay(playerKey, webKey, { staticFiles = true, viewerKey, upstream } = {}) {
  if (![playerKey, webKey].every(k => typeof k === 'string' && k.length >= 32) || playerKey === webKey)
    throw Error('Set distinct PLAYER_KEY and WEB_KEY (32+ characters)')
  if (viewerKey && (viewerKey.length<32 || [playerKey,webKey].includes(viewerKey)))
    throw Error('VIEW_KEY must be independent and at least 32 characters')
  const files = new Map()
  if (staticFiles) for (const [path, mime] of [['index.html','text/html'],['app.js','text/javascript'],['style.css','text/css'],['icon.png','image/png']]) {
    files.set('/'+path, [mime, readFileSync(new URL('./public/'+path, import.meta.url))])
  }
  // Signed, role-specific cookies work across workers without storing the shared key in JS.
  const lifetime = 180 * 86400
  const roles = [['operator',webKey],['viewer',viewerKey]]
  function local(req) {
    return /^(localhost|127\.0\.0\.1)(:\d+)?$/.test(req.headers.host || '')
  }
  function sameOrigin(req) {
    return req.headers.origin === 'https://'+req.headers.host ||
      (local(req) && req.headers.origin === 'http://'+req.headers.host)
  }
  function cookieName(req) {
    return local(req) ? 'geobox_local' : '__Host-geobox'
  }
  function sign(role,key,payload) {
    return createHmac('sha256',key).update('geobox-session-v1:'+role+':'+payload).digest('hex')
  }
  function session(req) {
    const prefix = cookieName(req)+'='
    const value = (req.headers.cookie || '').split(/;\s*/).find(s=>s.startsWith(prefix))?.slice(prefix.length)
    if (!value) return
    const [role,expiry,id,mac,...extra] = value.split('.')
    const key = roles.find(([name])=>role===name)?.[1]
    if (!key || !mac || extra.length || !(Number(expiry)>Date.now())) return
    if (matches(Buffer.from(mac),sign(role,key,expiry+'.'+id))) return role
  }
  function handleSession(req,res) {
    res.setHeader('Cache-Control','private, no-store')
    if (!sameOrigin(req) || req.method!=='POST' || req.headers['x-geobox-session']!=='1')
      return res.writeHead(403).end()
    const auth = req.headers.authorization
    const role = auth ? roles.find(([,key])=>key && matches(Buffer.from(auth),'Bearer '+key))?.[0] : session(req)
    const logout = req.headers['x-geobox-logout']==='1'
    let value = ''
    if (!logout && role) {
      const payload = (Date.now()+lifetime*1000)+'.'+randomUUID()
      value = role+'.'+payload+'.'+sign(role,roles.find(([name])=>name===role)[1],payload)
    }
    if (logout || value || req.headers.cookie?.includes(cookieName(req)+'=')) {
      res.setHeader('Set-Cookie',cookieName(req)+'='+value+'; Path=/; HttpOnly; SameSite=Strict; Max-Age='+
        (value?lifetime:0)+(local(req)?'':'; Secure'))
    }
    res.writeHead(logout || role ? 204 : auth ? 401 : 200).end()
  }
  const http = createServer((req,res) => {
    if (req.url?.split('?')[0]==='/api/relay' && req.method==='POST') return handleSession(req,res)
    if (req.url === '/favicon.ico') return res.writeHead(204).end()
    const file = files.get(req.url === '/' ? '/index.html' : req.url)
    if (!file) return res.writeHead(404).end()
    res.writeHead(200, {
      'Content-Type': file[0].startsWith('text/') ? file[0]+'; charset=utf-8' : file[0], 'Cache-Control':'no-store',
      'Content-Security-Policy': "default-src 'self'; frame-ancestors 'none'; base-uri 'none'; object-src 'none'; form-action 'none'",
      'X-Content-Type-Options':'nosniff'
    }).end(file[1])
  })
  const server = new WebSocketServer({ server:http, maxPayload:4*1024*1024 })
  const clients = new Set()
  let mac, current, latest, snapshot
  const jobs = []
  function send(ws, data) {
    if (ws?.readyState !== WebSocket.OPEN) return
    if (ws.bufferedAmount > 4*1024*1024) return ws.terminate()
    ws.send(typeof data === 'string' ? data : JSON.stringify(data))
  }
  function presence(ws) {
    send(ws,{connections:clients.size,role:ws.role})
  }
  function attach(ws) {
    ws.bridge?.terminate()
    ws.bridge = null
    clients.add(ws)
    for (const client of clients) presence(client)
    if (snapshot) {
      ws.day = snapshot.week
      publish(ws,{...latest,snapshot})
    } else if (!current) request({action:'sync'})
  }
  // When the browser lands on another worker, connect it to a worker with
  // the Mac. Bridged connections cannot create additional bridges.
  function waitForMac(ws) {
    ws.tokens.clear()
    send(ws,{offline:true})
    if (!upstream || ws.forwarded || ws.bridge || ws.readyState !== WebSocket.OPEN) return
    const bridge = ws.bridge = new WebSocket(upstream,{handshakeTimeout:4000})
    bridge.on('error',()=>bridge.terminate())
    bridge.on('open',()=>send(bridge,'bridge '+signature(ws.role)))
    bridge.on('message',data=>{
      if (bridge === ws.bridge) send(ws,data.toString())
    })
    bridge.on('close',()=>{
      if (ws.bridge !== bridge) return
      ws.bridge = null
      if (!mac && ws.readyState === WebSocket.OPEN) ws.close(1012)
    })
  }
  function publish(ws,update) {
    const now = Date.now()
    for (const [token,time] of ws.tokens) if (now-time>5000) ws.tokens.delete(token)
    const nonce = randomUUID()
    ws.tokens.set(nonce,now)
    send(ws,{...update,nonce})
  }
  // Keep only one Mac request in flight. Each Mac nonce is single-use.
  function request(data,owner) {
    current = {owner,action:data.action,time:Date.now()}
    send(mac,data)
  }
  function reject(ws,message) {
    send(ws,{result:message,done:true,rejected:true})
  }
  function pump() {
    while (mac && !current && jobs.length) {
      const {ws,data,time,refresh} = jobs.shift()
      if (!clients.has(ws)) continue
      if (refresh) {
        request({action:'week',day:ws.day})
      } else if (Date.now()-time>3500) {
        reject(ws,'通信が遅れたため操作を破棄しました。')
      } else if (data.action==='week') {
        request({action:'week',day:data.day},ws)
      } else if (data.revision !== snapshot?.revision) {
        reject(ws,'別の操作で更新済みです。最新の内容を確認してください。')
      } else {
        request({...data,nonce:latest.nonce},ws)
      }
    }
  }
  function receive(update) {
    if (!current) return
    const {owner,action} = current
    current = null
    const {snapshot:next,result,...status} = update
    latest = status
    const changed = next && (snapshot?.revision !== next.revision || snapshot?.dirty !== next.dirty || action==='refresh')
    if (next) snapshot = next
    if (owner && action==='week' && next) owner.day = next.week
    const missing = new Set()
    for (const ws of clients) {
      const packet = {...status}
      if (next) {
        ws.day ??= next.week
        if (ws.day===next.week) packet.snapshot = next
        else if (changed) {
          packet.snapshot = {...next,week:ws.day,events:[],loadingWeek:true}
          if (!missing.has(ws.day)) {
            jobs.push({ws,refresh:true})
            missing.add(ws.day)
          }
        }
      }
      if (ws===owner) Object.assign(packet,{done:true,result})
      publish(ws,packet)
    }
    pump()
  }
  const signature = role => createHmac('sha256',role==='viewer'?viewerKey:webKey)
    .update('geobox-bridge:'+role).digest('hex')
  function matches(bytes,value) {
    const expected = Buffer.from(value)
    return bytes.length===expected.length && timingSafeEqual(bytes,expected)
  }
  server.on('connection',(ws,req)=>{
    if (!['/','/api/relay'].includes(req.url)) return ws.close(1008)
    let count = 0, last = Date.now()
    ws.tokens = new Map()
    const authTimeout = setTimeout(()=>ws.terminate(),5000)
    ws.on('error',()=>ws.terminate())
    ws.on('pong',()=>{last=Date.now()})
    ws.on('close',()=>{
      clearTimeout(authTimeout)
      ws.bridge?.terminate()
      if (ws===mac) {
        mac=current=latest=snapshot=null
        jobs.length=0
        for (const client of clients) waitForMac(client)
        clients.clear()
      } else if (clients.delete(ws)) {
        for (const client of clients) presence(client)
      }
    })
    ws.on('message',(bytes,binary)=>{
      if (binary || (ws!==mac && bytes.length>16384)) return ws.close(1008)
      if (!ws.role) {
        clearTimeout(authTimeout)
        if (matches(bytes,'player '+playerKey)) {
          if (mac) return ws.close(4009)
          mac=ws
          ws.role='player'
          for (const client of server.clients) {
            if (client.role && client!==mac && client.readyState===WebSocket.OPEN) attach(client)
          }
          if (!clients.size) send(mac,'idle')
          return
        }
        ws.forwarded = bytes.toString().startsWith('bridge ')
        if (!ws.forwarded && !sameOrigin(req)) return ws.close(1008)
        if (matches(bytes,'session')) ws.role = session(req)
        for (const [role,key] of roles) {
          if (key && matches(bytes,ws.forwarded?'bridge '+signature(role):'web '+key)) ws.role=role
        }
        if (!ws.role) return ws.close(1008)
        if (mac) attach(ws)
        else waitForMac(ws)
        return
      }
      try {
        const data=JSON.parse(bytes)
        if (ws===mac) return receive(data)
        if (++count>12 || typeof data?.action!=='string') return ws.close(1008)
        if (data.action==='week') {
          if (!Number.isFinite(data.day) || data.day<0 || data.day>7258118400000) return ws.close(1008)
        } else if (ws.role!=='operator' || ['sync','tick','idle'].includes(data.action)) return ws.close(1008)
        if (!mac) {
          if (ws.bridge?.readyState===WebSocket.OPEN) return send(ws.bridge,data)
          return send(ws,{offline:true})
        }
        const time=ws.tokens.get(data.nonce)
        ws.tokens.delete(data.nonce)
        if (!time || Date.now()-time>4500 || current?.owner===ws || jobs.some(j=>j.ws===ws && !j.refresh))
          return reject(ws,'操作の有効期限が切れました。もう一度お試しください。')
        jobs.push({ws,data,time})
        pump()
      } catch { ws.close(1008) }
    })
    ws.check=()=>{
      count=0
      if (Date.now()-last>12000) ws.terminate()
      else ws.ping()
    }
  })
  const timer=setInterval(()=>{
    for (const ws of server.clients) if (ws.readyState===WebSocket.OPEN) ws.check?.()
    if (!mac) return
    if (current) {
      if (Date.now()-current.time>10000) mac.terminate()
    } else if (clients.size) request({action:'tick'})
    else {
      snapshot=latest=null
      send(mac,'idle')
    }
  },1000)
  timer.unref()
  http.on('close',()=>clearInterval(timer))
  return http
}

if (import.meta.main) {
  const { PLAYER_KEY, WEB_KEY, PORT = 8787, HOST = '127.0.0.1' } = process.env
  relay(PLAYER_KEY, WEB_KEY, {viewerKey:process.env.VIEW_KEY}).listen(Number(PORT),HOST, () => console.log('GeoBox remote listening on',HOST,PORT))
}
