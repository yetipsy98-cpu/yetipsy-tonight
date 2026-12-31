// Track each unfinished cup independently. Snapshot refreshes supply the clock input.
export function checkKdsOverdue(targets,previous,now,repeatSeconds,canAnnounce,thresholdMinutes=5){
 const interval=Math.max(30,Math.min(3600,Number(repeatSeconds)||60))*1000;
 const threshold=Math.max(1,Math.min(1440,Number(thresholdMinutes)||5))*60000;
 const current=new Set(),groups=new Map(),dueGroups=new Map();let due=false;
 for(const target of targets||[]){
  const ordered=Date.parse(target.created_at);
  if(!Number.isFinite(ordered)||now-ordered<threshold)continue;
  for(const unit of target.units||[]){
   if(unit.state==='served')continue;
   const key=target.kind+':'+target.target+':'+unit.cup;
   current.add(key);
   const groupKey=target.kind+':'+target.parent;
   if(!groups.has(groupKey))groups.set(groupKey,{table:target.table_label,order:target.order_no,cups:0,wait:now-ordered});
   const group=groups.get(groupKey);group.cups++;group.wait=Math.max(group.wait,now-ordered);
   const last=previous.get(key);
   if(canAnnounce&&(last===undefined||now-last>=interval)){previous.set(key,now);due=true;
    if(!dueGroups.has(groupKey))dueGroups.set(groupKey,{key:groupKey,table:target.table_label,order:target.order_no,wait:now-ordered});}
  }
 }
 for(const key of previous.keys())if(!current.has(key))previous.delete(key);
 return {groups:[...groups.values()].sort((a,b)=>b.wait-a.wait),dueGroups:[...dueGroups.values()].sort((a,b)=>b.wait-a.wait),due};
}

export function kdsOverdueSpeech(groups=[]){
 const tables=[...new Set(groups.map(g=>String(g.table||'').trim()).filter(Boolean))];
 const names=tables.slice(0,3).map(t=>/桌$/.test(t)?t:/^\d+$/.test(t)?t+'号桌':t+'桌');
 return names.length?names.join('，')+'的订单已超时，请尽快出品。':'订单已超时，请尽快出品。';
}
