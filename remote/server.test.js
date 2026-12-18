import test from 'node:test'
import assert from 'node:assert/strict'
import { once } from 'node:events'
import { WebSocket } from 'ws'
import { relay } from './server.js'

test('authentication, no offline queue, forwarding, disconnect',async t => {
  const player = 'P'.repeat(32), web = 'W'.repeat(32)
  assert.throws(() => relay(player,player))
  const http = relay(player,web).listen(0,'127.0.0.1')
  const clients = []
  t.after(() => {
    for (const ws of clients) ws.terminate()
    http.close()
  })
  await once(http,'listening')
  const host = '127.0.0.1:'+http.address().port
  function connect(auth, origin='http://'+host) {
    const ws = new WebSocket('ws://'+host,{origin})
    clients.push(ws)
    ws.on('open',()=>ws.send(auth))
    return ws
  }
  const receive = async ws => (await once(ws,'message'))[0].toString()
  assert.equal((await once(connect('web '+player),'close'))[0],1008)
  assert.equal((await once(connect('web '+web,'https://wrong.example'),'close'))[0],1008)
  const browser = connect('web '+web)
  assert.equal(await receive(browser),'{"offline":true}')
  browser.send('{"action":"start"}')
  assert.equal(await receive(browser),'{"offline":true}')
  const mac = connect('player '+player)
  assert.equal(await receive(mac),'{"action":"sync"}')
  browser.send('{"action":"stop"}')
  assert.equal(await receive(mac),'{"action":"stop"}')
  mac.send('{"status":"ready"}')
  assert.equal(await receive(browser),'{"status":"ready"}')
  mac.close()
  assert.equal(await receive(browser),'{"offline":true}')
})

test('production entry point links Mac and browser on /api/relay',async t => {
  process.env.PLAYER_KEY = 'M'.repeat(40)
  process.env.WEB_KEY = 'B'.repeat(40)
  const {default:http} = await import('./api/relay.js')
  delete process.env.PLAYER_KEY
  delete process.env.WEB_KEY
  http.listen(0,'127.0.0.1')
  t.after(()=>http.close())
  await once(http,'listening')
  const host = '127.0.0.1:'+http.address().port
  const url = 'ws://'+host+'/api/relay'
  const mac = new WebSocket(url)
  t.after(()=>mac.terminate())
  await once(mac,'open')
  mac.send('player '+'M'.repeat(40))
  assert.equal((await once(mac,'message'))[0].toString(),'idle')
  const web = new WebSocket(url,{origin:'https://'+host})
  t.after(()=>web.terminate())
  await once(web,'open')
  web.send('web '+'B'.repeat(40))
  assert.equal((await once(mac,'message'))[0].toString(),'{"action":"sync"}')
  mac.send('{"status":"ready"}')
  assert.equal((await once(web,'message'))[0].toString(),'{"status":"ready"}')
})
