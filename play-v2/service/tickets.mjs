// One active native cart. Each parked cart is scoped to this tab and cashier.
// Never manufacture a server order, release a coupon, or resume an ambiguous payment here.
const $=id=>document.getElementById(id)
const el=(tag,label,cls)=>{const x=document.createElement(tag);x.className=cls||'';x.textContent=label;if(tag==='button')x.type='button';return x}
const number=d=>(d.items||[]).reduce((n,p)=>n+Number(p[1]),0)
const used=d=>d&&(d.table?.trim()||d.note?.trim()||d.items?.length||d.pending||d.selection||d.ambassador||d.held)
export function tickets(api){
 const {state}=api,root=$('ticketStrip')
 let serial='',painted='',busy=false
 const slot=()=>api.base()+':parked'
 const load=()=>JSON.parse(v2Session.getItem(slot())||'[]')
 const current=()=>JSON.parse(v2Session.getItem(api.base())||'null')
 function guard(){
  if(!state.identity||state.draftSaving||state.pendingSubmit||state.draftMutating||state.selectedOrderCart||busy)throw Error('请先完成或核对当前交易')
  if(state.draftSelection||state.draftSummary?.holds?.length||state.ambassadorDraft||!$('ambassadorCheckinPanel').classList.contains('hidden'))throw Error('当前有奖励、订制选择或 Pass，请先完成本单或移除后再切换。')
  if(state.draftLoading||!state.draftSummary)throw Error('购物车正在核对，请稍后再切换')
  if($('draftRedeemToken').value.trim()||state.scanStream)throw Error('请先完成扫码或清空输入框')
 }
 function paint(){
  if(!state.identity||!root)return
  try{
   const list=load(),cur=current()
   if(!cur)return
   const signature=JSON.stringify([api.base(),cur,...list])
   if(painted===signature)return
   painted=signature
   const row=$('ticketList'),frag=document.createDocumentFragment()
   for(const [i,d] of [cur,...list].entries()){
    const b=el('button','','ticket')
    b.dataset.ticket=d.draftId
    b.setAttribute('aria-pressed',String(!i))
    const first=state.catalog.find(p=>p.id===d.items?.[0]?.[0])?.name
    const name=d.table?.trim()||(!i?'当前顾客':first||d.note?.trim()||'未填桌号')
    b.title=name;b.append(el('b',name),el('small',(d.pending?'待核对':d.held?'有优惠':number(d)+' 件')+(d.businessDay&&d.businessDay!==state.businessDay?' · '+d.businessDay.slice(5):'')))
    if(i)b.onclick=()=>switchTo(d.draftId)
    else b.onclick=()=>{api.cart();$('tableInput').focus()}
    frag.append(b)
   }
   row.replaceChildren(frag)
   $('newTicket').disabled=!used(cur)
   $('currentTicket').textContent=cur.table?.trim()||'当前账单'
  }catch{$('newTicket').disabled=true}
 }
 function switchTo(id){
  try{
   guard()
   const list=load(),cur=current()
   if(!cur||cur.draftId!==state.draftId||JSON.stringify(cur.items)!==JSON.stringify([...state.cart])||cur.table!==$('tableInput').value||cur.note!==$('orderNote').value)throw Error('未能保存当前内容，请检查浏览器存储')
   if(cur.businessDay&&cur.businessDay!==state.businessDay)throw Error('回填草稿请在本单内处理，不能暂存到下一桌')
   if(cur.held)throw Error('请先核对当前奖励')
   if(!id&&!used(cur))return
   const next=id?list.find(d=>d.draftId===id):{draftId:crypto.randomUUID(),items:[],businessDay:state.businessDay,checkoutMode:'pay_now',direct:api.cashier()}
   if(!next||next.pending||next.ambassador||next.held||next.selection)throw Error('请先核对原单')
   if(next.businessDay&&next.businessDay!==state.businessDay&&!api.cashier())throw Error('已跨营业日，请由收银员核对')
   if(next.items.some(([key])=>!state.catalog.some(p=>p.id===key&&p.active)&&!next.customProducts?.some(p=>p.id===key)))throw Error('该草稿含已下架商品，请先核对商品状态')
   const rest=list.filter(d=>d.draftId!==id&&d.draftId!==cur.draftId)
   if(used(cur))rest.unshift(cur)
   const backup=v2Session.getItem(slot())
   v2Session.setItem(slot(),JSON.stringify(rest))
   try{v2Session.setItem(api.base(),JSON.stringify(next))}
   catch(err){if(backup)v2Session.setItem(slot(),backup);else v2Session.removeItem(slot());throw err}
   api.load(next);paint()
   rowStart()
  }catch(err){api.notice(err.message,true)}
 }
 function rowStart(){$('ticketList').scrollLeft=0}
 function reset(){painted=serial='';$('ticketList').replaceChildren();$('dueList').replaceChildren();$('dueLane').hidden=true}
 function bills(){
  if(!state.identity||!api.cashier())return
  const live=api.unpaid().filter(d=>d.backdate_approval_status!=='cancel_pending'),sig=JSON.stringify(live.map(d=>[d.id,d.table_label,d.payment_status,d.backdate_approval_status,d.balance_rm,d.amount_rm]))
  if(serial===sig)return
  serial=sig
  $('dueLane').hidden=!live.length
  const row=$('dueList');row.replaceChildren()
  for(const d of live){
   const b=el('button','','openBill')
   const tmp=String(d.order_no||'').startsWith('TMP')||d.backdate_approval_status==='rejected'
   b.append(el('b',d.table_label||d.order_no||'Walk-in'),el('span',tmp?(d.backdate_approval_status==='rejected'?'已拒绝 · 修改':'处理临时单'):d.payment_status==='paid'?'处理差额':api.money(d.balance_rm??d.amount_rm)))
   b.title=d.order_no||''
   b.onclick=async()=>{
    if(busy||state.draftSaving||state.draftMutating||state.pendingSubmit||state.selectedOrderCart)return
    busy=true;b.disabled=true
    try{await api.review(d.id)}catch(err){api.notice(err.message,true)}finally{busy=false;b.disabled=false}
   }
   row.append(b)
  }
 }
 $('newTicket').onclick=()=>switchTo(null)
 $('seeAllDue').onclick=api.all
 return {paint,reset,bills}
}
