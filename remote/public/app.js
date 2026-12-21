const $ = id => document.getElementById(id)
let viewer = false, editing = false, conflict = false
let socket, state, nonce, received, page = 'devices', pending = false
const node = (tag, text, className) => {
  const el = document.createElement(tag)
  if (text != null) el.textContent = text
  if (className) el.className = className
  return el
}
function group(cls,...items) {
  const el = node('div',null,cls)
  el.append(...items.filter(Boolean))
  return el
}
const row = (...items) => group('row',...items)
const grid = (...items) => group('grid',...items)
const title = text => node('h3',text)
function field(text, input) {
  const label = node('label',text)
  label.append(input)
  return label
}
function input(value,type='text') {
  const el = node('input')
  el.type = type
  if (type === 'checkbox') el.checked = value
  else el.value = value
  if (type === 'number') { el.min = 0; el.step = 'any' }
  if (type === 'datetime-local') el.step = 1
  return el
}
function select(options, value) {
  const el = node('select')
  for (const [id,text] of options) el.add(new Option(text,id))
  if (value != null) el.value = value
  return el
}
function button(text,fn,cls='',readOnly=false) {
  const el = node('button',text,cls)
  el.disabled = !readOnly && (state.locked || viewer || conflict)
  el.onclick = fn
  return el
}
function send(action,args={}) {
  if (conflict || (viewer && action!=='week')) return
  if (!state || socket?.readyState !== 1 || pending || Date.now()-received > 4500) return
  pending = true
  $('result').textContent = '送信中…'
  socket.send(JSON.stringify({action,revision:state.revision,nonce,...args}))
}
const action = (text,cmd,args={},cls='',question) => button(text,()=>{
  if (!question || confirm(question)) send(cmd,args)
},cls)
function offline(message) {
  $('peers').textContent = ''
  $('conflict').hidden = true
  editing = conflict = false
  state = null
  pending = false
  $('console').hidden = true
  $('link').textContent = message
  $('result').textContent = ''
}
let retry, retryCount = 0, sessionKey, generation = 0
const tabs = typeof BroadcastChannel === 'function' ? new BroadcastChannel('geobox-login') : null
function leave(message='未接続',remembered=false) {
  generation++
  clearTimeout(retry)
  sessionKey = null
  retryCount = 0
  const old = socket
  socket = null
  old?.close()
  offline(message)
  $('login').hidden = false
  $('leave').hidden = true
  $('logout').hidden = !remembered
  $('key').value = ''
  panel.replaceChildren()
  $('transport').replaceChildren()
  $('nav').replaceChildren()
  for (const id of ['video','audio','status']) $(id).textContent=''
}
if (tabs) tabs.onmessage = () => leave('ログイン情報が変更されました')
async function sessionRequest(key,logout=false) {
  const headers = {'X-GeoBox-Session':'1'}
  if (key) headers.Authorization = 'Bearer '+key
  if (logout) headers['X-GeoBox-Logout']='1'
  return fetch('/api/relay',{method:'POST',headers,redirect:'error',cache:'no-store',signal:AbortSignal.timeout(10000)})
}
async function login(key='',remember=true) {
  const attempt = ++generation
  $('login').hidden = true
  $('logout').hidden = true
  offline('接続情報を確認中…')
  try {
    const response = await sessionRequest(remember?key:'',!remember)
    if (attempt!==generation) return
    if (response.status===200) return leave()
    if (response.status===401) return leave('認証に失敗しました')
    if (response.status!==204) throw Error()
    if (key) tabs?.postMessage('changed')
    sessionKey = remember ? 'session' : 'web '+key
    $('leave').hidden = false
    $('logout').hidden = !remember
    connect()
  } catch {
    if (attempt===generation) leave('通信を確認して再読み込みしてください',true)
  }
}
$('login').onsubmit = event => {
  event.preventDefault()
  const key = $('key').value.trim()
  $('key').value = ''
  if (key) login(key,$('remember').checked)
}
function connect() {
  offline(retryCount ? '再接続中…' : '接続中…')
  const ws = socket = new WebSocket((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + '/api/relay')
  ws.onopen = () => { if (socket===ws) ws.send(sessionKey) }
  ws.onclose = e => {
    if (socket!==ws) return
    clearTimeout(retry)
    if (sessionKey && ![1008,4009].includes(e.code) && retryCount < 8) {
      offline('再接続中…')
      retry = setTimeout(connect, Math.min(15000, 1000 * ++retryCount))
      return
    }
    leave(e.code===1008 ? '認証に失敗しました。キーとCookie設定を確認してください' : '未接続',sessionKey==='session')
  }
  ws.onmessage = e => {
    if (socket!==ws) return
    const data = JSON.parse(e.data)
    clearTimeout(retry)
    if (data.offline) {
      offline('Macの接続待ち')
      // A new connection may land on the instance with the player.
      if (location.protocol === 'https:') retry = setTimeout(()=>ws.close(),15000)
      return
    }
    if (data.role) {
      viewer = data.role === 'viewer'
      $('peers').textContent = (viewer?'閲覧専用':'操作可能')+' · 接続中 '+data.connections+' 台'
      return
    }
    retryCount = 0
    received = Date.now()
    if (data.nonce) nonce = data.nonce
    if (data.done) {
      pending = false
      $('result').textContent = data.result || ''
    }
    if (data.snapshot) {
      const changed = state?.revision !== data.snapshot.revision
      const redraw = changed || data.done || state?.loadingWeek || state?.dirty !== data.snapshot.dirty
      if (editing && changed && (!data.done || data.rejected || data.result?.startsWith('操作できません'))) {
        conflict = true
        $('conflict').hidden = false
        for (const el of document.querySelectorAll('#console button,#console select,#console input')) el.disabled=true
      }
      state = data.snapshot
      if (redraw && !conflict) render()
    }
    if (!state) return
    $('console').hidden = false
    $('link').textContent = state.locked ? 'ロック中 · 解除はMacで行ってください' : '● 接続済み'
    for (const id of ['status','audio','video']) $(id).textContent = data[id] || '待機中'
  }
}
$('leave').onclick = () => leave('切断しました',sessionKey==='session')
$('logout').onclick = async () => {
  leave('ログアウト中…')
  $('login').hidden = true
  tabs?.postMessage('logout')
  try {
    const response = await sessionRequest('',true)
    if (response.status!==204) throw Error()
    leave('ログアウトしました')
  } catch {
    leave('登録の解除に失敗しました。再度ログアウトしてください',true)
  }
}
setInterval(()=>{
  if (state && Date.now()-received > 5000) {
    offline('通信が途切れました')
    socket.close()
  }
},1000)

const panel = $('panel')
panel.addEventListener('input', e => {
  if (!viewer && page!=='devices' && e.target.type!=='date') editing=true
})
$('reload').onclick = () => {
  conflict=false
  $('conflict').hidden=true
  $('result').textContent=''
  render()
}
function render() {
  editing=false
  const {project:p,dirty,saved} = state
  const save = action('保存','save')
  save.disabled ||= !saved
  save.title = saved ? '上書き保存' : '初回保存はMacで行ってください'
  $('transport').replaceChildren(node('h2',p.name+(dirty?' *':'')),
    action('出力開始','start',{},'primary'),action('出力終了','stop',{},'danger','映像・音声の出力を終了しますか？'),
    action('取り消す','undo'),action('やり直す','redo'),save,
    action('ロック','lock',{},'','解除にはMac本体が必要です。ロックしますか？'))
  const nav = $('nav')
  const scroll = nav.scrollLeft
  const list = p.playlists.find(item=>item.id===page)
  if (!list && page !== 'schedule') page = 'devices'
  const link = (text,id) => button(text,()=>{page=id;render()},page===id?'active':'',true)
  nav.replaceChildren(link('出力設定','devices'),link('スケジューラ','schedule'))
  for (const [lane,text] of [['video','映像'],['audio','音声']]) {
    nav.append(title(text))
    for (const item of p.playlists.filter(x=>x.lane===lane)) nav.append(link(item.name||'名称未設定',item.id))
    nav.append(action('＋ '+text+'リスト','create',{lane}))
  }
  nav.scrollLeft = scroll
  panel.replaceChildren()
  if (list) playlist(list)
  else if (page==='schedule') schedule()
  else devices()
  if (viewer && page==='schedule') {
    for (const btn of panel.querySelectorAll('button')) if (btn.textContent==='編集') btn.hidden=true
  }
  if (state.locked || viewer) panel.querySelectorAll('input:not([type=date]),select').forEach(el=>el.disabled=true)
}

function devices() {
  const {project:p,displays,audio,rates} = state
  function picker(text,cmd,options,current,empty) {
    const values = options.map(x=>[String(x.id),x.name])
    if (empty) values.unshift(['',empty])
    if (current != null && !values.some(([id])=>id===String(current))) values.push([current,'現在の設定（未接続・未対応）'])
    const el = select(values,current)
    el.onchange = ()=> send(cmd,cmd==='rate'?{value:Number(el.value)}:{device:el.value})
    return field(text,el)
  }
  panel.append(row(node('h2','出力設定'),action('機器を再取得','refresh')),
    node('p','変更はMacの出力に反映されます。'),
    grid(picker('映像出力先 · 4K','display',displays,p.displayID,'出力先なし'),
      picker('送出レート','rate',rates.map(id=>({id,name:id+' Hz'})),p.refreshRate)),
    grid(picker('音声出力先','audio',audio,p.audioDeviceUID,'システムのデフォルト')),
    node('p','プロジェクトの新規作成、読み込み、初回保存はMacで行います。'))
}
function edits(ids) {
  return row(...[['複製','duplicate'],['コピー','copy'],['切り取り','cut'],['ペースト','paste']].map(
    ([text,cmd])=>action(text,cmd,ids)),action('削除','delete',ids,'danger',ids.track?'トラックを削除しますか？':'リストと関連する予定を削除しますか？'))
}
function playlist(p) {
  const ids = {playlist:p.id}
  const name = input(p.name), mute = input(p.muted,'checkbox')
  const settings = p.playbackSettings
  const color = input(settings.fadeColorHex,'color')
  const vi = input(settings.videoTrackFades.fadeIn,'number'), vo = input(settings.videoTrackFades.fadeOut,'number')
  const ai = input(settings.audioTrackFades.fadeIn,'number'), ao = input(settings.audioTrackFades.fadeOut,'number')
  const fades = (i,o)=>({fadeIn:i.valueAsNumber,fadeOut:o.valueAsNumber})
  panel.append(node('h2',p.lane==='video'?'映像リスト':'音声リスト'),
    grid(field('プレイリスト名',name),p.lane==='video' && field('ミュート',mute),field('映像フェード先',color)),
    grid(field('映像 IN 秒',vi),field('映像 OUT 秒',vo),field('音声 IN 秒',ai),field('音声 OUT 秒',ao)),
    row(button('設定を反映',()=>send('playlist',{...ids,name:name.value,muted:mute.checked,
      settings:{videoTrackFades:fades(vi,vo),audioTrackFades:fades(ai,ao),fadeColorHex:color.value}}),'primary'),edits(ids)),
    title('トラック　'+p.tracks.length))
  const file = select(state.files.map(x=>[x,x]))
  if (state.files.length) panel.append(grid(field('Media 内の素材',file),button('＋ 追加',()=>send('add',{...ids,file:file.value}))))
  else panel.append(node('p','素材を追加するには、Macで保存済みプロジェクトと同じ階層の Media フォルダに配置してください。'))
  p.tracks.forEach((t,index)=>{
    const target = {...ids,track:t.id}
    const image = t.kind==='image'
    const value = input(image ? t.imageDuration : Number((t.volume * 100).toFixed(10)), 'number')
    value.required = true
    let slider
    if (!image) {
      const {volumeMin, volumeMax} = state.project.defaults
      value.min = volumeMin * 100
      value.max = volumeMax * 100
      slider = input(value.value, 'range')
      Object.assign(slider, {min:value.min, max:value.max, step:'any', value:value.value})
      slider.oninput = () => { value.value = Number(slider.valueAsNumber.toFixed(2)) }
      value.oninput = () => { if (value.validity.valid) slider.value = value.value }
    }
    const details = node('details')
    details.append(node('summary','編集'),grid(slider && field('音声ゲイン',slider),
      field(image?'画像表示時間（秒）':'ゲイン（%）',value),
      button('反映',()=>{
        if (value.reportValidity()) send('track',{...target,value:image ? value.valueAsNumber : value.valueAsNumber / 100})
      })),edits(target))
    if (state.files.length) details.append(button('選択素材に差し替え',()=>send('replace',{...target,file:file.value})))
    panel.append(group('block',row(action('▶ 再生','play',target),node('b',(index+1)+'　'+t.path),
      index>0 && action('↑','move',{...target,before:p.tracks[index-1].id}),
      index<p.tracks.length-1 && action('↓','move',{...target,before:p.tracks[index+2]?.id})),details))
  })
}

function dateText(ms) {
  const date = new Date(ms)
  return new Date(ms-date.getTimezoneOffset()*60000).toISOString().slice(0,19)
}
const repeats = {once:'単発',daily:'毎日',weekly:'毎週'}
function schedule() {
  const {week,events,project:p,zone} = state
  const step = n => {
    const date = new Date(week+43200000)
    date.setDate(date.getDate()+n)
    send('week',{day:date.getTime()})
  }
  const day = input(dateText(week).slice(0,10),'date')
  day.onchange = ()=>{ if (day.value) send('week',{day:new Date(day.value+'T12:00').getTime()}) }
  const editor = node('div')
  function edit(event) {
    const entry = event?.entry
    const initial = event?.start ?? week+3600000*10
    const list = select(p.playlists.map(x=>[x.id,(x.lane==='video'?'映像':'音声')+' · '+x.name]),entry?.playlistID)
    const start = input(dateText(initial),'datetime-local')
    const end = input(dateText(event?.end ?? initial+3600000),'datetime-local')
    const fadeIn = input(entry?.fades.fadeIn ?? 2,'number')
    const fadeOut = input(entry?.fades.fadeOut ?? 2,'number')
    const repeat = select(Object.entries(repeats),entry?.repetition)
    const series = entry && (entry.repetition!=='once' || entry.parentSeriesID)
    const scope = select([['occurrence','この予定のみ'],['following','これ以降'],['all','すべて']])
    if (series) {
      const updateScope = () => {
        repeat.disabled = scope.value === 'occurrence'
        repeat.value = repeat.disabled ? 'once' : (event.seriesRepeat || entry.repetition)
      }
      scope.onchange = updateScope
      updateScope()
    }
    const target = ()=>({entry:entry?.id,occurrence:event?.start,scope:series?scope.value:'all'})
    editor.replaceChildren(title(entry?'予定の編集':'予定の追加'),grid(field('プレイリスト',list),field('繰り返し',repeat)),
      grid(field('開始',start),field('終了',end)),grid(field('IN 秒',fadeIn),field('OUT 秒',fadeOut),series && field('変更範囲',scope)),
      row(button('予定を保存',()=>send('schedule',{...target(),playlist:list.value,
        start:new Date(start.value).getTime(),end:new Date(end.value).getTime(),
        repetition:repeat.value,fades:{fadeIn:fadeIn.valueAsNumber,fadeOut:fadeOut.valueAsNumber}}),'primary'),
        button('キャンセル',()=>editor.replaceChildren())))
    if (entry) editor.append(button('予定を削除',()=>{
      if (confirm('指定した範囲の予定を削除しますか？')) send('removeEvent',target())
    },'danger'))
    editor.scrollIntoView({block:'nearest'})
  }
  panel.append(row(node('h2','スケジューラ'),button('前週',()=>step(-7),'',true),
    button('今日',()=>send('week',{day:Date.now()}),'',true),button('次週',()=>step(7),'',true)),
    grid(field('表示開始日',day),p.playlists.length && button('＋ 予定を追加',()=>edit(), 'primary')),
    node('p','7日間に開始する予定 · ブラウザの現地時刻で表示・入力（Macのタイムゾーン '+zone+'）'),editor)
  if (state.loadingWeek) return panel.append(node('p','予定を更新中…'))
  if (!events.length) panel.append(node('p',p.playlists.length?'この週に予定はありません。':'プレイリストを作成してください。'))
  for (const event of events) {
    const item = p.playlists.find(x=>x.id===event.entry.playlistID)
    const format = ms=>dateText(ms).replace('T',' ')
    panel.append(group('block',node('small',format(event.start)+' 〜 '+format(event.end)),
      row(node('b',(item?.lane==='video'?'映像':'音声')+' · '+item?.name),
        node('span',repeats[event.entry.repetition]+' · IN '+event.entry.fades.fadeIn+'秒 / OUT '+event.entry.fades.fadeOut+'秒'),button('編集',()=>edit(event)))))
  }
}

login()
