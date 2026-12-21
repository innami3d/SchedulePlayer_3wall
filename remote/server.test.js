import test from 'node:test'
import assert from 'node:assert/strict'
import { once } from 'node:events'
import { WebSocket } from 'ws'
import { relay } from './server.js'

const player='P'.repeat(40), web='W'.repeat(40), viewerKey='V'.repeat(40)
async function fixture(t,http=relay(player,web,{viewerKey})) {
  http.listen(0,'127.0.0.1')
  const clients=[]
  t.after(()=>{
    for (const ws of clients) ws.terminate()
    http.close()
  })
  await once(http,'listening')
  const host='127.0.0.1:'+http.address().port
  const url='ws://'+host+'/api/relay'
  function connect(auth,origin='https://'+host) {
    const ws=new WebSocket(url,{origin})
    clients.push(ws)
    const messages=[]
    ws.on('message',bytes=>messages.push(bytes.toString()==='idle'?'idle':JSON.parse(bytes)))
    ws.on('open',()=>ws.send(auth))
    ws.read=async()=>{
      if (!messages.length) await once(ws,'message')
      return messages.shift()
    }
    ws.write=data=>ws.send(JSON.stringify(data))
    return ws
  }
  return {connect,url}
}

test('auth, offline discard, multiple operators, stale edit, viewer enforcement and presence',{timeout:5000},async t=>{
  assert.throws(()=>relay(player,web,{viewerKey:web}))
  const {connect}=await fixture(t)
  assert.equal((await once(connect('web '+player),'close'))[0],1008)
  assert.equal((await once(connect('web '+web,'https://wrong.example'),'close'))[0],1008)
  const a=connect('web '+web)
  assert.ok((await a.read()).offline)
  a.write({action:'start'})
  assert.ok((await a.read()).offline)
  const mac=connect('player '+player)
  assert.equal((await mac.read()).action,'sync')
  assert.equal((await a.read()).connections,1)
  mac.write({nonce:'one',snapshot:{revision:'r1',week:1},status:'playing'})
  const first=await a.read()
  const b=connect('web '+web)
  assert.equal((await b.read()).connections,2)
  const second=await b.read()
  assert.equal((await a.read()).connections,2)
  const v=connect('web '+viewerKey)
  assert.deepEqual(await v.read(),{connections:3,role:'viewer'})
  assert.equal((await a.read()).connections,3)
  assert.equal((await b.read()).connections,3)
  const view=await v.read()
  assert.equal(view.status,'playing')
  a.write({action:'playlist',revision:'r1',nonce:first.nonce})
  assert.equal((await mac.read()).nonce,'one')
  b.write({action:'playlist',revision:'r1',nonce:second.nonce})
  mac.write({nonce:'two',snapshot:{revision:'r2',week:1},result:'ok',status:'ready'})
  assert.equal((await a.read()).result,'ok')
  assert.equal((await v.read()).snapshot.revision,'r2')
  assert.equal((await b.read()).result,undefined)
  assert.equal((await b.read()).rejected,true)
  v.write({action:'stop',revision:'r2',nonce:view.nonce})
  assert.equal((await once(v,'close'))[0],1008)
  assert.equal((await a.read()).connections,2)
  mac.close()
  assert.ok((await a.read()).offline)
})

test('only operators can unlock and the updated state reaches other clients',{timeout:5000},async t=>{
  const {connect}=await fixture(t)
  const operator=connect('web '+web)
  assert.ok((await operator.read()).offline)
  const mac=connect('player '+player)
  assert.equal((await mac.read()).action,'sync')
  assert.equal((await operator.read()).role,'operator')
  mac.write({nonce:'one',snapshot:{revision:'r1',week:1,locked:true,supportsUnlock:true}})
  const locked=await operator.read()
  const viewer=connect('web '+viewerKey)
  assert.equal((await viewer.read()).role,'viewer')
  assert.equal((await operator.read()).connections,2)
  const state=await viewer.read()
  assert.equal(state.snapshot.locked,true)
  operator.write({action:'unlock',revision:'r1',nonce:locked.nonce})
  assert.equal((await mac.read()).action,'unlock')
  mac.write({nonce:'two',snapshot:{revision:'r2',week:1,locked:false,supportsUnlock:true}})
  assert.equal((await operator.read()).snapshot.locked,false)
  const updated=await viewer.read()
  assert.equal(updated.snapshot.locked,false)
  viewer.write({action:'unlock',revision:'r2',nonce:updated.nonce})
  assert.equal((await once(viewer,'close'))[0],1008)
})

test('production handler and remote worker share a single Mac',{timeout:5000},async t=>{
  process.env.PLAYER_KEY=player
  process.env.WEB_KEY=web
  process.env.VIEW_KEY=viewerKey
  const {default:http}=await import('./api/relay.js')
  const {connect,url}=await fixture(t,http)
  const other=await fixture(t,relay(player,web,{viewerKey,upstream:url}))
  const mac=connect('player '+player)
  assert.equal(await mac.read(),'idle')
  const a=other.connect('web '+web)
  assert.equal((await a.read()).offline,true)
  assert.equal((await mac.read()).action,'sync')
  mac.write({nonce:'1',snapshot:{revision:'r1',week:1},status:'ready'})
  assert.equal((await a.read()).role,'operator')
  const initial=await a.read()
  a.write({action:'start',revision:'r1',nonce:initial.nonce})
  assert.equal((await mac.read()).action,'start')
  mac.write({nonce:'2',snapshot:{revision:'r1',week:1},status:'playing',result:'ok'})
  assert.equal((await a.read()).done,true)
  const v=connect('web '+viewerKey)
  assert.equal((await v.read()).connections,2)
  const view=await v.read(); assert.equal(view.status,'playing')
  assert.equal((await a.read()).connections,2)
  v.write({action:'week',day:1234,nonce:view.nonce})
  assert.equal((await mac.read()).day,1234)
  mac.write({nonce:'3',snapshot:{revision:'r1',week:1234},status:'paused'})
  assert.equal((await v.read()).snapshot.week,1234)
  const packet=await a.read()
  assert.equal(packet.status,'paused')
  assert.equal(packet.snapshot,undefined)
})

test('remembered browser can resume without retaining an operator or viewer key', {timeout:5000}, async t=>{
  const {url}=await fixture(t)
  const endpoint=url.replace('ws:','http:')
  const origin=new URL(endpoint).origin
  const auth=(headers={})=>fetch(endpoint,{method:'POST',headers:{origin,'x-geobox-session':'1',...headers}})
  assert.equal((await auth()).status,200)
  assert.equal((await auth({authorization:'Bearer bad'})).status,401)
  assert.equal((await auth({origin:'https://wrong.example'})).status,403)
  for (const [key,role] of [[web,'operator'],[viewerKey,'viewer']]) {
    const response=await auth({authorization:'Bearer '+key})
    assert.equal(response.status,204)
    const set=response.headers.get('set-cookie')
    assert.match(set,/HttpOnly; SameSite=Strict; Max-Age=15552000/)
    assert.equal(set.includes(key),false)
    const cookie=set.split(';')[0]
    assert.equal((await auth({cookie})).status,204)
    const ws=new WebSocket(url,{origin,headers:{cookie}})
    await once(ws,'open')
    ws.send('session')
    assert.equal(JSON.parse((await once(ws,'message'))[0]).offline,true)
    ws.terminate()
    const altered=cookie.replace(role,role==='operator'?'viewer':'operator')
    assert.equal((await auth({cookie:altered})).status,200)
    const logout=await auth({cookie,'x-geobox-logout':'1'})
    assert.match(logout.headers.get('set-cookie'),/Max-Age=0/)
  }
})
