import { randomBytes } from 'node:crypto'
import { relay } from './server.js'

const player = randomBytes(32).toString('hex')
const web = randomBytes(32).toString('hex')
const viewerKey = randomBytes(32).toString('hex')
relay(player,web,{viewerKey}).listen(8787,'127.0.0.1',()=>{
  console.log('Mac  Web操作 → 接続設定…  ws://127.0.0.1:8787')
  console.log('プレイヤー用キー',player)
  console.log('ブラウザ  http://127.0.0.1:8787')
  console.log('Web操作用キー',web)
  console.log('閲覧専用キー',viewerKey)
  console.log('Ctrl+C で終了します。キーは起動ごとに変わります。')
})
