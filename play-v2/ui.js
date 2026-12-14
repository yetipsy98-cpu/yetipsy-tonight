(()=>{
 const focus=document.getElementById('v2focus')
 if(focus){
  focus.onclick=()=>{const on=document.body.classList.toggle('v2focus');focus.textContent=on?'退出专注':'专注模式';focus.setAttribute('aria-pressed',String(on))}
  document.addEventListener('keydown',e=>{if(e.key==='Escape'&&document.body.classList.contains('v2focus'))focus.click()})
  return
 }
 const arrange=()=>{
  const shop=document.getElementById('freeflowCustomer')
  if(!shop)return
  for(const el of shop.querySelectorAll('.ff-menu-name:not([data-v2])')){
   el.dataset.v2='1'
   const m=el.textContent.match(/^([^a-zA-Z]+?)[ ]*([a-zA-Z].*)$/)
   if(m){const en=document.createElement('small');en.textContent=m[2];el.replaceChildren(m[1],en)}
  }
  const waiting=shop.querySelector('#ffViewPending')
  if(waiting&&!waiting.dataset.v2){waiting.dataset.v2='1';waiting.textContent+=/[\u4e00-\u9fff]/.test(waiting.textContent)?' · 你的酒出品后可再点':' · Reorder once served'}
 }
 const root=document.getElementById('sheetBody')
 if(root){new MutationObserver(arrange).observe(root,{childList:true,subtree:true});arrange()}
})();
(()=>{
 const id=k=>document.getElementById(k)
 if(id('v2profile')){
  const update=()=>{id('v2level').textContent=id('profileLevel').textContent;id('v2name').textContent=id('profileName').textContent}
  const obs=new MutationObserver(update)
  for(const k of ['profileLevel','profileName'])obs.observe(id(k),{subtree:true,childList:true,characterData:true})
  update()
  const dest=key=>document.querySelector('.bottom-nav [data-page="'+key+'"]')||id(key)
  id('v2profile').onclick=()=>dest('account')?.click()
  for(const b of document.querySelectorAll('[data-v2dest]')){
   const target=dest(b.dataset.v2dest)
   if(!target){b.hidden=true;continue}
   const check=()=>{b.hidden=target.hidden||target.classList.contains('hide')||target.style.display==='none';b.disabled=target.disabled}
   new MutationObserver(check).observe(target,{attributes:true,attributeFilter:['class','style','hidden','disabled']})
   check();b.onclick=()=>target.click()
  }
  return
 }
 const nav=id('nav'),tasks=id('v2tasks')
 if(!tasks||!nav)return
 const list=[['create','＋ 点单','ORDER'],['freeflow','畅饮','FREEFLOW'],['orders','出品台','KDS'],['bell','服务铃','BELL'],['limited','报表','REPORTS'],['ambassador','发 Pass','PASS']]
 function refresh(){
  tasks.replaceChildren()
  for(const [key,label,en] of list){
   const source=nav.querySelector('[data-tab="'+key+'"]')
   if(!source||source.hidden||source.disabled||source.classList.contains('hidden'))continue
   const b=document.createElement('button'),mark=document.createElement('small')
   b.type='button';b.textContent=label;mark.textContent=en;b.append(mark)
   b.onclick=()=>{if(source.isConnected&&!source.hidden&&!source.disabled)source.click()}
   tasks.append(b)
  }
 }
 new MutationObserver(refresh).observe(nav,{childList:true});refresh()
})();
