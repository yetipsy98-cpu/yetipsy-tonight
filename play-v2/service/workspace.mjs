import {shiftData,summarize,matches} from './shift.mjs?v=1'
const e=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]))
const money=v=>'RM '+Number(v||0).toLocaleString('en-MY',{minimumFractionDigits:2,maximumFractionDigits:2})
const time=v=>v?new Date(v).toLocaleTimeString('en-GB',{hour:'2-digit',minute:'2-digit',timeZone:'Asia/Kuala_Lumpur'}):'—'
const button=(action,label,cls='',disabled=false)=>`<button type="button" data-act="${action}" class="${cls}" ${disabled?'disabled':''}>${label}</button>`
function history(r){
 const b=r.bill,list=[]
 if(b?.created)list.push([b.created,'开单',b.items.map(i=>i.name+' × '+i.qty).join('、')])
 if(b?.paid)list.push([b.paid,'已收款',String(b.method||'').toUpperCase()])
 r.events.forEach(v=>{if(v.time)list.push([v.time,v.group?'整组代点':'顾客点单',v.name]);if(v.served)list.push([v.served,'已出杯',v.name])})
 return list.sort((a,b)=>Date.parse(b[0])-Date.parse(a[0])).map(([t,k,n])=>`<li><time>${time(t)}</time><div><b>${k}</b><p>${e(n)}</p></div></li>`).join('')||'<li>暂无点单记录</li>'
}
export function createWorkspace(api){
 const root=document.getElementById('tab-shift'),data=shiftData(api),find=s=>root.querySelector(s)
 let epoch=0,visible=false,fetching=null,rows=[],chosen='',kind='all',query='',timer,signature='',focusOrder='',loading=false,day='',lastAt=0,form=null,showQR=false
 const packs=()=>api.products().filter(p=>p.active&&p.freeflow_package).sort((a,b)=>Number(a.price_rm)-Number(b.price_rm))
 const current=()=>rows.find(r=>r.key===chosen)
 function report(message,bad=false){const m=find('.shiftMessage');if(!m)return;m.textContent=message;m.classList.toggle('bad',bad);m.hidden=!message}
 function clearQr(){if(showQR)api.stopCode();showQR=false}
 function stop(){visible=false;epoch++;clearInterval(timer);clearQr();fetching=null;loading=false}
 function reset(){stop();rows=[];chosen='';kind='all';query='';form=null;focusOrder='';signature='';lastAt=0;root.replaceChildren()}
 function start(){
  if(visible){refresh(true);return}
  visible=true;epoch++;signature=''
  try{if(!focusOrder&&data.pending())makeForm()}catch{}
  root.innerHTML=`<header class="shiftTitle"><div><span class="cap">FREEFLOW　 /　<span id="bizDay">—</span></span><h1>畅饮分组</h1></div><div class="shiftTools"><small id="syncAt">正在连接</small>${button('refresh','↻ 刷新')}${button('archive','全部管理 ↗','outline')}${button('new','＋ 开组','go')}</div></header>
  <div class="shiftMessage" role="status" hidden></div><div class="shiftCounts"></div>
  <div class="floor"><section class="roster"><input id="findVisit" type="search" autocomplete="off" aria-label="找桌号、顾客或订单" placeholder="找桌号、顾客或订单"><div class="choices"></div><div class="rosterRows"></div></section><section class="desk"><div class="waiting">正在读取分组与账单…</div></section></div>`
  find('#findVisit').value=query
  find('#findVisit').oninput=ev=>{query=ev.target.value;roster()}
  find('#findVisit').onkeydown=ev=>{const list=find('.rosterRows').querySelectorAll('button');if(ev.key==='Enter'&&list.length===1)list[0].click()}
  refresh(true);timer=setInterval(()=>{if(!document.hidden)refresh()},12000)
 }
 function roster(){
  const totals=summarize(rows)
  find('.floor').classList.toggle('emptyFloor',rows.length===0)
  find('.shiftCounts').innerHTML=`<button data-act="all"><strong>${totals.live}</strong> 活跃组　${totals.pax} 人</button><button data-act="bind"><strong>${totals.missing}</strong> 待绑定名额</button><button data-act="pay"><strong>${totals.orders}</strong> 待收单${api.cashier()?' · '+money(totals.owed):''}</button>${api.cashier()?button('pending','待审核 '+api.waiting()):''}${api.owner()?button('approval','订单审批'+(api.approvals()?' · '+api.approvals():'')):''}`
  find('.choices').innerHTML=[['all','现场'],['bind','待绑定'],['pay','待收'],['closed','已结束']].map(([id,label])=>button(id,label,kind===id?'picked':'')).join('')
  const list=rows.filter(r=>matches(r,kind,query)),el=find('.rosterRows'),top=el.scrollTop
  el.innerHTML=list.map(r=>`<button data-visit="${e(r.key)}" aria-pressed="${r.key===chosen&&!form}"><span><b>${e(r.table)}</b><small>${e(r.name)} ${r.id?' · '+r.capacity+' 人':''}</small></span><span><em class="${r.debt?'due':r.missing?'caution':''}">${r.debt?'待收款':r.stage}</em><small>${r.id?r.members.length+' / '+r.capacity+' 已绑':e(r.order_no)}</small></span></button>`).join('')||'<div class="waiting">没有符合条件的桌次</div>'
  el.scrollTop=top
 }
 function makeForm(){
  let pending
  try{pending=data.pending()}catch{report('浏览器不允许保存请求，请检查隐私设置',true);return}
  const items=packs()
  form={id:pending?.p_items[0].product_id||items[0]?.id,n:pending?.p_items[0].quantity||1,table:pending?.p_table||'',pending}
 }
 function drawForm(){
  const items=packs(),locked=!!form.pending,p=items.find(x=>x.id===form.id),desk=find('.desk')
  if(!api.cashier()||(!items.length&&!locked)){desk.innerHTML=`<article class="startHere"><span class="cap">NEW ORDER</span><h2>今天从这里开始</h2><p>直接选酒，桌号可稍后填写。</p>${button('simple','进入点单','go')}${button('archive','查看 FreeFlow')}</article>`;return}
  desk.innerHTML=`<div class="entryGrid"><article><span class="cap">FREEFLOW　/　NEW GROUP</span><h2>${locked?'核对上次开单':'开畅饮组'}</h2><div class="fieldLabel">选择配套</div><div class="menuPicks">${items.map((x,i)=>`<button type="button" data-pack="${e(x.id)}" aria-pressed="${form.id===x.id}" ${locked?'disabled':''}><small>0${i+1}</small><b>${e(x.name)}</b><strong>RM ${Number(x.price_rm)}</strong></button>`).join('')}</div>
  ${Number(p?.price_rm)===45?'<p class="warningText">RM45 不适用于公共假期及前夕。</p>':''}
  <div class="fieldLabel">份数</div><div class="countPicks">${[1,2,3,4,5,6].map(n=>button('qty'+n,n,form.n===n?'picked':'',locked)).join('')}${button('minus','−','',locked||form.n<=1)}${button('plus','＋','',locked||form.n>=20)}</div>
  <label class="fieldLabel" for="visitTable">桌号 <small>选填</small></label><input id="visitTable" maxlength="32" placeholder="输入食阁桌号，或留空" value="${e(form.table)}" ${locked?'disabled':''}><div class="matchTable"></div></article>
  <aside class="tabBill"><span class="cap">本次账单</span><h3>${e(p?.name||'原订单')}</h3><p>${money(p?.price_rm)}　×　${form.n} 份</p><div class="tear"></div><small>套餐小计</small><strong class="billSum">${money(Number(p?.price_rm)*form.n)}</strong>${locked?'<p>上次提交结果未确认。重试会沿用同一请求。</p>'+button('retry','核对并重试原单','go')+button('check','查看订单记录')+button('forget','已核对，解除锁定','flat'):button('now','开组并进入收款 →','go')+button('later','先挂单','outline')}<small>如需混合配套、兑换或指定营业日，请使用完整点单。</small>${button('full','完整点单 ↗','flat')}</aside></div>`
  find('#visitTable').oninput=ev=>{form.table=ev.target.value;match()};match()
 }
 function match(){
  const el=find('.matchTable');if(!el||!form)return
  const same=rows.filter(r=>r.id&&r.phase!=='ended'&&form.table.trim()&&r.table.toLowerCase()===form.table.trim().toLowerCase())
  el.innerHTML=same.length?'<p class="warningText">这桌已有分组，先核对是否只需加人。</p>'+same.map(r=>`<button data-visit="${e(r.key)}">打开 ${e(r.table)} · ${e(r.name)} · ${r.capacity} 人 →</button>`).join(''):''
 }
 function renderDesk(){
  const r=current(),desk=find('.desk')
  if(form){drawForm();return}
  if(!r){makeForm();if(form)drawForm();return}
  const b=r.bill,live=r.phase==='live',ended=r.phase==='ended',payable=r.debt&&b?.payment==='unpaid'&&api.cashier()
  desk.innerHTML=`<div class="visitBody"><article><div class="visitTitle"><div><span class="cap">${e(r.name)}　/　${e(r.order_no)}</span><h2>${e(r.table)}</h2></div><em>${r.stage}</em></div>
  ${r.id?`<div class="visitMetrics"><b>${r.members.length} / ${r.capacity}<small>已绑定人数</small></b><b>${r.cups}<small>已出杯</small></b><b>${r.events.filter(x=>!x.served&&['pending','queued','claimed'].includes(x.status)).length}<small>待出杯</small></b></div>
  <div class="taskBar">${live&&r.missing?button('qr','出示绑定码','go')+button('scan','扫会员码'):''}${!ended?button('pax','＋ 加人 / 差价'):''}${live?button('proxy','代点',r.missing?'':'go'):''}${button('details','管理本组 ↗')}</div>
  <div class="slots">${r.members.map((m,i)=>`<span><i>${String(i+1).padStart(2,'0')}</i>${e(m.name||('顾客 '+(i+1)))}</span>`).join('')}${r.missing&&!ended?`<span class="vacant">剩余 ${r.missing} 名额</span>`:''}</div>`:''}
  <div id="codeArea"></div><div class="visitLog"><h3>本单记录</h3><ul>${history(r)}</ul></div></article>
  <aside class="tabBill"><span class="cap">整单账单</span>${b?`<h3>${e(b.order_no)}</h3>${b.items.map(i=>`<p>${e(i.name)} × ${i.qty}</p>`).join('')}<div class="tear"></div><p>订单金额　${money(b.amount)}</p><small>${r.debt?(b.payment==='paid'?'待补收':'待收款'):Number(b.balance)<0?'待退款':'已结清'}</small><strong class="billSum">${money(Math.abs(Number(b.balance)))}</strong>${payable?button('checkout','进入收款 →','go'):r.debt&&r.id&&api.cashier()?button('pax','处理差价','go'):''}`: '<p>本次列表未返回金额，请到原单核对。</p>'}
  ${button('record','订单记录 ↗','flat')}${r.day?'<small>营业日 '+e(r.day)+'</small>':''}</aside></div>`
 }
 function select(k){clearQr();chosen=k;focusOrder='';form=null;roster();renderDesk();jump()}
 function jump(){if(innerWidth<860)find('.desk').scrollIntoView({block:'start'})}
 async function refresh(force=false){
  if(!visible)return
  const token=epoch
  while(fetching){if(!force)return;await fetching;if(token!==epoch)return}
  let release
  fetching=new Promise(resolve=>{release=resolve})
  try{
   const next=await data.load();if(token!==epoch)return
   day=next.day;find('#bizDay').textContent=day;lastAt=Date.now();find('#syncAt').textContent=time(lastAt)+' 更新'
   const sig=JSON.stringify(next.rows)+api.waiting()+api.approvals()
   if(!force&&sig===signature&&!focusOrder)return
   signature=sig;rows=next.rows.filter(r=>r.id||r.bill?.ff)
   if(focusOrder){const hit=rows.find(r=>r.order_id===focusOrder);if(hit){chosen=hit.key;focusOrder='';form=null;kind=hit.phase==='ended'&&!hit.debt?'closed':'all';query='';find('#findVisit').value=''}}
   if(focusOrder&&!showQR){
    roster();find('.desk').innerHTML='<article><h2>正在同步原单</h2><p>暂未找到此单，请核对挂单或已结账记录后再开新单。</p>'+button('refresh','刷新')+button('check','查看订单记录')+'</article>';return
   }
   if(!form&&!current()&&!showQR){chosen=rows.find(r=>matches(r,kind,query))?.key||'';if(!chosen)makeForm()}
   roster()
   if(!showQR&&(!form||!find('#visitTable')))renderDesk();else match()
   if(find('.shiftMessage.bad')?.textContent.startsWith('读取营业现场失败')&&!loading)report('')
  }catch(err){if(token===epoch){find('#syncAt').textContent='未同步';report('读取营业现场失败，请刷新核对。其他工作区仍可使用。',true)}}
  finally{if(token===epoch)fetching=null;release()}
 }
 async function create(mode){
  if(!form||loading)return
  if(!day||day!==api.day()){await api.sync();await refresh(true);report('营业日已更新，请核对后重新确认。',true);return}
  if(!form.pending&&mode==='pay_later'&&!confirm('确认以挂单方式开组？'))return
  const user=api.actor(),token=epoch
  loading=true;find('.desk').inert=true;report('正在核对订单，请稍候…')
  try{
   const out=await data.start({product:packs().find(p=>p.id===form.id),count:form.n,table:form.table,mode})
   if(user!==api.actor())return
   focusOrder=out.id;form=null
   if(token!==epoch)return
   report(out.mode==='pay_now'?'已开单，正在读取收款资料':'已挂单，未收款')
   await api.sync();if(token!==epoch)return
   await refresh(true)
   if(token===epoch&&out.mode==='pay_now')await api.pay(out.id)
  }catch(err){
   if(token!==epoch)return
   if(form){form.pending=data.pending();drawForm()}
   report(form?api.error(err):'订单已建立，请从挂单核对收款。',true)
  }finally{if(token===epoch){loading=false;find('.desk').inert=false}}
 }
 async function openCode(scan=false){
  const r=current();if(!r||r.phase!=='live'||!r.missing||form||!visible)return
  clearQr();showQR=true
  const area=find('#codeArea');area.innerHTML=`<div class="passHead"><b>${scan?'扫顾客会员码':'顾客扫码绑定'} · ${e(r.table)}</b>${button('done','收起')}</div><div class="codeHost"><p>读取中…</p></div>`
  area.scrollIntoView({block:'nearest'})
  try{await api.code(r.id,find('.codeHost'),scan,()=>{clearQr();renderDesk();refresh(true)})}
  catch(err){if(area.isConnected&&showQR)area.querySelector('.codeHost').textContent=api.error(err)}
 }
 async function payDone(id){
  if(!visible||!id)return
  focusOrder=id;form=null
  await refresh(true)
  const groups=rows.filter(r=>r.order_id===id)
  if(!visible||current()?.order_id!==id||current()?.debt)return
  report('收款已确认 · '+(groups.length>1?'请逐组选择绑定':current().phase==='live'?'可继续为本组绑定':'可查看本单记录'))
  if(groups.length===1)await openCode()
 }
 root.addEventListener('click',async ev=>{
  const b=ev.target.closest('button');if(!b||loading||b.disabled)return
  const {act,visit,pack}=b.dataset
  if(!act&&!visit&&!pack)return
  report('')
  try{
   if(visit){select(visit);return}
   if(pack&&form&&!form.pending){form.id=pack;drawForm();return}
   if(['all','bind','pay','closed'].includes(act)){
    kind=act;query='';find('#findVisit').value='';roster()
    const first=rows.find(r=>matches(r,kind,query))
    if(first&&!form&&(!current()||!matches(current(),kind,query))){clearQr();chosen=first.key;renderDesk()}
    return
   }
   if(act==='check'){api.go('unpaid');return}
   if(act==='forget'&&form?.pending){
    if(confirm('已在挂单和已结账中核对过原单？解除锁定只清除本机重试记录，不会取消原订单。')){data.forget(form.pending);makeForm();drawForm()}
    return
   }
   if(act==='new'){
    if(!api.cashier()){api.full();return}
    clearQr();focusOrder='';makeForm();if(form){roster();drawForm();jump()}return
   }
   if(act==='refresh'){await refresh(true);return}
   if(act==='simple'){api.go('create');return}
   if(act==='full'){api.full(form?.pending?null:form);return}
   if(act==='archive'){api.go('freeflow');return}
   if(act==='approval'){api.go('approvals');return}
   if(act==='pending'){api.go('pending');return}
   if(form){
    if(act==='now'||act==='later'||act==='retry'){await create(act==='later'?'pay_later':'pay_now');return}
    if(form.pending)return
    if(act.startsWith('qty'))form.n=Number(act.slice(3))
    if(act==='minus'||act==='plus')form.n=Math.max(1,Math.min(20,form.n+(act==='plus'?1:-1)))
    drawForm();return
   }
   const r=current();if(!r)return
   if(act==='details'){api.details(r);return}
   if(act==='record'){api.go(r.debt?'unpaid':'history');return}
   if(act==='done'){clearQr();renderDesk();refresh(true);return}
   if(act==='scan'||act==='qr'){await openCode(act==='scan');return}
   if(showQR){clearQr();renderDesk()}
   b.disabled=true
   if(act==='checkout'){await api.sync();if(visible&&current()?.key===r.key)await api.pay(r.order_id)}
   if(act==='pax')await api.people(r.order_id,r.id)
   if(act==='proxy')await api.proxy(r.id)
  }catch(error){report(api.error(error),true)}finally{if(b.isConnected)b.disabled=false}
 })
 return {start,stop,reset,refresh,payDone,active:()=>visible,focus(id){
  clearQr();focusOrder=id;form=null;if(visible)refresh(true)
 }}
}
