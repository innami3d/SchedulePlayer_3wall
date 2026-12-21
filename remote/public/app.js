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
  if ($('sheet').open) $('sheet').close()
  socket.send(JSON.stringify({action,revision:state.revision,nonce,...args}))
}
const action = (text,cmd,args={},cls='',question) => button(text,()=>{
  if (!question || confirm(question)) send(cmd,args)
},cls)
function offline(message) {
  $('sheet').close()
  $('sheet').replaceChildren()
  $('project').textContent='Web操作'
  $('transport').replaceChildren()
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
        if ($('sheet').open) {
          $('sheet').close()
          panel.prepend(...$('sheet').children)
          panel.scrollTop=0
        }
        $('conflict').hidden = false
        for (const el of document.querySelectorAll('#console button,#console select,#console input,#transport button')) el.disabled=true
      }
      state = data.snapshot
      if (redraw && !conflict) render()
    }
    if (!state) return
    const warnings = $('materialWarnings')
    const messages = data.materialWarnings || []
    const text = messages.length ? '⚠ 素材の規格を確認（最大20件表示）\n' + messages.join('\n') : ''
    if (warnings.textContent !== text) warnings.textContent = text
    warnings.hidden = !text
    $('console').hidden = false
    $('link').textContent = state.locked ? 'ロック中' : '● 接続済み'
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
let selected, singleDay = matchMedia('(max-width:760px)').matches
const writable = () => state && !viewer && !state.locked && !conflict
const heading = (caption,text) => group('heading',node('small',caption),node('h2',text))
const box = (...items) => group('box',...items)
const line = (text,control) => group('line',node('span',text),control)
const laneText = lane=>lane==='video'?'映像':'音声'
function glyph(name) {
  const paths = {
    devices:'M3 6h6m4 0h8M3 12h12m4 0h2M3 18h3m4 0h11M9 4v4h4V4zM15 10v4h4v-4zM6 16v4h4v-4z',
    schedule:'M4 5h16v16H4zM4 10h16M8 3v4M16 3v4M8 14h2m3 0h2M8 17h2',
    list:'M4 7h16M4 12h16M4 17h16',
    save:'M12 15V3m-4 8 4 4 4-4M4 14v6h16v-6',
    unlock:'M5 10h14v11H5zM8 10V7a4 4 0 0 1 8 0',
    lock:'M5 10h14v11H5zM8 10V7a4 4 0 0 1 8 0v3',
    undo:'M9 5 3 11l6 6M4 11h10q6 0 6 8',
    redo:'M15 5l6 6-6 6M20 11H10q-6 0-6 8'
  }
  const svg=document.createElementNS('http://www.w3.org/2000/svg','svg')
  const path=document.createElementNS(svg.namespaceURI,'path')
  svg.setAttribute('viewBox','0 0 24 24')
  svg.setAttribute('aria-hidden','true')
  path.setAttribute('d',paths[name])
  svg.append(path)
  return svg
}
function iconButton(el,icon,only=false){
  if(only){
    el.title=el.textContent
    el.setAttribute('aria-label',el.title)
    el.textContent=''
  }
  el.prepend(glyph(icon))
  return el
}
function showSheet(...parts) {
  const sheet=$('sheet')
  editing=true
  sheet.replaceChildren(...parts)
  sheet.oncancel=()=>{editing=false}
  sheet.showModal()
}
function cancelSheet(){
  $('sheet').close()
  editing=false
}
function menu(ids,name) {
  if (!writable()) return
  showSheet(heading(ids.track?'トラック':'プレイリスト',name),edits(ids),button('閉じる',cancelSheet))
}
function render() {
  editing=false
  const {project:p,dirty,saved} = state
  const save = iconButton(action('保存','save'),'save')
  save.disabled ||= !saved
  save.title = saved ? '上書き保存' : '初回保存はMacで行ってください'
  $('project').textContent=p.name+(dirty?' · 未保存':'')
  $('rate').textContent='4K固定 · '+p.refreshRate+' Hz'
  const lock = state.locked && state.supportsUnlock
    ? action('ロック解除','unlock',{},'','全端末のロックを解除しますか？ 操作権限のある端末で手動再生・停止・編集が可能になります。')
    : action(state.locked?'解除はMacで':'画面をロック','lock',{},'','全端末の手動再生・停止・編集をロックしますか？')
  lock.disabled = viewer || conflict || (state.locked && !state.supportsUnlock)
  $('transport').replaceChildren(
    iconButton(action('取り消す','undo'),'undo',true),iconButton(action('やり直す','redo'),'redo',true),
    save,iconButton(lock,state.locked && state.supportsUnlock?'unlock':'lock'),
    action('出力開始','start'),action('出力終了','stop',{},'danger','映像・音声の出力を終了しますか？'))
  lock.setAttribute('aria-label',lock.textContent)
  lock.title=lock.textContent
  lock.lastChild.replaceWith(node('span',lock.textContent))
  const nav=$('nav')
  const scroll=nav.scrollLeft
  const list=p.playlists.find(item=>item.id===page)
  if (!list && page!=='schedule') page='devices'
  const link=(text,id,icon)=>iconButton(button(text,()=>{
    if (editing && !confirm('未反映の入力を破棄しますか？')) return
    page=id
    selected=null
    render()
    panel.scrollTop=0
  },page===id?'active':'',true),icon)
  nav.replaceChildren(link('プロジェクト設定','devices','devices'),link('スケジューラ設定','schedule','schedule'))
  for(const lane of ['video','audio']){
    const label=laneText(lane)+'プレイリスト'
    nav.append(title(label))
    for(const item of p.playlists.filter(x=>x.lane===lane)){
      const el=link(item.name||'名称未設定',item.id,'list')
      el.draggable=!!writable()
      el.ondragstart=e=>e.dataTransfer.setData('application/x-playlist',item.id)
      el.oncontextmenu=e=>{e.preventDefault();menu({playlist:item.id},item.name)}
      nav.append(el)
    }
    const add=action(matchMedia('(max-width:760px)').matches?'＋ '+label+'作成':'＋ プレイリスト作成','create',{lane},'add '+lane)
    add.setAttribute('aria-label',label+'作成')
    nav.append(add)
  }
  nav.append(node('p',viewer?'閲覧専用':state.locked?'ロック中は時刻設定に従って再生します。':'右クリックで編集\n映像・音声それぞれ同時再生は1つ'))
  nav.scrollLeft=scroll
  const previous=panel.querySelector('.calendar')?.scrollTop
  panel.replaceChildren()
  if (list) playlist(list)
  else if (page==='schedule') schedule(previous)
  else devices()
  if (!writable()) panel.querySelectorAll('input:not([type=date]),select').forEach(el=>el.disabled=true)
}
function devices() {
  const {project:p,displays,audio,rates} = state
  function picker(text,cmd,options,current,empty) {
    const values = options.map(x=>[String(x.id),x.name])
    if (empty) values.unshift(['',empty])
    if (current != null && !values.some(([id])=>id===String(current))) values.push([current,'現在の設定（未接続・未対応）'])
    const el = select(values,current)
    el.onchange = ()=> send(cmd,(cmd==='rate'||cmd==='materialFPS')?{value:Number(el.value)}:{device:el.value})
    return field(text,el)
  }
  panel.append(row(heading('プロジェクト','出力設定'),action('出力機器を再取得','refresh')),
    title('プロジェクト'),box(line('プロジェクト名',node('b',p.name))),
    title('映像出力 · 4K固定 / 1系統'),
    box(picker('映像出力先','display',displays,p.displayID,'出力先を選択'),
        rates.length?picker('送出リフレッシュレート','rate',rates.map(id=>({id,name:id+' Hz'})),p.refreshRate):
          node('p','4K対応の映像出力先を選択してください。')),
    node('p','出力先を設定すると4K信号へ切り替えます。再生のない時間は黒画面を送出します。'),
    ...(state.materialRates ? [
      title('素材の規格を固定'),
      box(picker('解像度','materialResolution',state.materialResolutions.map(id=>({id,name:id})),p.materialResolution,'指定なし'),
          picker('フレームレート','materialFPS',state.materialRates.map(id=>({id,name:id+' fps'})),p.materialFPS,'指定なし')),
      node('p','指定と異なる素材に警告を表示します。静止画は解像度のみ確認し、再生は止めません。')
    ] : []),
    title('音声出力'),box(picker('音声出力先','audio',audio,p.audioDeviceUID,'システムのデフォルト')),
    node('p','変更はMacに反映されます。初回保存とプロジェクトの読み込みはMacで行います。'))
}
function edits(ids) {
  return row(...[['複製','duplicate'],['コピー','copy'],['切り取り','cut'],['ペースト','paste']].map(
    ([text,cmd])=>action(text,cmd,ids)),action('削除','delete',ids,'danger',ids.track?'トラックを削除しますか？':'リストと関連する予定を削除しますか？'))
}
const muteDB = -100
const faderPosition = db => db < -20 ? -20 + (db + 20) / 5 : db
const faderDB = position => position < -20 ? -20 + (position + 20) * 5 : position
const decibels = volume => volume > 0 ? Math.max(muteDB, Number((20 * Math.log10(volume)).toFixed(2))) : muteDB
function linearGain(db, {volumeMin, volumeMax}) {
  if (db <= decibels(volumeMin)) return volumeMin
  if (db >= decibels(volumeMax)) return volumeMax
  return Math.max(volumeMin, Math.min(volumeMax, 10 ** (db / 20)))
}

function playlist(p) {
  const ids = {playlist:p.id}
  const name = input(p.name), mute = input(p.muted,'checkbox')
  const settings = p.playbackSettings
  const color = input(settings.fadeColorHex,'color')
  const vi = input(settings.videoTrackFades.fadeIn,'number'), vo = input(settings.videoTrackFades.fadeOut,'number')
  const ai = input(settings.audioTrackFades.fadeIn,'number'), ao = input(settings.audioTrackFades.fadeOut,'number')
  const fades = (i,o)=>({fadeIn:i.valueAsNumber,fadeOut:o.valueAsNumber})
  const apply=button('設定を反映',()=>send('playlist',{...ids,name:name.value,muted:mute.checked,
      settings:{videoTrackFades:fades(vi,vo),audioTrackFades:fades(ai,ao),fadeColorHex:color.value}}),'primary')
  panel.append(row(heading(laneText(p.lane)+'プレイリスト',p.name),button('編集…',()=>menu(ids,p.name)),apply),
    box(field('プレイリスト名',name),p.lane==='video' && field('プレイリスト全体をミュート',mute)),
    title('トラック間の再生設定'),
    box(grid(field('映像トラック間 IN（秒）',vi),field('映像トラック間 OUT（秒）',vo)),
      grid(field('音声トラック間 IN（秒）',ai),field('音声トラック間 OUT（秒）',ao)),field('映像フェード先',color)),
    row(title('トラック'),node('small','登録順に再生・末尾からループ')))
  const file=select(state.files.map(x=>[x,x]))
  const table=group('tracks',group('track labels',...['順序','ファイル','種類','表示時間',''].map(x=>node('span',x))))
  const inspector=group('inspector')
  const kind={video:'動画',image:'画像',audio:'音声'}
  function drop(el,before){
    el.ondragover=e=>{if(writable() && e.dataTransfer.types.includes('application/x-track')){
      e.preventDefault()
      el.classList.add('over')
    }}
    el.ondragleave=()=>el.classList.remove('over')
    el.ondrop=e=>{
      e.preventDefault()
      el.classList.remove('over')
      const track=e.dataTransfer.getData('application/x-track')
      if(track && track!==before && writable()) send('move',{...ids,track,before})
    }
  }
  p.tracks.forEach((t,index)=>{
    const target={...ids,track:t.id}
    const image=t.kind==='image'
    const play=action('▶','play',target,'play')
    play.setAttribute('aria-label',t.path+'を再生')
    const info=button(t.path,()=>inspect(),'filename',true)
    info.title=t.path
    const tr=group('track',node('span','☰  '+(index+1)),info,node('span',kind[t.kind]),node('span',image?t.imageDuration+'秒':'—'),play)
    function inspect(scroll=true){
      selected=t.id
      for (const item of table.children) item.classList.toggle('active',item===tr)
      const value = input(image ? t.imageDuration : decibels(t.volume), 'number')
      value.required = true
      let slider
      if (!image) {
        const {volumeMin, volumeMax} = state.project.defaults
        value.min = decibels(volumeMin)
        value.max = decibels(volumeMax)
        slider = input(value.value, 'range')
        Object.assign(slider, {min:faderPosition(Number(value.min)), max:faderPosition(Number(value.max)), step:'any'})
        const sync = () => {
          if (!value.validity.valid) return
          slider.value = faderPosition(value.valueAsNumber)
          slider.setAttribute('aria-valuetext',value.valueAsNumber===muteDB?'無音':value.value+' dB')
        }
        slider.oninput = () => {
          const db = faderDB(slider.valueAsNumber)
          value.value = Math.max(Number(value.min),Math.min(Number(value.max),Math.abs(db)<0.2?0:Number(db.toFixed(1))))
          sync()
        }
        value.oninput = sync
        sync()
      }
      if (slider) slider.disabled=!writable()
      value.disabled=!writable()
      inspector.replaceChildren(title(t.path),
        row(slider && field(state.project.defaults.volumeMin === 0 ? '音声ゲイン（−100で無音）' : '音声ゲイン',slider),field(image?'画像表示時間（秒）':'ゲイン（dB）',value),
          slider && Number(value.min)<=0 && Number(value.max)>=0 && button('0 dB',()=>{
            value.value=0
            value.dispatchEvent(new Event('input',{bubbles:true}))
          }),
          button('反映',()=>{
            if (!value.reportValidity()) return
            const number = value.valueAsNumber
            const volume = image || number === decibels(t.volume) ? t.volume : linearGain(number, state.project.defaults)
            send('track',{...target,value:image ? number : volume})
          },'primary')),
        row(index>0 && action('↑','move',{...target,before:p.tracks[index-1].id}),
          index<p.tracks.length-1 && action('↓','move',{...target,before:p.tracks[index+2]?.id}),
          edits(target),state.files.length && button('選択素材に差し替え',()=>send('replace',{...target,file:file.value}))))
      if(scroll)inspector.scrollIntoView({block:'nearest'})
    }
    tr.onclick=e=>{if(!e.target.closest('button'))inspect()}
    tr.oncontextmenu=e=>{e.preventDefault();menu(target,t.path)}
    tr.draggable=!!writable()
    tr.ondragstart=e=>e.dataTransfer.setData('application/x-track',t.id)
    drop(tr,t.id)
    table.append(tr)
    if(selected===t.id) inspect(false)
  })
  const last=node('p',writable()?'トラックをドラッグして並べ替え · 行を選択して編集':'トラックを選択して設定を確認')
  drop(last,null)
  table.append(last)
  panel.append(table,inspector,state.files.length?
    row(field('Media 内の素材',file),button('＋ 追加',()=>send('add',{...ids,file:file.value}))):
    node('p','素材は保存済みプロジェクトと同じ階層の Media フォルダに配置してください。'))
}
function dateText(ms) {
  const date = new Date(ms)
  return new Date(ms-date.getTimezoneOffset()*60000).toISOString().slice(0,19)
}
const repeats = {once:'単発',daily:'毎日',weekly:'毎週'}
function schedule(previous) {
  const {week,events,project:p,zone} = state
  const step = n => {
    const date = new Date(week+43200000)
    date.setDate(date.getDate()+n)
    send('week',{day:date.getTime()})
  }
  const day = input(dateText(week).slice(0,10),'date')
  day.onchange = ()=>{ if (day.value) send('week',{day:new Date(day.value+'T12:00').getTime()}) }
  const editor = $('sheet')
  function edit(event,draft={}) {
    if(!writable() || !p.playlists.length) return
    editing=true
    const entry = event?.entry
    const initial = draft.start ?? event?.start ?? week+3600000*10
    const list = select(p.playlists.map(x=>[x.id,(x.lane==='video'?'映像':'音声')+' · '+x.name]),draft.id ?? entry?.playlistID)
    const start = input(dateText(initial),'datetime-local')
    const end = input(dateText(draft.end ?? event?.end ?? initial+3600000),'datetime-local')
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
    showSheet(title(entry?'予定の編集':'予定の追加'),grid(field('プレイリスト',list),field('繰り返し',repeat)),
      grid(field('開始',start),field('終了',end)),grid(field('IN 秒',fadeIn),field('OUT 秒',fadeOut),series && field('変更範囲',scope)),
      row(button('予定を保存',()=>send('schedule',{...target(),playlist:list.value,
        start:new Date(start.value).getTime(),end:new Date(end.value).getTime(),
        repetition:repeat.value,fades:{fadeIn:fadeIn.valueAsNumber,fadeOut:fadeOut.valueAsNumber}}),'primary'),
        button('キャンセル',cancelSheet)))
    if (entry) editor.append(button('予定を削除',()=>{
      if (confirm('指定した範囲の予定を削除しますか？')) send('removeEvent',target())
    },'danger'))
  }
  const add=button('＋ 予定を追加',()=>edit(),'primary')
  add.disabled ||= !p.playlists.length
  const mode=one=>button(one?'日':'週',()=>{
    singleDay=one
    render()
  },singleDay===one?'active':'',true)
  const count=singleDay?1:7
  day.setAttribute('aria-label','表示開始日')
  panel.append(row(heading('プロジェクト','スケジューラ設定'),add),
    group('row tools',button('今日',()=>send('week',{day:Date.now()}),'',true),
      button('‹',()=>step(-count),'arrow',true),button('›',()=>step(count),'arrow',true),
      day,group('segment',mode(false),mode(true))),
    row(node('small','● 映像','blue'),node('small','● 音声','orange'),
      node('small',!writable()?'予定を選択して詳細を表示':matchMedia('(pointer:coarse)').matches?'予定をタップして編集':'空き時間をなぞって追加 · 予定をドラッグして移動 · 上下端で長さ調整')))
  if (state.loadingWeek) return panel.append(node('p','予定を更新中…'))
  const calendar=group('calendar')
  const hour=56
  const height=hour*24
  const minutes=(date)=>date.getHours()*60+date.getMinutes()+date.getSeconds()/60
  const at=(date,n)=>new Date(date.getFullYear(),date.getMonth(),date.getDate(),0,n).getTime()
  const dayStart=new Date(week)
  const items=new Map(p.playlists.map(item=>[item.id,item]))
  const clock=ms=>dateText(ms).slice(11,16)
  const column=group('times',node('div','時刻','dayhead'))
  for(let h=0;h<24;h++) column.append(node('div',String(h).padStart(2,'0')+':00'))
  const body=group('days',column)
  body.style.gridTemplateColumns='52px repeat('+count+',minmax(112px,1fr))'
  calendar.append(body)
  // Keep new and moved entries as drafts until the operator confirms the sheet.
  function gestures(lane,date,kind) {
    function slot(y) {
      return Math.min(1440,Math.max(0,Math.round((y-lane.getBoundingClientRect().top)*4/hour)*15))
    }
    const defaultId=p.playlists.find(x=>x.lane===kind)?.id
    lane.ondragover=e=>{
      if(writable() && e.dataTransfer.types.includes('application/x-playlist')){
        e.preventDefault()
        lane.classList.add('over')
      }
    }
    lane.ondragleave=()=>lane.classList.remove('over')
    lane.ondrop=e=>{
      lane.classList.remove('over')
      e.preventDefault()
      const id=e.dataTransfer.getData('application/x-playlist')
      if(items.has(id))edit(null,{id,start:at(date,Math.min(1425,slot(e.clientY)))})
    }
    lane.ondblclick=e=>{
      if(e.target===lane) edit(null,{id:defaultId,start:at(date,Math.min(1425,slot(e.clientY)))})
    }
    lane.onpointerdown=e=>{
      if(!writable() || e.button!==0 || e.pointerType==='touch' || !p.playlists.length)return
      const block=e.target.closest('.event')
      const event=block?.eventData
      const rect=block?.getBoundingClientRect()
      const edge=rect && Math.min(6,rect.height/4)
      const side=!block?'add':e.clientY-rect.top<edge?'start':rect.bottom-e.clientY<edge?'end':'move'
      const anchor=slot(e.clientY)
      const ghost=node('div',null,'ghost')
      let draft
      function move(m){
        if(!lane.isConnected || !writable()) return finish()
        if(Math.abs(m.clientY-e.clientY)+Math.abs(m.clientX-e.clientX)<5 && !draft)return
        const to=slot(m.clientY)
        const delta=(to-anchor)*60000
        if(!event){
          const begin=Math.min(1425,anchor,to)
          draft={id:defaultId,start:at(date,begin),end:at(date,Math.max(begin+15,anchor,to))}
        }else if(side==='move'){
          const dest=document.elementFromPoint(m.clientX,m.clientY)?.closest('.lane')
          const shift=dest?Number(dest.dataset.date)-date.getTime():0
          draft={start:event.start+delta+shift,end:event.end+delta+shift}
        }else if(side==='start'){
          draft={start:Math.min(event.start+delta,event.end-900000),end:event.end}
        }else{
          draft={start:event.start,end:Math.max(event.end+delta,event.start+900000)}
        }
        ghost.textContent=dateText(draft.start).slice(5,10)+' '+clock(draft.start)+' – '+clock(draft.end)
        ghost.style.top=Math.min(height-32,to*hour/60)+'px'
        lane.append(ghost)
      }
      function finish(){
        ghost.remove()
        window.removeEventListener('pointermove',move)
        window.removeEventListener('pointerup',up)
        window.removeEventListener('pointercancel',finish)
        window.removeEventListener('blur',finish)
      }
      function up(){
        finish()
        if(!draft || !lane.isConnected || !writable()) return
        if(block){
          const handler=block.onclick
          block.onclick=null
          setTimeout(()=>{block.onclick=handler},0)
        }
        edit(event,draft)
      }
      window.addEventListener('pointermove',move)
      window.addEventListener('pointerup',up)
      window.addEventListener('pointercancel',finish)
      window.addEventListener('blur',finish)
    }
  }
  const dayEvents=[]
  for(let i=0;i<count;i++){
    const date=new Date(at(dayStart,i*1440))
    const start=date.getTime(), end=at(date,1440)
    const today=date.toDateString()===new Date().toDateString()
    const header=group('dayhead',node('small',date.toLocaleDateString('ja-JP',{weekday:'short'})),node('b',date.getDate()),
      group('lanes',node('span','映像'),node('span','音声')))
    const col=group(today?'today':'',header)
    const lanes=group('lanes')
    for (const kind of ['video','audio']){
      const lane=group('lane '+kind)
      lane.dataset.date=start
      lane.style.height=height+'px'
      gestures(lane,date,kind)
      const entries=events.filter(e=>e.start<end && e.end>start && items.get(e.entry.playlistID)?.lane===kind)
      for(const event of entries){
        const item=items.get(event.entry.playlistID)
        const label=clock(event.start)+' – '+clock(event.end)+' '+item.name
        const el=button('',()=>{
          if(writable())edit(event)
          else showSheet(heading(laneText(kind),item.name),node('p',description(event)),button('閉じる',cancelSheet,'',true))
        },'event',true)
        el.eventData=event
        el.title=label
        el.append(node('b',item.name),node('span',clock(event.start)+' – '+clock(event.end)))
        const top=event.start<=start?0:minutes(new Date(event.start))
        const bottom=event.end>=end?1440:minutes(new Date(event.end))
        el.style.top=top*hour/60+'px'
        el.style.height=Math.max(14,(bottom-top)*hour/60)+'px'
        const overlap=entries.filter(x=>x.start<event.end && x.end>event.start)
        el.style.left=(100*overlap.indexOf(event)/overlap.length)+'%'
        el.style.width=(100/overlap.length)+'%'
        lane.append(el)
        if (!dayEvents.includes(event)) dayEvents.push(event)
      }
      lanes.append(lane)
    }
    col.append(lanes)
    body.append(col)
  }
  function description(event){
    return dateText(event.start).replace('T',' ')+' 〜 '+dateText(event.end).replace('T',' ')+' · '+
      repeats[event.entry.repetition]+' · IN '+event.entry.fades.fadeIn+'秒 / OUT '+event.entry.fades.fadeOut+'秒'
  }
  panel.append(calendar,node('p','終了時刻にフェードアウトを開始します。重なる予定は開始が遅い方を優先します。'),
    node('p','ブラウザの現地時刻で表示・入力（Macのタイムゾーン '+zone+'）'))
  if(!p.playlists.length) panel.append(node('p','プレイリストを作成し、カレンダーにドラッグしてください。'))
  for(const [idx,text] of ['前','次'].entries()){
    const arrow=panel.querySelectorAll('.arrow')[idx]
    arrow.title=text+(singleDay?'日':'週')
    arrow.setAttribute('aria-label',arrow.title)
  }
  calendar.scrollTop=previous ?? Math.max(0,(dayEvents.length?new Date(dayEvents[0].start).getHours()-1:8)*hour)
  panel.append(title('予定一覧'))
  if(!dayEvents.length)panel.append(node('p','この期間に開始する予定はありません。'))
  for(const event of dayEvents.sort((a,b)=>a.start-b.start)){
    const item=items.get(event.entry.playlistID)
    panel.append(group('line',group('',node('b',laneText(item.lane)+' · '+item.name),node('p',description(event))),
      writable() && button('編集',()=>edit(event))))
  }
}
document.addEventListener('keydown',e=>{
  if (!writable() || $('sheet').open || !(e.metaKey || e.ctrlKey) || e.altKey) return
  const key=e.key.toLowerCase()
  if(key==='s' && !e.shiftKey){
    e.preventDefault()
    if(editing) $('result').textContent='入力した設定を反映してから保存してください。'
    else if(state.saved) send('save')
    else $('result').textContent='初回保存はMacで行ってください。'
  } else if(key==='z' && !e.target.closest('input,select,textarea') && !editing){
    e.preventDefault()
    send(e.shiftKey?'redo':'undo')
  }
})
login()
