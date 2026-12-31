import {checkKdsOverdue} from './kds-overdue.mjs?v=20261231-kds-overdue-v1';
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
  for(const u of units){
   const name=u.detail?.option||u.detail?.name||target.name;
   card.rows.push({kind:target.kind,name,note:target.note,state:u.state,owner:u.owner,username:u.username,cups:[{kind:target.kind,target:target.target,cup:u.cup}],claimed_at:u.claimed_at});
  }
 }
 const rank={freeflow:0,storebox:1,order:2};return [...cards.values()].sort((a,b)=>rank[a.kind]-rank[b.kind]||(a.kind==='order'?-1:1)*(Date.parse(a.time)-Date.parse(b.time))||a.key.localeCompare(b.key)).map(c=>({...c,rows:c.rows}));
}
export function createMultiKds({db,getActor,isActive,isKdsVisible,isManager,isOwner=()=>false,canAnnounce=()=>false,onOverdue=()=>{},notice,onChanged=async()=>{},onStoreBoxes=async()=>{},onEditOrder=null,onProgress=()=>{}}){
 let data=null,host=null,list=null,busy=false,generation=0,pending=null,signature='',rows=[],timer=null,history=null,reminderPanel=null,reminderDirty=false;
 const reminded=new Map();
 const storageKey=()=>`yt-kds-operation:${getActor()||''}`;
 const rpc=async(action,payload={})=>{const r=await db.rpc('yt_kds_multi',{p_action:action,p_data:payload});if(r.error)throw Object.assign(Error(r.error.message),{code:r.error.code});return r.data;};
 const gate=createRefreshGate(async()=>{if(!isActive())return;const epoch=generation;const next=await rpc('snapshot');if(epoch!==generation||!isActive())return;data=next;mount();updateReminders();const nextSignature=JSON.stringify(data);if(nextSignature!==signature||!list.childElementCount){signature=nextSignature;paint();onProgress();}else paintHeader();});
 function mount(){const board=document.getElementById('kdsBoard');if(!board)return;
  if(!host?.isConnected){host=document.createElement('div');host.className='kds-multi-toolbar';board.before(host);list=document.createElement('div');list.id='multiKdsBoard';list.className='kds-board kds-multi-board';board.after(list);}
  if(!reminderPanel?.isConnected){
   reminderPanel=document.createElement('section');reminderPanel.className='kds-reminder-panel';
   reminderPanel.innerHTML='<div class="kds-overdue-banner" role="status" hidden></div><details class="kds-reminder-settings" hidden><summary>超时提醒设置</summary><form><label>重复提醒间隔（秒）<input name="seconds" type="number" min="30" max="3600" step="1" required></label><small>下单满 5 分钟提醒，未出品时按此间隔重复。</small><button type="submit" class="quiet">保存</button><span role="status"></span></form></details>';
   host.before(reminderPanel);
   const details=reminderPanel.querySelector('details'),form=details.querySelector('form');
   details.hidden=!isOwner();form.elements.seconds.oninput=()=>{reminderDirty=true;};
   form.onsubmit=async e=>{e.preventDefault();if(!isOwner())return;const button=form.querySelector('button'),status=form.querySelector('[role=status]');button.disabled=true;
    try{const seconds=Number(form.elements.seconds.value);await db.rpc('yt_kds_overdue_settings',{p_repeat_seconds:seconds}).then(r=>{if(r.error)throw Error(r.error.message);});
     reminderDirty=false;status.textContent='已保存';await refresh();}
    catch(err){status.textContent='保存失败，请重试。';notice(err.message,true);}finally{button.disabled=false;}
   };
  }
  const historyRoot=document.getElementById('kdsHistoryDetails');if(!data.can_manage){history?.remove();history=null;pending=null;}if(data.can_manage&&historyRoot&&!history?.isConnected){history=document.createElement('details');history.className='kds-claim-history';history.innerHTML='<summary>接单与出品操作记录</summary><form><input type="date" aria-label="接单记录日期"><button type="submit">查看记录</button></form><div data-kds-audit></div>';historyRoot.append(history);history.querySelector('form').onsubmit=e=>{e.preventDefault();loadHistory().catch(e=>notice(e.message,true));};history.ontoggle=()=>{if(history.open)loadHistory().catch(e=>notice(e.message,true));};}
 }
 function updateReminders(){
  if(!reminderPanel||!data)return;
  const settings=reminderPanel.querySelector('details');settings.hidden=!isOwner();
  if(!reminderDirty)settings.querySelector('input').value=String(data.overdue_repeat_seconds||60);
  const result=checkKdsOverdue(data.targets,reminded,Date.now(),data.overdue_repeat_seconds,canAnnounce()&&isKdsVisible()&&!document.hidden);
  const banner=reminderPanel.querySelector('.kds-overdue-banner'),count=result.groups.reduce((n,g)=>n+g.cups,0);
  banner.hidden=!count;
  if(count){const first=result.groups[0];banner.textContent='订单已超时 · '+count+' 杯待出品 · 最久 '+Math.floor(first.wait/60000)+' 分钟 · '+(first.table||'待填桌号')+(first.order?' #'+first.order:'');}
  if(result.due)onOverdue();
 }
 async function loadHistory(){if(!data?.can_manage||!history?.open)return;const day=history.querySelector('input').value||document.getElementById('kdsHistoryDate')?.value;const result=await rpc('history',day?{day}:{});if(!history?.isConnected)return;const names={'kds.claim':'接单','kds.release':'释放','kds.serve':'出品','kds.mode':'切换模式','kds.cancel':'取消'};history.querySelector('[data-kds-audit]').innerHTML=result.map(r=>`<p><b>${esc(r.username)} · ${names[r.action]}</b><small>${esc(new Date(r.created_at).toLocaleString('zh-MY',{timeZone:'Asia/Kuala_Lumpur'}))}</small><span>${r.action==='kds.mode'?(r.metadata.enabled?'开启':'关闭'):`${labels[r.metadata.kind]||''} · ${esc(r.metadata.context?.name||'')} · ${r.metadata.cups?.length||1} 杯 · ${esc(r.metadata.context?.table_label||'')} #${esc(r.metadata.context?.order_no||r.entity_id?.slice(-8)||'')}`}</span></p>`).join('')||'<p>暂无记录。</p>';}
 function restore(){try{pending=JSON.parse(sessionStorage.getItem(storageKey())||'null');}catch{pending=null;}}
 function paintHeader(){if(!host||!data)return;const hint=document.querySelector('.kds-independent-hint');if(hint)hint.textContent=!data.can_manage?'仅查看出品进度':data.enabled?'按杯接单 · 自己高亮 · 其他暗色':'单项或整单确认出品';document.getElementById('kdsBoard')?.classList.toggle('kds-multi-legacy-hidden',data.enabled);list.hidden=!data.enabled;
  host.innerHTML=`<div class="kds-mode-title"><strong>多人接单</strong><span class="kds-mode-state ${data.enabled?'is-on':''}">${data.enabled?'开启':'关闭'}</span></div><div class="kds-mode-tools"><details class="kds-inline-help"><summary aria-label="模式说明">?</summary><p>${data.enabled?'先接单，再出品。自己的杯高亮，其他账号的杯显示为暗色。':'关闭时沿用原来的直接出品操作。开启后按用户名、按杯接单。'}</p></details>${data.can_manage?`<button type="button" data-kds-mode ${busy||pending?'disabled':''}>${data.enabled?'关闭':'开启'}</button>`:''}</div>${pending?'<p class="kds-operation-pending" role="status">上次操作尚待确认。<button type="button" data-kds-retry '+(busy?'disabled':'')+'>确认／重试</button></p>':''}`;
  host.querySelector('[data-kds-mode]')?.addEventListener('click',()=>toggle());host.querySelector('[data-kds-retry]')?.addEventListener('click',()=>run(pending));
 }
 function quantityPicker(index,row){
  const n=row.cups.length;
  if(n===1)return `<input type="hidden" value="1" data-kds-quantity="${index}">`;
  return `<div class="kds-qty-picks" role="group" aria-label="选择杯数">${[1,2,3].filter(v=>v<n).map(v=>`<button type="button" data-kds-quick="${index}" data-quantity="${v}" aria-pressed="${v===1}" ${busy||pending?'disabled':''}>${v}</button>`).join('')}<button type="button" data-kds-quick="${index}" data-quantity="${n}" aria-pressed="false" ${busy||pending?'disabled':''}>全${n}</button><details class="kds-qty-custom"><summary title="自定义杯数" aria-label="自定义杯数">#</summary><label>杯数<input type="number" value="1" min="1" max="${n}" data-kds-quantity="${index}" ${busy||pending?'disabled':''}></label></details></div>`;
 }
 function paint(){if(!host||!data)return;paintHeader();rows=[];
  list.innerHTML=multiKdsGroups(data).map(card=>`<article class="kds-ticket kds-production-card kds-multi-ticket${card.kind==='freeflow'?' ff-kds ff-kds-group':''}">${card.kind==='freeflow'?'<div class="ff-kds-banner"><strong>FREEFLOW</strong><span>按下单批次排队</span></div>':''}<header class="kds-ticket-head"><div class="kds-ticket-main"><span class="kds-source">${card.kind==='freeflow'?`本组 ${card.rows.reduce((n,r)=>n+r.cups.length,0)} 杯待出品`:labels[card.kind]}</span><h3 class="kds-table-number">${esc(card.table||'待填桌号')}</h3><small>#${esc(card.order||'—')} · ${esc(new Date(card.time).toLocaleString('zh-MY',{timeZone:'Asia/Kuala_Lumpur',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hour12:false}))}</small></div><div class="kds-multi-ticket-tools"><span class="kds-state">待出 ${card.rows.reduce((n,r)=>n+r.cups.length,0)} 杯</span>${card.kind==='freeflow'&&data.can_manage?`<button type="button" class="quiet" data-kds-cancel-group="${esc(card.key)}" ${busy||pending?'disabled':''}>取消本组</button>`:''}${data.can_manage&&(card.kind==='order'||card.kind==='storebox')?`<details class="kds-line-more"><summary aria-label="订单操作">⋯</summary><div>${card.kind==='order'?`<button type="button" class="quiet" data-kds-edit="${esc(card.order_id)}">改单／取消申请</button>`:`<button type="button" class="quiet" data-kds-cancel-store="${esc(card.key.slice(card.kind.length+1))}" ${busy||pending?'disabled':''}>取消剩余请求</button>`}</div></details>`:''}</div></header>${card.kind==='freeflow'?'<div class="ff-kds-group-lines">':''}${card.rows.map(row=>{
   const index=rows.push(row)-1,mine=row.state==='claimed'&&row.owner===data.actor,other=row.state==='claimed'&&!mine,canAct=data.can_manage,status=mine?'我已接':other?row.username+' 已接':'待接';
   const cancel=row.kind==='freeflow'&&data.can_manage,secondary=cancel?'cancel':mine?'release':null;
   return `<section class="kds-multi-line ff-kds-group-line ${mine?'is-mine':other?'is-other':'is-unclaimed'}"><div class="ff-kds-line-title"><h4>${esc(row.name)}</h4><strong><b>1 杯</b></strong></div><div class="kds-multi-line-meta"><div class="kds-line-status"><span title="${esc(status)}">${esc(status)}</span>${mine&&cancel?`<details class="kds-line-more"><summary aria-label="更多杯单操作">⋯</summary><div><button type="button" class="quiet" data-kds-op="release" data-kds-row="${index}" ${busy||pending?'disabled':''}>退回 1 杯</button></div></details>`:''}</div>${canAct&&row.cups.length>1?`<details class="kds-multi-count-menu"><summary>杯数 <span data-kds-selected="${index}">1</span> ▾</summary>${quantityPicker(index,row)}</details>`:canAct?quantityPicker(index,row):''}</div>${row.note?`<p class="kds-note">${esc(row.note)}</p>`:''}${canAct?`<div class="kds-multi-line-actions ff-kds-line-actions kds-paired-actions ${secondary?'':'is-single'}"><button type="button" class="${other?'quiet':'main-button'}" data-kds-op="${other?'release':mine?'serve':'claim'}" data-kds-row="${index}" ${busy||pending?'disabled':''}>${other?'释放':mine?'出':'接'} 1 杯</button>${secondary?`<button type="button" class="quiet" data-kds-op="${secondary}" data-kds-row="${index}" ${busy||pending?'disabled':''}>${secondary==='cancel'?'取消':'退回'} 1 杯</button>`:''}</div>`:''}</section>`;

  }).join('')}${card.kind==='freeflow'?'</div>':''}</article>`).join('')||'<div class="empty">目前没有待出品项目。</div>';
  const syncQuantity=index=>{const n=Number(list.querySelector(`[data-kds-quantity="${index}"]`).value),row=rows[index];const selected=list.querySelector(`[data-kds-selected="${index}"]`);if(selected)selected.textContent=n||'—';list.querySelectorAll(`[data-kds-quick="${index}"]`).forEach(b=>b.setAttribute('aria-pressed',String(Number(b.dataset.quantity)===n)));list.querySelectorAll(`[data-kds-row="${index}"]`).forEach(b=>{const label={claim:'接',serve:'出',cancel:'取消',release:row.owner===data.actor?'退回':'释放'}[b.dataset.kdsOp];b.textContent=`${label} ${n||'—'} 杯`;});};
  list.querySelectorAll('[data-kds-quick]').forEach(b=>b.onclick=()=>{if(busy||pending)return;const index=Number(b.dataset.kdsQuick);list.querySelector(`[data-kds-quantity="${index}"]`).value=b.dataset.quantity;syncQuantity(index);});
  list.querySelectorAll('[data-kds-quantity]').forEach(input=>input.oninput=()=>syncQuantity(Number(input.dataset.kdsQuantity)));
  list.querySelectorAll('[data-kds-cancel-group]').forEach(b=>b.onclick=async()=>{
   if(busy||pending||!data?.can_manage)return;
   const card=multiKdsGroups(data).find(g=>g.kind==='freeflow'&&g.key===b.dataset.kdsCancelGroup);
   const count=card?.rows.reduce((n,row)=>n+row.cups.length,0)||0;
   if(!card||!count)return;
   if(!confirm(`确定批量取消本组全部 ${count} 杯待出品？已接单但尚未出品的杯也会一起取消。`))return;
   const reason=await askReason({title:`取消本组全部 ${count} 杯 FreeFlow`,kind:'cancel'});
   if(reason===null)return;
   const grouped=new Map();
   for(const row of card.rows)for(const cup of row.cups){const key=cup.kind+':'+cup.target;if(!grouped.has(key))grouped.set(key,{kind:cup.kind,target:cup.target,cups:[]});grouped.get(key).cups.push(cup.cup);}
   run({action:'cancel',data:{request_id:crypto.randomUUID(),reason,items:[...grouped.values()]}});
  });
  list.querySelectorAll('[data-kds-edit]').forEach(b=>b.onclick=()=>onEditOrder?.(b.dataset.kdsEdit));
  list.querySelectorAll('[data-kds-cancel-store]').forEach(b=>b.onclick=async()=>{if(busy||pending)return;const target=data.targets.find(t=>t.kind==='storebox'&&t.target===b.dataset.kdsCancelStore);if(!target)return;const reason=await askReason({title:'取消存酒箱剩余叫酒',kind:'cancel'});if(reason===null)return;run({action:'cancel',data:{request_id:crypto.randomUUID(),reason,items:[{kind:'storebox',target:target.target,cups:target.units.filter(u=>u.state!=='served').map(u=>u.cup)}]}});});
  list.querySelectorAll('[data-kds-op]').forEach(b=>b.onclick=async()=>{if(busy||pending)return;const index=Number(b.dataset.kdsRow),row=rows[index],n=Number(list.querySelector(`[data-kds-quantity="${index}"]`)?.value);if(!Number.isInteger(n)||n<1||n>row.cups.length)return notice('请选择有效杯数。',true);if(b.dataset.kdsOp==='release'&&row.owner!==data.actor&&!confirm(`释放 ${row.username} 接下的 ${n} 杯，让其他账号重新接单？`))return;
   const items=new Map();for(const c of row.cups.slice(0,n)){const key=c.kind+':'+c.target;if(!items.has(key))items.set(key,{kind:c.kind,target:c.target,cups:[]});items.get(key).cups.push(c.cup);}let reason;if(b.dataset.kdsOp==='cancel'){reason=await askReason({title:`取消 ${n} 杯 FreeFlow`,kind:'cancel'});if(reason===null)return;}run({action:b.dataset.kdsOp,data:{request_id:crypto.randomUUID(),items:[...items.values()],...(reason?{reason}:{})}});
  });
 }
 async function toggle(){if(busy||pending||!data?.can_manage)return;const enabled=!data.enabled;const confirmed=!enabled&&data.active_claims>0;if(confirmed&&!confirm(`还有 ${data.active_claims} 杯已接单。关闭后将释放接单归属，任何账号都能直接确认剩余出品。继续关闭？`))return;await run({action:'mode',data:{request_id:crypto.randomUUID(),enabled,expected_version:data.version,confirmed}});}
 async function run(operation){if(busy||!operation||!isActive()||!data?.can_manage)return;busy=true;pending=operation;const epoch=generation,key=storageKey();try{sessionStorage.setItem(key,JSON.stringify(operation));}catch{busy=false;pending=null;return notice('无法保存操作请求，请允许浏览器存储后重试。',true);}paint();
  try{const result=await rpc(operation.action,operation.data);sessionStorage.removeItem(key);pending=null;if(epoch!==generation)return;notice({claim:'已接单，本账号负责制作。',release:'已释放，其他账号可以接单。',serve:'已确认出品。',mode:'KDS 模式已更新。',cancel:'已取消所选待出品杯。'}[operation.action]);if(result.boxes?.length)await onStoreBoxes(result.boxes);await onChanged();}
  catch(e){if(epoch!==generation)return;if(e.code){sessionStorage.removeItem(key);pending=null;}notice(errors[e.message]||e.message||'操作结果尚待确认，请重试原请求。',true);}
  finally{if(epoch===generation){busy=false;await refresh().catch(()=>{});paint();}}
 }
 function refresh(){return gate.request();}
 function start(){clearInterval(timer);restore();refresh().catch(e=>notice(errors[e.message]||e.message,true));timer=setInterval(()=>{if(isActive()&&isKdsVisible()&&!document.hidden)refresh().catch(()=>{});},5000);}
 function clear(){generation++;gate.clear();clearInterval(timer);timer=null;data=null;pending=null;signature='';busy=false;host?.remove();list?.remove();history?.remove();reminderPanel?.remove();reminderPanel=null;reminderDirty=false;reminded.clear();host=list=history=null;document.getElementById('kdsBoard')?.classList.remove('kds-multi-legacy-hidden');}
 const servedCount=(kind,id)=>data?.targets?.find(t=>t.kind===kind&&t.target===id)?.units?.filter(u=>u.state==='served').length||0;
 return {start,refresh,clear,servedCount};
}
