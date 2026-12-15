// Domain projections: identity is session_id or order_id, never the printed table number.
export function project({groups=[],bills=[],day}){
 const byId=new Map(bills.map(o=>[o.id,o])),seen=new Set()
 const rows=groups.map(g=>{
  const bill=byId.get(g.order_id);seen.add(g.order_id)
  const missing=Math.max(0,g.capacity-g.members.length)
  return {...g,bill,missing,key:g.id,table:g.table_label||'待填桌号',debt:Number(bill?.balance||0)>0,
   stage:g.phase==='ended'?'已结束':g.phase==='paused'?'已暂停':g.phase==='upcoming'?'待开始':missing?'待绑定':'进行中'}
 })
 for(const b of bills)if(!seen.has(b.id)&&Number(b.balance)>0)rows.push({key:'bill-'+b.id,day,table:b.table_label||'Walk-in',order_no:b.order_no,order_id:b.id,bill:b,debt:true,name:b.ff?'畅饮订单':'单点订单',members:[],events:[],stage:'待收款'})
 const value=r=>r.phase==='ended'&&!r.debt?4:r.phase==='live'&&r.missing?0:r.debt?1:2
 return rows.sort((a,b)=>value(a)-value(b)||a.table.localeCompare(b.table,'zh',{numeric:true})||String(a.order_no).localeCompare(String(b.order_no)))
}
export function summarize(rows){
 const debts=new Map(),live=rows.filter(g=>g.phase==='live')
 for(const r of rows)if(r.debt)debts.set(r.order_id,Number(r.bill.balance))
 return {live:live.length,missing:live.reduce((a,g)=>a+g.missing,0),owed:[...debts.values()].reduce((a,b)=>a+b,0),orders:debts.size,pax:live.reduce((a,g)=>a+Number(g.capacity),0)}
}
export function matches(r,kind,q){
 return (kind==='all'?r.phase!=='ended'||r.debt:kind==='bind'?r.phase==='live'&&r.missing>0:kind==='pay'?r.debt:kind==='closed'?r.phase==='ended':true)
 &&[r.table,r.order_no,r.name,...r.members.map(m=>m.name)].join(' ').toLowerCase().includes(q.trim().toLowerCase())
}
export function shiftData({db,actor,day}){
 const key=()=> 'shift:checkout:'+actor()
 const read=async(name,args)=>{const {data,error}=await db.rpc(name,args);if(error)throw Object.assign(Error(error.message),{code:error.code});return data}
 let busy=false
 function pending(){const raw=v2Session.getItem(key());return raw?JSON.parse(raw):null}
 async function start({product,count,table,mode}){
  if(busy)throw Error('开单处理中')
  const user=actor(),slot=key()
  if(!user)throw Error('请重新登录')
  busy=true
  try{
   let request=pending()
   if(!request){
    if(!product?.active||!product.freeflow_package||!Number.isInteger(count)||count<1||count>20||!day())throw Error('请检查套餐、份数与营业日')
    request={p_request:crypto.randomUUID(),p_draft:crypto.randomUUID(),p_table:table.trim()||null,p_note:null,p_items:[{product_id:product.id,quantity:count}],p_business_day:day(),p_channel:'cashier',p_checkout_mode:mode}
    v2Session.setItem(slot,JSON.stringify(request))
   }
   if(request.p_business_day!==day())throw Error('待核对订单跨营业日，请先在订单记录中检查原单')
   const data=await read('yt_ff_checkout_order',{p_payload:request,p_allow_duplicate_table:false})
   if(!data?.id&&!data?.order_id)throw Error('请先核对开单结果')
   v2Session.removeItem(slot)
   return {id:data.id||data.order_id,mode:request.p_checkout_mode}
  }catch(e){
   if(e.code&&/^[0-9A-Z]{5}$/.test(e.code))v2Session.removeItem(slot)
   throw e
  }finally{busy=false}
 }
 return {pending,start,forget(request){
  if(request&&pending()?.p_request===request.p_request)v2Session.removeItem(key())
 },async load(){const data=await read('yt_v2_service_board',{});if(!Array.isArray(data?.groups)||!Array.isArray(data?.bills))throw Error('无法读取营业数据');return {...data,rows:project(data)}}}
}
