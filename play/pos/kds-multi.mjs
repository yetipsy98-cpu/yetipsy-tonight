import {readRpc} from './sync-reads.mjs?v=20270102-sync-v1';
import {compareKdsTimes} from './kds-order.mjs?v=20261231-fifo-v1';
import {checkKdsOverdue} from './kds-overdue.mjs?v=20261231-voice-queue-v1';
import {createRefreshGate} from './live-refresh.mjs?v=20261124-live-refresh-v27';
import {askReason} from './reason-picker.mjs?v=20261127-stock-reasons-v46';
const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const labels={order:'现场点单',freeflow:'FREEFLOW',storebox:'存酒箱叫酒'};
const errors={kds_claim_changed:'杯单已被其他账号处理，请按最新状态重新选择。',kds_target_unavailable:'此杯单已完成、取消或更新，请刷新。',kds_mode_disabled:'多人接单模式已关闭，请使用原来的出品按钮。',kds_mode_changed:'模式已被另一位员工更改，请核对最新状态。',kds_active_claims:'还有已接单的杯，请重新确认关闭模式。',kds_item_in_progress:'这项商品正在制作，请先释放接单；已出品的杯不能减少。',kds_claim_required:'请先在多人接单模式接单，再确认本账号负责的杯。',cashier_only:'只有 Cashier／Owner 可以切换模式或释放其他人的杯。'};
export function multiKdsGroups(data){
 const cards=new Map();
 for(const target of data.targets||[]){
  const units=target.units.filter(u=>u.state!=='served');if(!units.length)continue;
  const key=target.kind+':'+target.parent;
  if(!cards.has(key))cards.set(key,{key,kind:target.kind,table:target.table_label,order:target.order_no,time:target.created_at,order_id:target.order_id,rows:[]});
  const card=cards.get(key);
  if(compareKdsTimes(target.created_at,card.time)<0)card.time=target.created_at;
  for(const u of units){
   const name=u.detail?.option||u.detail?.name||target.name;
   card.rows.push({kind:target.kind,name,note:target.note,state:u.state,owner:u.owner,username:u.username,cups:[{kind:target.kind,target:target.target,cup:u.cup}],claimed_at:u.claimed_at});
  }
 }
 return [...cards.values()].sort((a,b)=>compareKdsTimes(a.time,b.time)||a.key.localeCompare(b.key));
}
export function createMultiKds({db,getActor,isActive,isKdsVisible,isManager,isOwner=()=>false,canAnnounce=()=>false,onOverdue=()=>{},notice,onChanged=async()=>{},onStoreBoxes=async()=>{},onEditOrder=null,onProgress=()=>{}}){
 let data=null,host=null,list=null,generation=0,signature='',rows=[],timer=null,refreshTimer=null,history=null,readFlight=null,retryAt=0,readFailures=0,revision=0,modeRefreshRequired=false;
 const operations=new Map(),inFlight=new Set();
 const reminded=new Map();
 const storageKey=()=>`yt-kds-operation:${getActor()||''}`;
 const rpc=async(action,payload={})=>{const r=await (action==='snapshot'?readRpc(db,'yt_kds_multi',{p_action:action,p_data:payload}):db.rpc('yt_kds_multi',{p_action:action,p_data:payload}));if(r.error)throw Object.assign(Error(r.error.message),{code:r.error.code});return r.data;};
 const gate=createRefreshGate(async()=>{if(!isActive())return;const epoch=generation,rev=revision;const next=await rpc('snapshot');if(epoch!==generation||rev!==revision||!isActive())return;modeRefreshRequired=false;data=next;mount();updateReminders();const nextSignature=JSON.stringify(data);if(nextSignature!==signature||!list.childElementCount){signature=nextSignature;paint();onProgress();}else paintHeader();});
 function mount(){const board=document.getElementById('kdsBoard');if(!board)return;
  if(!host?.isConnected){host=document.createElement('div');host.className='kds-multi-toolbar';const controls=document.getElementById('kdsModeControls');if(controls)controls.append(host);else board.before(host);list=document.createElement('div');list.id='multiKdsBoard';list.className='kds-board kds-multi-board';board.after(list);}
  const historyRoot=document.getElementById('kdsHistoryDetails');if(!data.can_manage){history?.remove();history=null;}if(data.can_manage&&historyRoot&&!history?.isConnected){history=document.createElement('details');history.className='kds-claim-history';history.innerHTML='<summary>接单与出品操作记录</summary><form><input type="date" aria-label="接单记录日期"><button type="submit">查看记录</button></form><div data-kds-audit></div>';historyRoot.append(history);history.querySelector('form').onsubmit=e=>{e.preventDefault();loadHistory().catch(e=>notice(e.message,true));};history.ontoggle=()=>{if(history.open)loadHistory().catch(e=>notice(e.message,true));};}
 }
 function updateReminders(){
  if(!data)return;
  const result=checkKdsOverdue(data.targets,reminded,Date.now(),data.overdue_repeat_seconds,canAnnounce(),data.overdue_threshold_minutes);
  if(result.due)onOverdue(result.dueGroups,data.overdue_voice_enabled!==false);
 }
 async function loadHistory(){if(!data?.can_manage||!history?.open)return;const day=history.querySelector('input').value||document.getElementById('kdsHistoryDate')?.value;const result=await rpc('history',day?{day}:{});if(!history?.isConnected)return;const names={'kds.claim':'接单','kds.release':'释放','kds.serve':'出品','kds.mode':'切换模式','kds.cancel':'取消'};history.querySelector('[data-kds-audit]').innerHTML=result.map(r=>`<p><b>${esc(r.username)} · ${names[r.action]}</b><small>${esc(new Date(r.created_at).toLocaleString('zh-MY',{timeZone:'Asia/Kuala_Lumpur'}))}</small><span>${r.action==='kds.mode'?(r.metadata.enabled?'开启':'关闭'):`${labels[r.metadata.kind]||''} · ${esc(r.metadata.context?.name||'')} · ${r.metadata.cups?.length||1} 杯 · ${esc(r.metadata.context?.table_label||'')} #${esc(r.metadata.context?.order_no||r.entity_id?.slice(-8)||'')}`}</span></p>`).join('')||'<p>暂无记录。</p>';}
 function persist(){
  const key=storageKey(),saved=[...operations.values()];
  if(saved.length)sessionStorage.setItem(key,JSON.stringify(saved));else sessionStorage.removeItem(key);
 }
 function restore(){
  try{const saved=JSON.parse(sessionStorage.getItem(storageKey())||'[]');
   for(const op of (Array.isArray(saved)?saved:[saved]))if(op?.data?.request_id)operations.set(op.data.request_id,op);
  }catch{}
 }
 function operationFor(cups=[]){
  return [...operations.values()].find(op=>op.action==='mode'||cups.some(c=>(op.data.items||[]).some(i=>i.kind===c.kind&&i.target===c.target&&i.cups.includes(c.cup))));
 }
 function locked(cups=[]){return !!operationFor(cups);}
 function queueRefresh(){
  if(refreshTimer!==null)return;
  refreshTimer=setTimeout(()=>{refreshTimer=null;refresh().catch(()=>{});},300);
 }
 function anyPending(){return operations.size>0;}
 function groupLocked(card){return locked(card.rows.flatMap(r=>r.cups));}
 function applyConfirmed(op){
  if(!data)return;
  if(op.action==='mode'){data.enabled=op.data.enabled;modeRefreshRequired=true;return;}
  for(const item of op.data.items||[]){
   const target=data.targets?.find(t=>t.kind===item.kind&&t.target===item.target);
   if(!target)continue;
   if(op.action==='cancel'){target.units=target.units.filter(u=>!item.cups.includes(u.cup));continue;}
   for(const u of target.units)if(item.cups.includes(u.cup)){
    if(op.action==='claim'){u.state='claimed';u.owner=data.actor;u.claimed_at=new Date().toISOString();}
    if(op.action==='release'){u.state='pending';u.owner=null;u.username=null;u.claimed_at=null;}
    if(op.action==='serve'){u.state='served';u.owner=data.actor;}
   }
  }
 }
 function paintHeader(){if(!host||!data)return;const hint=document.querySelector('.kds-independent-hint');if(hint)hint.textContent=!data.can_manage?'仅查看出品进度':data.enabled?'按杯接单 · 自己高亮 · 其他暗色':'单项或整单确认出品';document.getElementById('kdsBoard')?.classList.toggle('kds-multi-legacy-hidden',data.enabled);list.hidden=!data.enabled;
  host.innerHTML=`<div class="kds-mode-title"><strong>多人接单</strong>${data.can_manage?'':`<span class="kds-mode-state ${data.enabled?'is-on':''}">${data.enabled?'开启':'关闭'}</span>`}</div><div class="kds-mode-tools"><details class="kds-inline-help"><summary aria-label="模式说明">?</summary><p>${data.enabled?'先接单，再出品。自己的杯高亮，其他账号的杯显示为暗色。':'关闭时沿用原来的直接出品操作。开启后按用户名、按杯接单。'}</p></details>${data.can_manage?`<button type="button" class="kds-mode-switch" role="switch" aria-label="多人接单" aria-checked="${data.enabled}" data-kds-mode ${anyPending()||modeRefreshRequired?'disabled':''}><span class="kds-switch-track" aria-hidden="true"></span><span>${data.enabled?'开启':'关闭'}</span></button>`:''}</div>${[...operations.values()].map(op=>`<p class="kds-operation-pending" role="status">${inFlight.has(op.data.request_id)?'操作中…':'该操作结果待核对'} · ${esc({claim:'接单',serve:'出品',release:'释放',cancel:'取消',mode:'模式'}[op.action])} <button type="button" data-kds-retry="${esc(op.data.request_id)}" ${inFlight.has(op.data.request_id)?'disabled':''}>确认／重试</button></p>`).join('')}`;
  host.querySelector('[data-kds-mode]')?.addEventListener('click',()=>toggle());host.querySelectorAll('[data-kds-retry]').forEach(b=>b.addEventListener('click',()=>run(operations.get(b.dataset.kdsRetry))));
 }
 function quantityPicker(index,row){
  const n=row.cups.length;
  if(n===1)return `<input type="hidden" value="1" data-kds-quantity="${index}">`;
  return `<div class="kds-qty-picks" role="group" aria-label="选择杯数">${[1,2,3].filter(v=>v<n).map(v=>`<button type="button" data-kds-quick="${index}" data-quantity="${v}" aria-pressed="${v===1}" ${locked(row.cups)?'disabled':''}>${v}</button>`).join('')}<button type="button" data-kds-quick="${index}" data-quantity="${n}" aria-pressed="false" ${locked(row.cups)?'disabled':''}>全${n}</button><details class="kds-qty-custom"><summary title="自定义杯数" aria-label="自定义杯数">#</summary><label>杯数<input type="number" value="1" min="1" max="${n}" data-kds-quantity="${index}" ${locked(row.cups)?'disabled':''}></label></details></div>`;
 }
 function paintOperationState(){
  if(!host||!data||!list)return;
  paintHeader();
  const lines=[...list.querySelectorAll('.kds-multi-line')];
  rows.forEach((row,index)=>{
   const line=lines[index];if(!line)return;
   const op=operationFor(row.cups);
   line.querySelectorAll('button,input').forEach(el=>{el.disabled=!!op;});
   if(op){const status=line.querySelector('.kds-line-status>span');if(status)status.textContent=inFlight.has(op.data.request_id)?'操作中…':'结果待核对';}
  });
  list.querySelectorAll('[data-kds-cancel-group]').forEach(b=>{
   const card=multiKdsGroups(data).find(c=>c.key===b.dataset.kdsCancelGroup);b.disabled=!!card&&groupLocked(card);
  });
  list.querySelectorAll('[data-kds-cancel-store]').forEach(b=>{
   const target=data.targets.find(t=>t.kind==='storebox'&&t.target===b.dataset.kdsCancelStore);
   b.disabled=!!target&&locked(target.units.map(u=>({kind:target.kind,target:target.target,cup:u.cup})));
  });
 }
 function paint(){if(!host||!data)return;paintHeader();rows=[];
  list.innerHTML=multiKdsGroups(data).map(card=>`<article data-kds-start="${esc(card.time)}" class="kds-ticket kds-production-card kds-multi-ticket${card.kind==='freeflow'?' ff-kds ff-kds-group':''}">${card.kind==='freeflow'?'<div class="ff-kds-banner"><strong>FREEFLOW</strong><span>按下单批次排队</span></div>':''}<header class="kds-ticket-head"><div class="kds-ticket-main"><span class="kds-source">${card.kind==='freeflow'?`本组 ${card.rows.reduce((n,r)=>n+r.cups.length,0)} 杯待出品`:labels[card.kind]}</span><h3 class="kds-table-number">${esc(card.table||'待填桌号')}</h3><small>#${esc(card.order||'—')} · ${esc(new Date(card.time).toLocaleString('zh-MY',{timeZone:'Asia/Kuala_Lumpur',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hour12:false}))}</small></div><div class="kds-multi-ticket-tools"><span class="kds-state">待出 ${card.rows.reduce((n,r)=>n+r.cups.length,0)} 杯</span>${card.kind==='freeflow'&&data.can_manage?`<button type="button" class="quiet" data-kds-cancel-group="${esc(card.key)}" ${groupLocked(card)?'disabled':''}>取消本组</button>`:''}${data.can_manage&&(card.kind==='order'||card.kind==='storebox')?`<details class="kds-line-more"><summary aria-label="订单操作">⋯</summary><div>${card.kind==='order'?`<button type="button" class="quiet" data-kds-edit="${esc(card.order_id)}">改单／取消申请</button>`:`<button type="button" class="quiet" data-kds-cancel-store="${esc(card.key.slice(card.kind.length+1))}" ${groupLocked(card)?'disabled':''}>取消剩余请求</button>`}</div></details>`:''}</div></header>${card.kind==='freeflow'?'<div class="ff-kds-group-lines">':''}${card.rows.map(row=>{
   const index=rows.push(row)-1,mine=row.state==='claimed'&&row.owner===data.actor,other=row.state==='claimed'&&!mine,canAct=data.can_manage,op=operationFor(row.cups),status=op?(inFlight.has(op.data.request_id)?'操作中…':'结果待核对'):mine?'我已接':other?row.username+' 已接':'待接';
   const cancel=row.kind==='freeflow'&&data.can_manage,secondary=cancel?'cancel':mine?'release':null;
   return `<section class="kds-multi-line ff-kds-group-line ${mine?'is-mine':other?'is-other':'is-unclaimed'}"><div class="ff-kds-line-title"><h4>${esc(row.name)}</h4><strong><b>1 杯</b></strong></div><div class="kds-multi-line-meta"><div class="kds-line-status"><span title="${esc(status)}">${esc(status)}</span>${mine&&cancel?`<details class="kds-line-more"><summary aria-label="更多杯单操作">⋯</summary><div><button type="button" class="quiet" data-kds-op="release" data-kds-row="${index}" ${locked(row.cups)?'disabled':''}>退回 1 杯</button></div></details>`:''}</div>${canAct&&row.cups.length>1?`<details class="kds-multi-count-menu"><summary>杯数 <span data-kds-selected="${index}">1</span> ▾</summary>${quantityPicker(index,row)}</details>`:canAct?quantityPicker(index,row):''}</div>${row.note?`<p class="kds-note">${esc(row.note)}</p>`:''}${canAct?`<div class="kds-multi-line-actions ff-kds-line-actions kds-paired-actions ${secondary?'':'is-single'}"><button type="button" class="${other?'quiet':'main-button'}" data-kds-op="${other?'release':mine?'serve':'claim'}" data-kds-row="${index}" ${locked(row.cups)?'disabled':''}>${other?'释放':mine?'出':'接'} 1 杯</button>${secondary?`<button type="button" class="quiet" data-kds-op="${secondary}" data-kds-row="${index}" ${locked(row.cups)?'disabled':''}>${secondary==='cancel'?'取消':'退回'} 1 杯</button>`:''}</div>`:''}</section>`;

  }).join('')}${card.kind==='freeflow'?'</div>':''}</article>`).join('')||'<div class="empty">目前没有待出品项目。</div>';
  const syncQuantity=index=>{const n=Number(list.querySelector(`[data-kds-quantity="${index}"]`).value),row=rows[index];const selected=list.querySelector(`[data-kds-selected="${index}"]`);if(selected)selected.textContent=n||'—';list.querySelectorAll(`[data-kds-quick="${index}"]`).forEach(b=>b.setAttribute('aria-pressed',String(Number(b.dataset.quantity)===n)));list.querySelectorAll(`[data-kds-row="${index}"]`).forEach(b=>{const label={claim:'接',serve:'出',cancel:'取消',release:row.owner===data.actor?'退回':'释放'}[b.dataset.kdsOp];b.textContent=`${label} ${n||'—'} 杯`;});};
  list.querySelectorAll('[data-kds-quick]').forEach(b=>b.onclick=()=>{const index=Number(b.dataset.kdsQuick);if(locked(rows[index].cups))return;list.querySelector(`[data-kds-quantity="${index}"]`).value=b.dataset.quantity;syncQuantity(index);});
  list.querySelectorAll('[data-kds-quantity]').forEach(input=>input.oninput=()=>syncQuantity(Number(input.dataset.kdsQuantity)));
  list.querySelectorAll('[data-kds-cancel-group]').forEach(b=>b.onclick=async()=>{
   if(!data?.can_manage)return;
   const card=multiKdsGroups(data).find(g=>g.kind==='freeflow'&&g.key===b.dataset.kdsCancelGroup);
   const count=card?.rows.reduce((n,row)=>n+row.cups.length,0)||0;
   if(!card||!count||groupLocked(card))return;
   if(!confirm(`确定批量取消本组全部 ${count} 杯待出品？已接单但尚未出品的杯也会一起取消。`))return;
   const reason=await askReason({title:`取消本组全部 ${count} 杯 FreeFlow`,kind:'cancel'});
   if(reason===null)return;
   const grouped=new Map();
   for(const row of card.rows)for(const cup of row.cups){const key=cup.kind+':'+cup.target;if(!grouped.has(key))grouped.set(key,{kind:cup.kind,target:cup.target,cups:[]});grouped.get(key).cups.push(cup.cup);}
   run({action:'cancel',data:{request_id:crypto.randomUUID(),reason,items:[...grouped.values()]}});
  });
  list.querySelectorAll('[data-kds-edit]').forEach(b=>b.onclick=()=>onEditOrder?.(b.dataset.kdsEdit));
  list.querySelectorAll('[data-kds-cancel-store]').forEach(b=>b.onclick=async()=>{const target=data.targets.find(t=>t.kind==='storebox'&&t.target===b.dataset.kdsCancelStore);if(!target||locked(target.units.map(u=>({kind:target.kind,target:target.target,cup:u.cup}))))return;const reason=await askReason({title:'取消存酒箱剩余叫酒',kind:'cancel'});if(reason===null)return;run({action:'cancel',data:{request_id:crypto.randomUUID(),reason,items:[{kind:'storebox',target:target.target,cups:target.units.filter(u=>u.state!=='served').map(u=>u.cup)}]}});});
  list.querySelectorAll('[data-kds-op]').forEach(b=>b.onclick=async()=>{const index=Number(b.dataset.kdsRow),row=rows[index];if(!row||locked(row.cups))return;const n=Number(list.querySelector(`[data-kds-quantity="${index}"]`)?.value);if(!Number.isInteger(n)||n<1||n>row.cups.length)return notice('请选择有效杯数。',true);if(b.dataset.kdsOp==='release'&&row.owner!==data.actor&&!confirm(`释放 ${row.username} 接下的 ${n} 杯，让其他账号重新接单？`))return;
   const items=new Map();for(const c of row.cups.slice(0,n)){const key=c.kind+':'+c.target;if(!items.has(key))items.set(key,{kind:c.kind,target:c.target,cups:[]});items.get(key).cups.push(c.cup);}let reason;if(b.dataset.kdsOp==='cancel'){reason=await askReason({title:`取消 ${n} 杯 FreeFlow`,kind:'cancel'});if(reason===null)return;}run({action:b.dataset.kdsOp,data:{request_id:crypto.randomUUID(),items:[...items.values()],...(reason?{reason}:{})}});
  });
 }
 async function toggle(){if(anyPending()||modeRefreshRequired||!data?.can_manage)return;const enabled=!data.enabled;const confirmed=!enabled&&data.active_claims>0;if(confirmed&&!confirm(`还有 ${data.active_claims} 杯已接单。关闭后将释放接单归属，任何账号都能直接确认剩余出品。继续关闭？`))return;await run({action:'mode',data:{request_id:crypto.randomUUID(),enabled,expected_version:data.version,confirmed}});}
 async function run(operation){
  if(!operation||!isActive()||!data?.can_manage)return;
  const id=operation.data.request_id,existing=operations.has(id);
  if(inFlight.has(id))return;
  const cups=(operation.data.items||[]).flatMap(i=>i.cups.map(cup=>({...i,cup})));
  if(!existing&&(operation.action==='mode'?anyPending():locked(cups)))return;
  const epoch=generation;
  operations.set(id,operation);
  try{persist();}catch{operations.delete(id);return notice('无法保存操作请求，请允许浏览器存储后重试。',true);}
  inFlight.add(id);paintOperationState();
  try{
   const result=await rpc(operation.action,operation.data);
   if(epoch!==generation)return;
   revision++;applyConfirmed(operation);operations.delete(id);inFlight.delete(id);persist();
   notice({claim:'已接单，本账号负责制作。',release:'已释放，其他账号可以接单。',serve:'已确认出品。',mode:'KDS 模式已更新。',cancel:'已取消所选待出品杯。'}[operation.action]);
   // Refresh secondary views independently of the confirmed operation.
   if(result.boxes?.length)Promise.resolve().then(()=>onStoreBoxes(result.boxes)).catch(e=>console.warn('Store Box refresh:',e));
   if(['serve','cancel','mode'].includes(operation.action))Promise.resolve().then(()=>onChanged()).catch(e=>console.warn('Order refresh:',e));
  }catch(e){
   if(epoch!==generation)return;
   const definite=e.code&&/^[0-9A-Z]{5}$/.test(e.code)&&!['57014','55P03','40P01','40001'].includes(e.code);
   if(definite){operations.delete(id);persist();}
   notice(definite?(errors[e.message]||e.message):'操作结果待核对。请使用原请求确认／重试。',true);
  }finally{
   if(epoch===generation){inFlight.delete(id);paint();queueRefresh();}
  }
 }
 function refresh(force=false){
  if(!force&&Date.now()<retryAt)return Promise.resolve();
  if(readFlight&&!force)return readFlight;
  const epoch=generation;
  const next=gate.request().then(()=>{if(epoch===generation){retryAt=0;readFailures=0;}})
   .catch(error=>{if(epoch===generation){readFailures++;retryAt=Date.now()+Math.min(60000,5000*2**Math.min(readFailures-1,4));}throw error;})
   .finally(()=>{if(readFlight===next)readFlight=null;});
  readFlight=next;return next;
 }
 function start(){clearInterval(timer);restore();refresh().catch(e=>notice(errors[e.message]||e.message,true));}
 function tick(){if(isActive())updateReminders();}
 function clear(){generation++;revision++;readFlight=null;retryAt=0;readFailures=0;gate.clear();clearInterval(timer);clearTimeout(refreshTimer);refreshTimer=null;timer=null;data=null;operations.clear();inFlight.clear();modeRefreshRequired=false;signature='';host?.remove();list?.remove();history?.remove();reminded.clear();host=list=history=null;document.getElementById('kdsBoard')?.classList.remove('kds-multi-legacy-hidden');}
 function isOverdueGroup(key){
  if(!isActive()||!data||data.overdue_voice_enabled===false)return false;
  const threshold=(Number(data.overdue_threshold_minutes)||5)*60000,now=Date.now();
  return (data.targets||[]).some(t=>t.kind+':'+t.parent===key&&Number.isFinite(Date.parse(t.created_at))&&now-Date.parse(t.created_at)>=threshold&&(t.units||[]).some(u=>u.state!=='served'));
 }
 const servedCount=(kind,id)=>data?.targets?.find(t=>t.kind===kind&&t.target===id)?.units?.filter(u=>u.state==='served').length||0;
 const getThreshold=()=>Math.max(1,Math.min(1440,Number(data?.overdue_threshold_minutes)||5));
 return {start,tick,refresh,clear,servedCount,isOverdueGroup,getThreshold};
}
