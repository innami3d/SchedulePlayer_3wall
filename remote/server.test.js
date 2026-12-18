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
