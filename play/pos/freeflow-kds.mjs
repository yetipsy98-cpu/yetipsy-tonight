// Session identity defines a group; table labels are delivery snapshots, never identities.
export function groupFreeflowQueue(rows){
 const groups=new Map(),ordered=[...rows].sort((a,b)=>(Date.parse(a.kitchen_started_at||a.requested_at)||0)-(Date.parse(b.kitchen_started_at||b.requested_at)||0)||String(a.id).localeCompare(String(b.id)));
 for(const row of ordered){const key=row.kitchen_batch_id?'batch:'+row.session_id+':'+row.kitchen_batch_id:row.session_id?'session:'+row.session_id:row.order_id?'order:'+row.order_id:row.order_no?'number:'+row.order_no:'request:'+row.id;
  if(!groups.has(key))groups.set(key,{key,session_id:row.session_id||null,order_no:row.order_no,requested_at:row.kitchen_started_at||row.requested_at,kitchen_batch_id:row.kitchen_batch_id||null,rows:[],lines:[]});groups.get(key).rows.push(row);
 }
 return [...groups.values()].map(group=>{const lines=group.rows.map(row=>({name:row.name,note:row.note||'',table_label:row.table_label||'',rows:[row],quantity:1,proxy:!!row.proxy,members:[row.member_name||'会员']}));
  return {...group,quantity:group.rows.length,tables:[...new Set(group.rows.map(r=>r.table_label||'待填桌号'))],lines};
 });
}
