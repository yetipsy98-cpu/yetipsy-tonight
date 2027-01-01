export function lastCallError(error){
 return ({
  freeflow_last_call_used:'本组已使用 Last Call，资格已到期。请勿重复点单。',
  freeflow_last_call_limit:'Last Call 杯数不能超过本组开单人数。',
  freeflow_last_call_unavailable:'本组的 Last Call 尚未开放或已关闭，请刷新分组。',
  freeflow_last_call_day_used:'本营业日已开启过 Last Call，无法再次开启。',
  freeflow_last_call_confirmation:'确认已过期，请重新开启 Last Call。'
 })[error?.message];
}
export function mountLastCallControl(root,data,{rpc,render,guard}){
 const lc=data.last_call;if(!lc)return;
 const host=document.createElement('section');host.className='ff-last-call-control';
 const head=document.createElement('div');head.className='ff-last-call-head';
 const text=document.createElement('div'),title=document.createElement('strong'),hint=document.createElement('small');
 title.textContent='Last Call · 最后一轮';hint.textContent='非限时套餐适用全组 · 限时套餐需选择分组';text.append(title,hint);
 const toggle=document.createElement('button');toggle.type='button';toggle.setAttribute('role','switch');
 toggle.setAttribute('aria-checked',String(lc.enabled));toggle.textContent=lc.enabled?'已开启':lc.used?'今日已使用':'开启';
 toggle.disabled=lc.used&&!lc.enabled;head.append(text,toggle);host.append(head);
 if(lc.enabled){
  const limited=data.sessions.filter(s=>s.last_call_limited&&s.business_day===lc.day&&s.status==='active'&&!s.last_call_used_at);
  if(limited.length){
   const details=document.createElement('details'),summary=document.createElement('summary'),list=document.createElement('div');
   details.open=true;summary.textContent='选择限时套餐分组';list.className='ff-last-call-groups';details.append(summary,list);host.append(details);
   for(const s of limited){
    const label=document.createElement('label'),input=document.createElement('input');input.type='checkbox';
    input.checked=!!s.last_call_granted;input.disabled=input.checked;
    label.append(input,document.createTextNode(' '+(s.table_label||'待填桌号')+' · '+s.name+' · '+Number(s.capacity)+' 人'));list.append(label);
    input.onchange=guard(async()=>{try{await rpc('last_call_grant',{session_id:s.id});await render();}catch(e){input.checked=false;throw e;}});
   }
  }
 }
 root.querySelector('.ff-work-toolbar').after(host);
 toggle.onclick=guard(async()=>{
  if(lc.enabled){
   if(!confirm('关闭 Last Call？关闭后本营业日不能再次开启。'))return;
   await rpc('last_call_disable');
  }else{
   if(!confirm('开启 Last Call？员工可为符合资格的分组代点最后一轮。'))return;
   const challenge=await rpc('last_call_prepare');
   if(!confirm('再次确认开启 Last Call？每组最多按开单人数点杯，成功提交后该组到期。'))return;
   await rpc('last_call_enable',{token:challenge.token});
  }
  await render();
 });
}
