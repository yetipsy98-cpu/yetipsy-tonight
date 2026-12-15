// Project the current entitlement. Ordering and checking availability stay in customer-freeflow.
export function visitCard(node,s,lang,ended){
 const en=lang==='en',words=(cn,us)=>en?us:cn
 const orders=s.pending_requests?.length?s.pending_requests:s.pending?[s.pending]:[]
 const pending=orders[0], ahead=Number(pending?.ahead_cups)
 const group=Number(s.group_cups??s.cups??0),mine=Number(s.cups??0)
 const left=Math.max(0,Number(s.group_limit||1)-Number(s.group_pending??orders.length))
 const table=s.table_label?(en?'Table '+s.table_label:s.table_label+' 桌'):'FREEFLOW'
 const top=ended?words('本场已结束','Session ended'):pending?pending.name||words('已下单','Order received'):left===0?words('本轮已点满','Group at capacity'):mine?words('可以继续点单','Ready to order'):words('选你的第一杯','Choose your first drink')
 const sub=ended?words('点这里回看本场记录','View your session'):pending?(Number.isFinite(ahead)?ahead>0?words('前面还有 '+ahead+' 杯',ahead+' ahead'):words('即将轮到你','You’re up next'):words('已送到吧台','Sent to the bar')):left?words('本组还可点 '+left+' 杯 · 每人一次一杯',left+' available for the group · One at a time'):words('出品后会自动更新','Updates when served')
 const values={table,plan:s.name||'FreeFlow',title:top,sub,personal:words('我的 '+mine+' 杯','Mine · '+mine),total:words('全组 '+group+' 杯','Group · '+group),action:ended?words('查看记录','History'):pending||!left?words('查看出杯','Track order'):words('打开酒单','Open menu')}
 node.dataset.flow=ended?'history':pending||!left?'queue':'menu'
 for(const key of Object.keys(values)){const el=node.querySelector('[data-live="'+key+'"]');if(el&&el.textContent!==values[key])el.textContent=values[key]}
}
export function clubCard(state,lang,stacks){
 const get=id=>document.getElementById(id),en=lang==='en'
 get('clubName').textContent=state.profile?.display_name||'Yetipsy Member'
 const points=state.loyalty?.points_balance
 get('clubPoints').textContent=points!=null?Number(points).toLocaleString('en-MY')+' P':(en?'Points':'我的积分')
 const ready=stacks.live.reduce((n,x)=>n+x.ready.length,0)
 get('homeWallet').querySelector('small').textContent=ready?(en?ready+' available':ready+' 份现在可用'):'YOUR COLLECTION'
 get('clubRecord').textContent=en?'Drink history':'畅饮记录'
 get('clubStore').textContent=en?'Stored drinks':'存酒箱'
}
