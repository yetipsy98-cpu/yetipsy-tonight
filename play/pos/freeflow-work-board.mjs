const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const money=v=>'RM'+Number(v||0).toFixed(2);
const clock=v=>v?new Date(v).toLocaleTimeString('en-GB',{timeZone:'Asia/Kuala_Lumpur',hour:'2-digit',minute:'2-digit'}):'—';
export function workCardState(card,now=Date.now()){
 const active=card.status==='active',inTime=active&&Date.parse(card.ends_at)>now;
 const lastCall=active&&!!card.last_call_available&&!card.last_call_used_at;
 const live=inTime||lastCall,ordering=inTime&&Date.parse(card.starts_at)<=now&&!card.last_call_used_at;
 return {live,ordering,lastCall,waiting:inTime&&Date.parse(card.starts_at)>now,canBind:inTime};
}
export function renderWorkBoard(root,data,{state,selectedOrder,onAction}){
 const cashier=!!data.cashier,rows=Array.isArray(data.sessions)?data.sessions:[];
 const live=rows.filter(r=>workCardState(r).live),due=rows.filter(r=>Number(r.balance)>0);
 const action=(name,label,cls='')=>`<button type="button" class="${cls}" data-work-action="${name}">${label}</button>`;
 root.innerHTML=`<section class="ff-role-board">
 <div class="ff-role-head"><div><strong>${live.length}</strong><span>活跃分组</span></div>
 ${cashier?`<div><strong>${new Set(due.map(r=>r.order_id)).size}</strong><span>待收款单</span></div>`:''}</div>
 <div class="ff-work-toolbar ff-role-tools">
 ${cashier?action('new','＋ 点 FreeFlow 套餐','primary')+action('history','历史分组','quiet'):''}
 <label class="ff-group-search"><span class="sr-only">搜索桌号或订单</span><input type="search" data-work-search placeholder="搜索桌号 / 订单" value="${esc(state.query)}"></label></div>
 <div data-work-lastcall></div>
 <div class="ff-role-filters">${[['live','进行中'],['bind','待绑定'],...(cashier?[['due','待收款']]:[])].map(([k,label])=>`<button type="button" data-work-filter="${k}" aria-pressed="${state.filter===k}">${label}</button>`).join('')}</div>
 <div data-work-unbound></div><div class="ff-role-cards"></div></section>`;
 const list=root.querySelector('.ff-role-cards'),search=root.querySelector('[data-work-search]');
 const wire=()=>list.querySelectorAll('[data-work-action]').forEach(b=>b.onclick=()=>onAction(b.dataset.workAction,rows.find(r=>r.id===b.closest('[data-work-id]')?.dataset.workId),b.closest('[data-work-id]')?.querySelector('[data-work-host]'),b));
 function paint(){
  const q=state.query.trim().toLowerCase();
  const visible=rows.filter(r=>{const live=workCardState(r).live;return (state.filter==='due'?cashier&&Number(r.balance)>0:state.filter==='bind'?live&&Number(r.bound_count)<Number(r.capacity):live)&&[r.table_label,r.order_no,r.name].join(' ').toLowerCase().includes(q);});
  list.innerHTML=visible.map(r=>{const st=workCardState(r);return `<article class="ff-role-card ${r.order_id===selectedOrder?'is-selected':''}" data-work-id="${esc(r.id)}">
   <header><div><h3>${esc(r.table_label||'待填桌号')}</h3><small>${esc(r.name)} · #${esc(r.order_no)}</small></div><span class="ff-role-status">${st.waiting?'待开始':st.live?'进行中':'已结束'}</span></header>
   <p>已绑定 <b>${Number(r.bound_count)} / ${Number(r.capacity)}</b> 人 · 待出品 <b>${Number(r.pending_cups)}</b> 杯</p>
   <small>有效至 ${clock(r.ends_at)}</small>
   ${cashier&&Number(r.balance)>0?`<p class="ff-role-due">整单待收 ${money(r.balance)}</p>`:''}
   <div class="ff-role-actions">${st.ordering?action('order','代顾客点酒','primary'):''}
    ${st.lastCall?action('lastcall','Last Call 代点','primary'):''}
    ${st.canBind?action('code','顾客扫码绑定','quiet'):''}
    ${st.canBind?action('scan','扫会员码','quiet'):''}
    ${st.live?action('billing','人数 / 升级','quiet'):''}
    ${cashier&&Number(r.balance)>0?action('payment','处理收款','primary'):''}
    ${cashier?action('table','换桌','quiet')+ (st.live?action('time','调整时间','quiet'):''):''}</div><div data-work-host></div></article>`;}).join('')||'<p class="ff-group-empty">目前没有符合条件的分组。</p>';
  wire();
 }
 search.oninput=()=>{state.query=search.value;paint();};
 root.querySelectorAll('[data-work-filter]').forEach(b=>b.onclick=()=>{state.filter=b.dataset.workFilter;root.querySelectorAll('[data-work-filter]').forEach(x=>x.setAttribute('aria-pressed',String(x===b)));paint();});
 root.querySelectorAll('.ff-role-tools [data-work-action]').forEach(b=>b.onclick=()=>onAction(b.dataset.workAction,null,null,b));
 const unbound=root.querySelector('[data-work-unbound]');
 if(cashier&&data.unbound_orders?.length){
  const details=document.createElement('details');details.innerHTML=`<summary>待绑定菜单 · ${data.unbound_orders.length} 单</summary>`+data.unbound_orders.map((o,i)=>`<button type="button" data-unbound="${i}">#${esc(o.order_no)} · ${esc(o.table_label||'待填桌号')} · ${Number(o.capacity)} 人</button>`).join('');
  unbound.append(details);details.querySelectorAll('[data-unbound]').forEach(b=>b.onclick=()=>onAction('bindOrder',data.unbound_orders[Number(b.dataset.unbound)],null,b));
 }
 paint();
}
