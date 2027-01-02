import {readBindingIntent,saveBindingIntent,clearBindingIntent} from './binding-intent.mjs?v=20261126-binding-continuation-v43';
import {freeflowText,sessionDate,sessionHours,freeflowHistory} from './freeflow-view.mjs?v=20261204-queue-position-v53';
import {readLocationPolicy,serviceLocation,saveLocationResume} from './location-policy.mjs?v=20270101-location-refresh-v2';
import {guestStorageKey,readGuestCredential,ensureGuestCredential,prepareGuestRestore,finishGuestRestore,prepareGuestImport,hasPendingGuestImport,clearGuestDevice} from './freeflow-guest-storage.mjs?v=20261114-cart-append-v19';
import {ffError,freezeFreeflowRequest,freezeFreeflowBatch} from './freeflow-core.mjs?v=20261127-stock-reasons-v46';
import {createFreeflowFeedback} from './freeflow-feedback.mjs?v=20261207-feedback-v2';
const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
export function createCustomerFreeflow({db,getUser,showSheet,sheetHtml,toast,onGuestMode=()=>{},closeSheet=()=>{},onNeedLogin=()=>{},getLocale=()=> 'zh',setLocale=null,onImportLogin=()=>{},onServiceBell=async()=>{}}){
 let guestToken=null,guestGeneration=0,localLanguage=null,repaint=null,chooserPaint=null,lastRows=[],viewMode='order',orderNotice=false;
 const language=()=>String(localLanguage||getLocale()).startsWith('en')?'en':'zh';
 const t=(key,vars)=>freeflowText(language(),key,vars);
 const errorText=e=>ffError(e,language());
 const feedback=createFreeflowFeedback({db,getUser,getCredential:()=>guestToken||(typeof localStorage!=='undefined'?readGuestCredential(localStorage):null),getLocale:language,onSaved:()=>toast(language()==='en'?'Feedback saved. Thank you!':'评价已保存，感谢反馈！')});
 const visitor=name=>language()==='en'?String(name||'Guest').replace(/^访客\s*/,'Guest '):name||t('guest');
 const langButton=()=>`<button type="button" class="ff-language" data-ff-language aria-label="${esc(t('language'))}">${language()==='en'?'中文':'EN'}</button>`;
 function bindLanguage(root){root?.querySelectorAll('[data-ff-language]').forEach(b=>b.onclick=()=>{const next=language()==='en'?'zh':'en';if(setLocale)setLocale(next);else localLanguage=next;syncLanguage();});}
 function syncLanguage(){mount();if(lastRows.length)availability(lastRows);repaint?.();if(document.querySelector('.ff-entry-choice'))chooserPaint?.();}

 const getIdentity=()=>getUser()||(guestToken?{id:'freeflow-guest-'+guestGeneration}:null);
 let timer=null,accessTimer=null,button=null,homeButton=null,epoch=0,accessEpoch=0,accessLoading=false,inflight=false,importing=false;
 let mineRevision=0;
 const mineFlights=new Map();
 const shopVisible=()=>!!document.getElementById('freeflowCustomer')&&!document.getElementById('sheetBackdrop')?.classList.contains('hide');
 function readMine({full=false,activity=false}={}){
  const actor=getIdentity()?.id;if(!actor)return Promise.resolve([]);
  const key=[actor,mineRevision,full?'full':'live',activity?'activity':'read'].join(':');
  if(mineFlights.has(key))return mineFlights.get(key);
  const data={...(full?{}:{live_only:true}),...(activity?{client_info:browserInfo()}:{})};
  const flight=rpc('mine',data).finally(()=>{if(mineFlights.get(key)===flight)mineFlights.delete(key);});
  mineFlights.set(key,flight);return flight;
 }
 function activateGuest(token){if(token!==guestToken){guestGeneration++;accessEpoch++;accessLoading=false;clearInterval(accessTimer);accessTimer=null;}guestToken=token;}
 const importReceiptKey='yt-ff-import-receipt-v1';
 const importReceipt=()=>{try{const value=JSON.parse(sessionStorage.getItem(importReceiptKey)||'null');return value?.userId===getUser()?.id&&Date.now()-value.at<10*86400000?value:null;}catch{return null;}};
 const resetReceipt=()=>{try{sessionStorage.removeItem(importReceiptKey);}catch{}};
 const browserInfo=()=>{const ua=String(globalThis.navigator?.userAgent||'');const browser=/MicroMessenger/i.test(ua)?'微信内置浏览器':/Instagram/i.test(ua)?'Instagram内置浏览器':/FBAN|FBAV/i.test(ua)?'Facebook内置浏览器':/Edg\//i.test(ua)?'Edge':/SamsungBrowser/i.test(ua)?'Samsung Internet':/Firefox\//i.test(ua)?'Firefox':/OPR\//i.test(ua)?'Opera':/Chrome\//i.test(ua)?'Chrome':/Safari\//i.test(ua)?'Safari':'未知浏览器';const os=/Android/i.test(ua)?'Android':/iPhone|iPad|iPod/i.test(ua)?'iOS':/Windows/i.test(ua)?'Windows':/Mac OS X/i.test(ua)?'macOS':/Linux/i.test(ua)?'Linux':'未知系统';return{browser,os,in_app:/MicroMessenger|Instagram|FBAN|FBAV/i.test(ua)};};
 const requestData=(_action,data)=>data;
 async function checkOrderResult(draft){
  if(!draft?.request_id)return null;
  try{const {data,error}=await db.rpc('yt_freeflow_request_status',{p_request_id:draft.request_id,p_credential:guestToken&&!getUser()?guestToken:null});return error?null:data?.found===true?true:null;}catch{return null;}
 }
 const definiteOrderError=e=>!!e?.code&&/^[0-9A-Z]{5}$/.test(e.code)&&!['57014','55P03','40P01','40001'].includes(e.code);
 const uncertainMessage=()=>language()==='en'?'Order not confirmed. Retry the same request or ask staff.':'订单结果尚未确认，请使用原请求重试或联系员工。';
 const guestRPC=async(action,credential,data={})=>{data=requestData(action,data);const r=await db.rpc('yt_freeflow_guest',{p_action:action,p_credential:credential,p_data:data});if(r.error)throw Object.assign(Error(r.error.message),{code:r.error.code});return r.data;};
 const rpc=async(action,data={})=>{data=requestData(action,data);if(guestToken&&!getUser())return guestRPC(action,guestToken,data);const r=await db.rpc('yt_freeflow',{p_action:action,p_data:data});if(r.error)throw Object.assign(Error(r.error.message),{code:r.error.code});return r.data;};
 const endedNotice=s=>s?.status==='expired'&&Number.isFinite(Date.parse(s.ends_at))&&Date.now()<Date.parse(s.ends_at)+30*60*1000;
 const hasAccess=rows=>rows.some(s=>['active','upcoming','paused'].includes(s.status)||endedNotice(s));
 function leaveGuest(){const shop=!!document.getElementById('freeflowCustomer');clear();if(shop)closeSheet();}
 function availability(rows){lastRows=rows;const enabled=!!getIdentity()&&rows.some(s=>s.status==='active'||endedNotice(s));for(const el of [button,homeButton])if(el){el.hidden=!enabled;el.classList.toggle('ready',enabled);}const active=rows.find(s=>['active','upcoming','paused'].includes(s.status))||rows.find(endedNotice)||rows[0];const entry=document.getElementById('guestFreeflowOpen');if(entry){entry.disabled=!enabled;entry.hidden=!enabled;}const name=document.getElementById('guestFreeflowName');if(name)name.textContent=visitor(active?.visitor_name);const status=document.getElementById('guestFreeflowState');if(status)status.textContent=active?t(active.status):t('unavailable');const details=document.getElementById('guestFreeflowSummary');if(details)details.innerHTML=active?'<div><span>'+esc(t('table'))+'</span><strong>'+esc(active.table_label||t('table_unset'))+'</strong></div><div><span>'+esc(t('group_total'))+'</span><strong>'+Number(active.group_cups??active.cups??0)+' '+esc(t('cups'))+'</strong></div><div><span>'+esc(t('group_queue',{waiting:Number(active.group_pending||0),limit:Number(active.group_limit||1)}))+'</span><strong>'+esc(t('group_remaining',{count:Math.max(0,Number(active.group_limit||1)-Number(active.group_pending||0))}))+'</strong></div>':'';const date=document.getElementById('guestFreeflowDate');if(date)date.textContent=active?sessionDate(active.starts_at,language()):'';if(guestToken&&!getUser()&&!hasAccess(rows)){if(viewMode==='history')onGuestMode(false);else leaveGuest();}return enabled;}
 function mount(){
  button=document.getElementById('accountFreeflow');if(!button){button=document.createElement('button');button.type='button';button.id='accountFreeflow';button.hidden=true;button.innerHTML='<span>🍸</span><b>FREEFLOW · 自助点单</b><i>↗</i>';document.querySelector('#accountPage .account-actions')?.prepend(button);}
  homeButton=document.getElementById('homeFreeflow');if(!homeButton){homeButton=document.createElement('button');homeButton.type='button';homeButton.id='homeFreeflow';homeButton.hidden=true;homeButton.className='home-freeflow-entry';homeButton.innerHTML='<span class="shortcut-icon">🍸</span><span><strong>FreeFlow 自助点单</strong><small>FREEFLOW MENU</small></span><span>↗</span>';const anchor=document.querySelector('#homePage .home-game-actions');if(anchor)anchor.insertAdjacentElement('afterend',homeButton);else document.getElementById('homePage')?.prepend(homeButton);}
  let historyButton=document.getElementById('accountFreeflowHistory');if(!historyButton){historyButton=document.createElement('button');historyButton.id='accountFreeflowHistory';historyButton.type='button';button.after(historyButton);}// The account page owns login visibility; history never depends on a current entitlement.
  historyButton.hidden=false;historyButton.classList.remove('hide');historyButton.innerHTML='<span>◷</span><b data-i18n="freeflow_history">'+esc(t('history_entry'))+'</b><i>↗</i>';historyButton.onclick=()=>open('history').catch(e=>toast(errorText(e),true));
  let archiveButton=document.getElementById('guestFreeflowHistory');const authRoot=document.querySelector('#authView .auth-card');if(!archiveButton&&authRoot){archiveButton=document.createElement('button');archiveButton.id='guestFreeflowHistory';archiveButton.type='button';archiveButton.className='button button-outline wide ff-guest-archive';authRoot.append(archiveButton);}if(archiveButton){archiveButton.hidden=!!getUser()||!readGuestCredential(localStorage);archiveButton.textContent=t('guest_history');archiveButton.onclick=async()=>{try{const credential=readGuestCredential(localStorage);if(!credential)throw Error('guest_token_invalid');activateGuest(credential);await open('history');}catch(e){toast(errorText(e),true);}};}
  button.innerHTML='<span>🍸</span><b>FREEFLOW · '+esc(t('order'))+'</b><i>↗</i>';homeButton.querySelector('strong').textContent=t('entry');const guestOpen=document.getElementById('guestFreeflowOpen'),memberLogin=document.getElementById('guestMemberLogin');if(guestOpen)guestOpen.textContent=t('order');if(memberLogin){memberLogin.textContent=t('guest_login_keep');memberLogin.onclick=()=>loginFromGuest().catch(e=>toast(errorText(e),true));}const guestHelp=document.getElementById('guestFreeflowHelp');if(guestHelp)guestHelp.textContent=t('guest_device_hint');const guestHistory=document.getElementById('guestFreeflowHistoryOpen');if(guestHistory){guestHistory.textContent=t('history');guestHistory.onclick=()=>open('history').catch(e=>toast(errorText(e),true));}const guestDate=document.getElementById('guestFreeflowDate');if(guestDate)guestDate.textContent=lastRows[0]?sessionDate(lastRows[0].starts_at,language()):'';
  button.onclick=homeButton.onclick=()=>open().catch(e=>toast(errorText(e),true));const guestButton=document.getElementById('guestFreeflowOpen');if(guestButton)guestButton.onclick=button.onclick;
 }
 async function refreshAccess(){if(guestToken&&!getUser()&&readGuestCredential(localStorage)!==guestToken){clearGuestDevice(localStorage);leaveGuest();return;}mount();const actor=getIdentity()?.id;if(!actor){availability([]);return;}if(accessLoading)return;const version=accessEpoch;accessLoading=true;
  try{const rows=await readMine();if(version!==accessEpoch||getIdentity()?.id!==actor)return;availability(rows||[]);return rows;}catch(error){if(guestToken&&error.message==='guest_token_invalid'){try{localStorage.removeItem(guestStorageKey);}catch{}leaveGuest();return [];}throw error;}finally{if(version===accessEpoch)accessLoading=false;if(version===accessEpoch&&getIdentity()?.id===actor&&!accessTimer)accessTimer=setInterval(()=>{if(!document.hidden&&!shopVisible())refreshAccess().catch(()=>{});},30000);}
 }
 document.addEventListener('visibilitychange',()=>{if(!document.hidden&&getIdentity())refreshAccess().catch(()=>{});});
 async function resumeGuest(){if(getUser())return false;const credential=readGuestCredential(localStorage);if(!credential)return false;try{const rows=await guestRPC('mine',credential);if(!hasAccess(rows||[])){leaveGuest();return false;}activateGuest(credential);mount();availability(rows);onGuestMode(!getUser());await refreshAccess();return !!guestToken;}catch(error){if(error.message==='guest_token_invalid'){try{localStorage.removeItem(guestStorageKey);}catch{}leaveGuest();return false;}throw error;}}
 async function requestBind(token){
  if(getUser()||guestToken)return bind(token);
  const key='yt-ff-entry:'+token;let choice;try{choice=sessionStorage.getItem(key);}catch{}
  if(choice==='guest')return bind(token);
  if(choice==='login')return memberLogin(token);
  showSheet(t('choose'),'FREEFLOW');
  let choosing=false;
  const choose=async mode=>{if(choosing)return;choosing=true;document.querySelectorAll('.ff-entry-choice>.button').forEach(b=>b.disabled=true);const status=document.getElementById('ffEntryStatus');if(status)status.textContent=t('linking');try{sessionStorage.setItem(key,mode);if(mode==='login'){await memberLogin(token);}else await bind(token);}catch(error){choosing=false;document.querySelectorAll('.ff-entry-choice>.button').forEach(b=>b.disabled=false);const status=document.getElementById('ffEntryStatus');if(status)status.textContent=errorText(error);toast(errorText(error),true);}};
  chooserPaint=()=>{const title=document.getElementById('sheetTitle');if(title)title.textContent=t('choose');sheetHtml(`<div class="sheet-content ff-entry-choice"><div class="ff-entry-top"><span class="ff-shop-overline">YETIPSY · FREEFLOW</span>${langButton()}</div><div class="ff-entry-symbol">✳</div><h3>${esc(t('choose_title'))}</h3><p class="ff-entry-explain">${esc(t('entry_intro'))}</p><button type="button" id="ffEntryLogin" class="button button-primary wide"><span><strong>${esc(t('login_register'))}</strong><small>${esc(t('member_choice_hint'))}</small></span><span>↗</span></button><button type="button" id="ffEntryGuest" class="button button-outline wide"><span><strong>${esc(t('visit'))}</strong><small>${esc(t('guest_choice_hint'))}</small></span><span>→</span></button><p id="ffEntryStatus" class="ff-entry-status" role="status"></p></div>`);bindLanguage(document.querySelector('.ff-entry-choice'));document.getElementById('ffEntryLogin').onclick=()=>choose('login');document.getElementById('ffEntryGuest').onclick=()=>choose('guest');};chooserPaint();
 }
 async function memberLogin(token){
  const saved=readBindingIntent(sessionStorage);
  if(saved?.kind==='freeflow'&&saved.token===token&&saved.stage==='reserved'){await closeSheet();return onNeedLogin(token);}
  saveBindingIntent(sessionStorage,{kind:'freeflow',token,stage:'reserving',bindError:null});resetReceipt();
  const credential=ensureGuestCredential(localStorage);
  let result;try{result=await guestRPC('bind',credential,{token});}catch(error){if(['freeflow_full','freeflow_token_expired'].includes(error.message)){saveBindingIntent(sessionStorage,{kind:'freeflow',token,stage:'binding',bindError:error.message});chooserPaint=null;await closeSheet();return onNeedLogin(token);}throw error;}
  saveBindingIntent(sessionStorage,{kind:'freeflow',token,stage:'reserved',memberId:result?.member_id});
  try{const rows=await guestRPC('mine',credential);const linked=rows?.find(r=>r.member_id===result?.member_id);if(linked?.session_id)saveBindingIntent(sessionStorage,{kind:'freeflow',token,sessionId:linked.session_id});}catch{}
  prepareGuestImport(localStorage);chooserPaint=null;await closeSheet();return onNeedLogin(token);
 }
 async function completeMemberLogin(intent){
  if(!getUser())throw Error('not_authenticated');
  if(intent.stage==='reserved'){if(readGuestCredential(localStorage)){prepareGuestImport(localStorage);await importPending({open:false});}else if(importReceipt()?.token!==intent.token)throw Error('guest_token_invalid');}
  const actor=getUser().id;const rows=await rpc('mine');if(getUser()?.id!==actor)throw Error('not_authenticated');if(!rows?.length||!(rows.some(r=>intent.sessionId?r.session_id===intent.sessionId:r.member_id===intent.memberId)||intent.stage==='reserved'&&importReceipt()?.token===intent.token))throw Error('freeflow_member_missing');availability(rows);
  clearBindingIntent(sessionStorage,intent);const u=new URL(location.href);if(u.searchParams.get('freeflow')===intent.token){u.searchParams.delete('freeflow');history.replaceState(null,'',u.href);}
  await open();return true;
 }
 async function completeGuestLogin(){const imported=await importPending({open:false});if(!imported&&!importReceipt())throw Error('guest_token_invalid');await refreshAccess();await open();return true;}
 async function loginFromGuest(){if(inflight||importing)return;prepareGuestImport(localStorage);await closeSheet();clear();await onImportLogin();}
 async function bind(token){chooserPaint=null;let intent=null;
  if(getUser()){intent=saveBindingIntent(sessionStorage,{kind:'freeflow',token,stage:'binding',bindError:null});const result=await rpc('bind',{token});intent=saveBindingIntent(sessionStorage,{...intent,stage:'bound',memberId:result?.member_id,userId:getUser().id});}
  else{resetReceipt();const credential=ensureGuestCredential(localStorage);await guestRPC('bind',credential,{token});activateGuest(credential);onGuestMode(!getUser());}
  const u=new URL(location.href);u.searchParams.delete('freeflow');history.replaceState(null,'',u.href);toast(t('opened'));
  await refreshAccess();if(intent)clearBindingIntent(sessionStorage,intent);await open();
 }
 async function restore(token){const credential=prepareGuestRestore(localStorage,token);await guestRPC('restore',credential,{token});finishGuestRestore(localStorage,credential);activateGuest(credential);onGuestMode(!getUser());await refreshAccess();const u=new URL(location.href);u.searchParams.delete('freeflow_restore');history.replaceState(null,'',u.href);toast(t('restored'));await open();}
 async function open(initialTab='menu',resume=null){
  if(!getIdentity())throw Error('freeflow_member_missing');clearTimeout(timer);mount();chooserPaint=null;
  const view=++epoch;orderNotice=false;viewMode=initialTab==='history'?'history':'order';let tab=initialTab,month='',note='',selected=null,cached=[],signature=null,proxy=false,cart=new Map(),batchRetry=null,cartOpen=false,search='';
  const singleKey='yt-ff-order:'+getIdentity().id;let singleRetry=null;
  try{singleRetry=JSON.parse(sessionStorage.getItem(singleKey)||'null');if(singleRetry?.request_id){selected={member_id:singleRetry.member_id,product_id:singleRetry.product_id};note=singleRetry.note||'';}else singleRetry=null;}catch{}
  const batchKey='yt-ff-batch:'+getIdentity().id;try{batchRetry=JSON.parse(sessionStorage.getItem(batchKey)||'null');if(batchRetry?.items){proxy=true;cartOpen=true;cart=new Map(batchRetry.items.map(i=>[i.product_id,i.quantity]));note=batchRetry.note||'';}}catch{}
  if(singleRetry&&await checkOrderResult(singleRetry)){sessionStorage.removeItem(singleKey);singleRetry=null;selected=null;note='';tab='queue';orderNotice=true;}
  if(batchRetry&&await checkOrderResult(batchRetry)){sessionStorage.removeItem(batchKey);batchRetry=null;proxy=false;cartOpen=false;cart.clear();note='';tab='queue';orderNotice=true;}
  if(resume&&!singleRetry&&!batchRetry&&tab!=='queue'){
   proxy=!!resume.proxy;cart=new Map(Array.isArray(resume.cart)?resume.cart:[]);cartOpen=!!resume.cartOpen;
   selected=resume.selected||null;note=String(resume.note||'');search=String(resume.search||'');
  }
  const saveResume=()=>saveLocationResume({kind:'freeflow',actor:guestToken&&!getUser()?'guest:'+guestToken:getUser()?.id,proxy,cart:[...cart],cartOpen,selected,note,search});
  if(view!==epoch)return;
  showSheet(t(initialTab==='history'?'history':'order'),'FREEFLOW');sheetHtml(`<div class="ff-shop" id="freeflowCustomer"><div class="ff-shop-empty">${esc(t('loading'))}</div></div>`);
  const glass='<svg viewBox="0 0 48 48" fill="none" stroke="currentColor" stroke-width="1.5" aria-hidden="true"><path d="M10 10h28L24 27 10 10Zm14 17v12m-8 0h16M14 15h20M29 6l-8 15"/></svg>';
  function historyView(data){
   const history=freeflowHistory(data,month);
   return `<section class="ff-order-history">${readGuestCredential(localStorage)?`<div class="ff-save-records"><button type="button" id="ffSaveMember">${esc(t('save_member'))}<span>↗</span></button>${!getUser()?`<small>${esc(t('guest_ttl'))}</small>`:''}</div>`:''}<div class="ff-history-overview"><div><strong>${history.cups}</strong><span>${esc(t('total'))}</span></div><div><strong>${history.sessions}</strong><span>${esc(t('sessions'))}</span></div><div><strong>${history.varieties}</strong><span>${esc(t('varieties'))}</span></div></div><div class="ff-history-toolbar"><span>${esc(t('records_count',{count:history.sessions}))}</span><select id="ffHistoryMonth" aria-label="${esc(t('date'))}"><option value="">${esc(t('all_dates'))}</option>${history.months.map(m=>`<option value="${m}" ${month===m?'selected':''}>${esc(sessionDate(m+'-01T00:00:00+08:00',language(),true))}</option>`).join('')}</select></div>${history.groups.map(group=>`<section class="ff-history-day"><h4><time datetime="${esc(group.day)}">${esc(sessionDate(group.sessions[0].starts_at,language()))}</time></h4>${group.sessions.map(s=>`<details class="ff-history-card" ${['active','paused','upcoming'].includes(s.status)?'open':''}><summary><div><span class="ff-history-status" data-status="${esc(s.status)}">${esc(t(s.status))}</span><h4>${esc(s.name)}</h4><small>${esc(sessionHours(s,language()))}${s.table_label?' · '+esc(t('table'))+' '+esc(s.table_label):''}</small></div><span class="ff-history-count"><b>${Number(s.cups||0)}</b> ${esc(t('cups'))}<i aria-hidden="true">⌄</i></span></summary><div class="ff-history-group-count">${esc(t('group_total'))} <b>${Number(s.group_cups??s.cups??0)} ${esc(t('cups'))}</b></div><div class="ff-history-group-count">${esc(t('group_best'))} <b>${Number(s.group_best??s.group_cups??0)} ${esc(t('cups'))}</b></div><details class="ff-customer-group-record"><summary>${esc(t('group_record'))}</summary>${(s.group_drinks||[]).map(d=>`<div><span>${esc(d.name)}</span><b>× ${Number(d.quantity)}</b></div>`).join('')||`<p>${esc(t('no_records'))}</p>`}</details><div class="ff-history-drinks">${(s.drinks||[]).map(d=>`<div class="ff-history-row"><span>${esc(d.name)}${d.note?`<small class="ff-history-note">${esc(d.note)}</small>`:''}</span><b>× ${Number(d.quantity)}</b></div>`).join('')||`<div class="ff-shop-empty">${esc(t('no_records'))}</div>`}</div></details>`).join('')}</section>`).join('')||`<div class="ff-shop-empty">${esc(t('no_records'))}</div>`}</section>`;
  }
  function openProxyHelp(){if(document.querySelector('.ff-proxy-warning-layer'))return;const trigger=document.querySelector('.ff-proxy-help-button');if(!trigger)return;const group=cached.find(s=>['active','upcoming','paused'].includes(s.status))||cached[0],groupLimit=Number(group?.group_limit||1),rect=trigger.getBoundingClientRect(),width=Math.min(300,window.innerWidth-28),left=Math.max(14,Math.min(rect.right-width,window.innerWidth-width-14)),height=235,top=Math.max(14,Math.min(rect.bottom+8,window.innerHeight-height-14));const overlay=document.createElement('div');overlay.className='ff-proxy-warning-layer';overlay.innerHTML=`<section class="ff-proxy-warning" role="alertdialog" aria-labelledby="ffProxyWarningTitle" style="left:${left}px;top:${top}px"><header><span class="ff-proxy-warning-icon" aria-hidden="true">!</span><h3 id="ffProxyWarningTitle">${language()==='en'?'Order for the table':'代整桌点单'}</h3><button type="button" data-proxy-warning-close aria-label="${language()==='en'?'Close':'关闭'}">×</button></header><div class="ff-proxy-capacity-highlight">${language()==='en'?`Group of ${groupLimit} · up to ${groupLimit} drinks total`:`本组 ${groupLimit} 人 · 共享最多 ${groupLimit} 杯`}</div><p>${language()==='en'?'Choose several drinks for the group without assigning them to individual guests.':'可替整组一次选择多杯，不指定哪位顾客。'}</p><p>${language()==='en'?'Drinks count toward the group total, not personal scores.':'只计入本组杯数与记录，不计入个人成绩。'}</p><small>${language()==='en'?'Shares the group limit; served drinks free up space.':'与自己点单共用本组额度，出品后释放额度。'}</small></section>`;document.body.append(overlay);const close=()=>{overlay.remove();trigger.focus();};overlay.querySelector('[data-proxy-warning-close]').onclick=close;overlay.onclick=e=>{if(e.target===overlay)close();};overlay.onkeydown=e=>{if(e.key==='Escape'){e.stopPropagation();close();}};overlay.querySelector('[data-proxy-warning-close]').focus();}
  function paint(data){
   const root=document.getElementById('freeflowCustomer');if(!root||view!==epoch)return;root.classList.toggle('ff-lang-en',language()==='en');
   const scrollNodes=[...root.querySelectorAll('.ff-cart-scroll'),...function*(){for(let p=root.parentElement;p;p=p.parentElement)yield p;}()];
   const scrollState=scrollNodes.map(el=>({el,top:el.scrollTop,left:el.scrollLeft,cart:el.classList.contains('ff-cart-scroll')}));
   const focused=root.contains(document.activeElement)?document.activeElement:null,focusId=focused?.id,focusProduct=focused?.dataset.ffSelect,focusQty=focused?.dataset.ffQty,focusDelta=focused?.dataset.delta,selection=focused&&typeof focused.selectionStart==='number'?[focused.selectionStart,focused.selectionEnd]:null;
   const title=document.getElementById('sheetTitle');if(title)title.textContent=t(tab==='history'?'history':'order');
   const current=data.find(s=>['active','upcoming','paused'].includes(s.status))||data.find(endedNotice)||data[0];
   if(!current){root.innerHTML=`<div class="ff-entry-top"><span>FREEFLOW</span>${langButton()}</div>${readGuestCredential(localStorage)?`<div class="ff-save-records"><button type="button" id="ffSaveMember">${esc(t('save_member'))} ↗</button></div>`:''}<div class="ff-shop-empty">${esc(t('empty'))}</div>`;bindLanguage(root);const save=root.querySelector('#ffSaveMember');if(save)save.onclick=()=>saveToMember().catch(e=>toast(errorText(e),true));return;}
   const ownPending=current.pending_requests|| (current.pending?[current.pending]:[]),queueRows=[...ownPending,...(current.group_orders||[])],busyQueue=queueRows.some(r=>Number(r.ahead_orders||0)>=3),pending=current.pending,orderAccess=data.some(s=>s.status==='active'),limit=Number(current.group_limit||1),waiting=Number(current.group_pending??ownPending.length),remaining=Math.max(0,limit-waiting),total=[...cart.values()].reduce((a,b)=>a+b,0),canOrder=current.status==='active'&&(proxy||!pending)&&remaining>0&&!inflight;
   if(!canOrder||selected?.member_id!==current.member_id||!current.products.some(p=>p.id===selected?.product_id&&!p.sold_out))selected=null;
   if(!orderAccess)tab='history';if(title)title.textContent=t(tab==='history'?'history':'order');viewMode=tab==='history'?'history':'order';
   if(tab!=='menu')cartOpen=false;
   if(batchRetry&&batchRetry.member_id!==current.member_id){batchRetry=null;sessionStorage.removeItem(batchKey);cart.clear();note='';proxy=false;cartOpen=false;}
   const chosen=current.products.find(p=>p.id===selected?.product_id);
   const picked=proxy?[...cart]:chosen?[[chosen.id,1]]:[],count=proxy?total:picked.length,stockBlocked=picked.some(([id])=>current.products.find(p=>p.id===id)?.sold_out);
   const pendingView=`<section class="ff-queue-view"><h3>${esc(t('current'))}</h3>${busyQueue?`<aside class="ff-queue-busy" role="status">${esc(t('busy_queue'))}</aside>`:''}${ownPending.length?`<section class="ff-pending ff-shop-current"><div><strong>${ownPending.map(r=>`<span class="ff-pending-drink"><b>${esc(r.name)}</b><small class="ff-queue-position">${Number(r.ahead_cups||0)>0?esc(t('ahead_cups',{count:Number(r.ahead_cups)})):esc(t('next_up'))}${Number(r.group_total||0)>1?' · '+esc(t('batch_position',{position:Number(r.group_position||1),total:Number(r.group_total)})):''}</small></span>`).join('')} <small>× ${ownPending.length}</small></strong>${(pending?.note||ownPending[0]?.note)?`<p class="ff-pending-note">${esc(pending?.note||ownPending[0]?.note)}</p>`:''}</div><span class="ff-shop-status">${esc(t('pending'))}</span></section>`:`<p class="ff-shop-empty">${esc(t('no_pending'))}</p>`}${current.group_orders?.length?`<section class="ff-group-pending"><b>${esc(t('group_pending_title'))} · ${current.group_orders.length}</b>${current.group_orders.map(r=>`<div class="ff-queue-line"><span>${esc(r.name)}${r.note?`<small>${esc(r.note)}</small>`:''}<small class="ff-queue-position">${Number(r.ahead_cups||0)>0?esc(t('ahead_cups',{count:Number(r.ahead_cups)})):esc(t('next_up'))}${Number(r.group_total||0)>1?' · '+esc(t('batch_position',{position:Number(r.group_position||1),total:Number(r.group_total)})):''}</small></span><span>${esc(t('pending'))}</span></div>`).join('')}</section>`:''}</section>`;
   root.innerHTML=`<div class="ff-shop-content" ${cartOpen?'inert':''}>
    <div class="ff-entry-top ff-shop-tools"><span class="ff-shop-overline">YETIPSY · FREEFLOW</span><div class="ff-shop-actions"><button type="button" class="ff-service-bell-entry" id="ffServiceBell" aria-label="${language()==='en'?'Call staff':'呼叫服务员'}"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M18 8a6 6 0 0 0-12 0c0 7-3 7-3 9h18c0-2-3-2-3-9M10 21h4"/></svg><span>${language()==='en'?'Call staff':'呼叫服务员'}</span></button><button type="button" class="ff-feedback-entry" id="ffFeedbackOpen">${language()==='en'?'Feedback':'评价与反馈'}</button>${langButton()}</div></div>
    ${endedNotice(current)?`<aside class="ff-ended-notice" role="status">本场畅饮已结束，点单入口会保留 30 分钟供您查看记录；如需协助请联系员工。</aside>`:''}
    ${tab==='history'?'':`<header class="ff-shop-summary ff-shop-summary-compact"><div class="ff-shop-heading"><div class="ff-shop-title-line">${current.table_label||current.visitor_name?'<span class="ff-shop-overline">'+(current.table_label?esc(t('table'))+' '+esc(current.table_label):'')+(current.visitor_name?(current.table_label?' · ':'')+esc(visitor(current.visitor_name)):'')+'</span>':''}<h3>${esc(current.name)}</h3></div><span class="ff-shop-state" data-status="${esc(current.status)}">${esc(t(current.status))}</span></div><p class="ff-session-inline">${esc(sessionDate(current.starts_at,language()))} · ${esc(sessionHours(current,language()))}</p></header>`}
    <nav class="ff-shop-tabs" aria-label="FreeFlow">
     <button type="button" data-ff-tab="menu" ${orderAccess?'':'hidden'} class="${tab==='menu'?'active':''}" aria-pressed="${tab==='menu'}">${esc(t('menu'))}</button>
     <button type="button" data-ff-tab="queue" ${orderAccess?'':'hidden'} class="${tab==='queue'?'active':''}" aria-pressed="${tab==='queue'}">${esc(t('pending'))}<span>${waiting} / ${limit} ${esc(t('cups'))}</span></button>
     <button type="button" data-ff-tab="history" class="${tab==='history'?'active':''}" aria-pressed="${tab==='history'}">${esc(t('history'))}</button>
    </nav>
    ${orderNotice&&tab==='queue'&&(ownPending.length||current.group_orders?.length)?`<aside class="ff-made-to-order" role="status"><span class="ff-made-to-order-mark" aria-hidden="true">✦</span><strong>${esc(t('made_to_order_title'))}</strong><span>${esc(t('made_to_order_body'))}</span></aside>`:''}
    ${tab==='menu'?`
     ${pending&&!proxy?`<button type="button" class="ff-order-waiting" id="ffViewPending">${esc(t('pending'))} · ${ownPending.length} ${esc(t('cups'))}</button>`:''}
     <label class="ff-menu-search"><span class="ff-search-label">${esc(t('search_drinks'))}</span><input id="ffDrinkSearch" type="search" placeholder="${esc(t('search_drinks'))}" value="${esc(search)}" autocomplete="off"></label>
     <section class="ff-menu-grid ff-menu-category-grid" aria-label="${esc(t('menu'))}">${current.products.map(p=>{const qty=proxy?(cart.get(p.id)||0):(chosen?.id===p.id?1:0);return `<button type="button" class="ff-menu-item${qty?' selected':''}${p.sold_out?' is-sold-out':''}" data-ff-select="${esc(p.id)}" data-search="${esc(p.name.toLowerCase())}" aria-label="${esc(p.name)}${qty?' · '+qty:''}" aria-pressed="${!!qty}" ${!p.sold_out&&canOrder&&!batchRetry&&!singleRetry&&(!proxy||total<remaining)?'':'disabled'}><span class="ff-menu-art">${glass}</span><span class="ff-menu-name">${esc(p.name)}</span><span class="ff-menu-select" aria-hidden="true">${p.sold_out?(language()==='en'?'Sold out':'缺货'):(qty||'+')}</span></button>`;}).join('')||`<div class="ff-shop-empty">${esc(t('no_drinks'))}</div>`}</section><p class="ff-shop-empty" id="ffSearchEmpty" hidden>${esc(t('no_matches'))}</p>
     <footer class="ff-order-dock ff-cart-dock"><div><span>${esc(t(proxy?'proxy':'self_order'))}</span><strong>${count?esc(t('proxy_selected',{count})):esc(t('none'))}</strong></div><button id="ffCartOpen" type="button" ${count||batchRetry?'':'disabled'}>${esc(t('view_cart'))}<span class="ff-cart-count">${count}</span></button></footer>`:tab==='queue'?pendingView:historyView(data)}
   </div>
   ${tab==='menu'?`<div class="ff-cart-backdrop" ${cartOpen?'':'hidden'}><section class="ff-cart-drawer" role="dialog" aria-modal="true" aria-labelledby="ffCartTitle"><header><div><span class="ff-shop-overline">${esc(t(proxy?'proxy':'self_order'))}</span><h3 id="ffCartTitle">${esc(t('cart'))}<small>${esc(t('proxy_selected',{count}))}</small></h3></div><button type="button" id="ffCartClose" aria-label="${esc(t('close_cart'))}">✕</button></header><div class="ff-cart-scroll"><div class="ff-cart-queue"><strong>${esc(t('group_queue',{waiting,limit}))}</strong><span>${esc(t('group_remaining',{count:remaining}))}</span></div>${proxy?`<div class="ff-cart-mode-note"><strong>${esc(t('proxy'))}</strong><p>${esc(t('proxy_order_help'))}</p><small>${esc(t('shared_limit_help'))}</small></div>`:''}<section class="ff-proxy-cart">${picked.map(([id,quantity])=>`<div><strong>${esc(current.products.find(p=>p.id===id)?.name||'Drink')}${current.products.find(p=>p.id===id)?.sold_out?' · '+(language()==='en'?'Sold out':'缺货'):''}</strong><span><button type="button" data-ff-qty="${esc(id)}" data-delta="-1" aria-label="${esc(t('remove_drink'))}" ${batchRetry||singleRetry||inflight?'disabled':''}>−</button><b>${quantity}</b><button type="button" data-ff-qty="${esc(id)}" data-delta="1" aria-label="${esc(t('add_drink'))}" ${!proxy||batchRetry||inflight||total>=remaining||current.products.find(p=>p.id===id)?.sold_out?'disabled':''}>＋</button></span></div>`).join('')}</section>${count?'':`<p class="ff-cart-empty">${esc(t('cart_empty'))}</p>`}${stockBlocked?`<p class="ff-cart-warning" role="status">${language()==='en'?'Remove sold-out drinks before ordering.':'购物车内有缺货酒款，请移除或更换后再点单。'}</p>`:''}${proxy&&total>remaining&&!batchRetry?`<p class="ff-cart-warning" role="status">${esc(t('cart_changed'))}</p>`:''}<label class="ff-note-field"><span>${esc(t('note'))}<small>${esc(t('note_optional'))}</small></span><textarea id="ffOrderNote" rows="2" maxlength="160" placeholder="${esc(language()==='en'?'Fixed recipes. We’ll do our best with special requests.':'配方固定，您的特别要求我们会尽力满足。')}" ${canOrder&&!batchRetry?'':'disabled'}>${esc(note)}</textarea></label>${count&&!batchRetry?`<button type="button" class="ff-cart-clear" id="ffCartClear">${esc(t('clear_cart'))}</button>`:''}</div><footer class="ff-cart-checkout"><div><span>${esc(t('proxy_selected',{count}))}</span><small>${esc(t('group_remaining',{count:remaining}))}</small></div><button id="ffConfirm" type="button" data-ff-member="${esc(current.member_id)}" data-ff-drink="${esc(chosen?.id||'')}" ${batchRetry||!stockBlocked&&count>0&&(!proxy||total<=remaining)&&canOrder?'':'disabled'}>${esc(t(batchRetry?'retry_order':'confirm'))}</button></footer></section></div>`:''}`;
   const sheetHead=document.querySelector('.sheet-head');sheetHead?.querySelector('.ff-proxy-header-actions')?.remove();if(tab==='menu'&&sheetHead){const actions=document.createElement('div');actions.className='ff-proxy-header-actions';actions.innerHTML=`<label class="ff-proxy-header-toggle"><input type="checkbox" id="ffProxy" ${proxy?'checked':''} ${batchRetry||singleRetry||inflight?'disabled':''}><span>${language()==='en'?'Order for table':'代整桌点单'}</span></label><button type="button" class="ff-proxy-help-button" aria-label="${language()==='en'?'About ordering for the table':'代点说明'}">?</button>`;sheetHead.insertBefore(actions,sheetHead.querySelector('.sheet-close'));actions.querySelector('#ffProxy').onchange=e=>{proxy=e.target.checked;selected=null;cart.clear();cartOpen=false;paint(cached);};actions.querySelector('.ff-proxy-help-button').onclick=openProxyHelp;}
   bindLanguage(root);
   root.querySelector('#ffServiceBell')?.addEventListener('click',()=>onServiceBell(current.table_label||'').catch(e=>toast(errorText(e),true)));root.querySelector('#ffFeedbackOpen')?.addEventListener('click',()=>feedback.open().catch(e=>toast(errorText(e),true)));
   root.querySelectorAll('[data-ff-tab]').forEach(b=>b.onclick=()=>{const previous=tab;tab=b.dataset.ffTab;viewMode=tab==='history'?'history':'order';paint(cached);if(previous==='history'||tab==='history')refresh(true).catch(e=>toast(errorText(e),true));});
   root.querySelector('#ffCartOpen')?.addEventListener('click',()=>{cartOpen=true;paint(cached);root.querySelector('#ffCartClose')?.focus();});
   const closeCart=()=>{if(inflight)return;cartOpen=false;paint(cached);root.querySelector('#ffCartOpen')?.focus();};
   root.querySelector('#ffCartClose')?.addEventListener('click',closeCart);const backdrop=root.querySelector('.ff-cart-backdrop');if(backdrop){backdrop.onclick=e=>{if(e.target===backdrop)closeCart();};backdrop.onkeydown=e=>{if(e.key==='Escape'){e.stopPropagation();closeCart();}else if(e.key==='Tab'){const focusable=[...backdrop.querySelectorAll('button:not(:disabled),input:not(:disabled),textarea:not(:disabled)')],first=focusable[0],last=focusable.at(-1);if(e.shiftKey&&document.activeElement===first){e.preventDefault();last?.focus();}else if(!e.shiftKey&&document.activeElement===last){e.preventDefault();first?.focus();}}};}
   root.querySelector('#ffCartClear')?.addEventListener('click',()=>{if(inflight||batchRetry||singleRetry)return;cart.clear();selected=null;note='';paint(cached);root.querySelector('#ffCartClose')?.focus();});
   root.querySelectorAll('[data-ff-qty]').forEach(b=>b.onclick=()=>{if(inflight||batchRetry||singleRetry)return;const id=b.dataset.ffQty,next=(cart.get(id)||0)+Number(b.dataset.delta);if(!proxy){if(Number(b.dataset.delta)<0)selected=null;}else if(next<=0)cart.delete(id);else if(Number(b.dataset.delta)<0||total<remaining&&!current.products.find(p=>p.id===id)?.sold_out)cart.set(id,next);paint(cached);const focus=[...root.querySelectorAll('[data-ff-qty]')].find(x=>x.dataset.ffQty===id&&x.dataset.delta===b.dataset.delta&&!x.disabled);(focus||root.querySelector('#ffCartClose'))?.focus();});
   root.querySelectorAll('[data-ff-select]').forEach(b=>b.onclick=()=>{if(!canOrder||inflight||batchRetry||singleRetry||current.products.find(p=>p.id===b.dataset.ffSelect)?.sold_out)return;if(proxy){if(total<remaining)cart.set(b.dataset.ffSelect,(cart.get(b.dataset.ffSelect)||0)+1);paint(cached);return;}selected=selected?.product_id===b.dataset.ffSelect?null:{member_id:current.member_id,product_id:b.dataset.ffSelect};paint(cached);});
   const noteInput=root.querySelector('#ffOrderNote');if(noteInput){noteInput.readOnly=!!singleRetry;noteInput.oninput=()=>{note=noteInput.value;};}const save=root.querySelector('#ffSaveMember');if(save)save.onclick=()=>saveToMember().catch(e=>toast(errorText(e),true));
   const select=root.querySelector('#ffHistoryMonth');if(select)select.onchange=()=>{month=select.value;paint(cached);};
   const filterMenu=()=>{let visible=0;root.querySelectorAll('[data-ff-select]').forEach(b=>{b.hidden=!b.dataset.search.includes(search.trim().toLowerCase());if(!b.hidden)visible++;});const empty=root.querySelector('#ffSearchEmpty');if(empty)empty.hidden=visible>0;};
   const searchInput=root.querySelector('#ffDrinkSearch');if(searchInput){searchInput.oninput=()=>{search=searchInput.value;filterMenu();};filterMenu();}
   root.querySelector('#ffViewPending')?.addEventListener('click',()=>{tab='queue';paint(cached);});
   for(const item of scrollState){const node=item.cart?root.querySelector('.ff-cart-scroll'):item.el;if(node){node.scrollTop=item.top;node.scrollLeft=item.left;}}
   const restoreFocus=focusId?root.querySelector('#'+focusId):focusProduct?[...root.querySelectorAll('[data-ff-select]')].find(b=>b.dataset.ffSelect===focusProduct):focusQty?[...root.querySelectorAll('[data-ff-qty]')].find(b=>b.dataset.ffQty===focusQty&&b.dataset.delta===focusDelta):null;
   if(restoreFocus&&!restoreFocus.disabled){restoreFocus.focus({preventScroll:true});if(selection&&restoreFocus.setSelectionRange&&restoreFocus.type!=='search')restoreFocus.setSelectionRange(...selection);}
   const confirm=root.querySelector('#ffConfirm');if(confirm&&singleRetry)confirm.textContent=language()==='en'?'Retry original request':'重试原订单';if(confirm)confirm.onclick=()=>{if(proxy&&(batchRetry||!stockBlocked&&canOrder&&total>0&&total<=remaining)){try{const items=[...cart].map(([product_id,quantity])=>({product_id,quantity}));batchOrder(view,batchRetry||freezeFreeflowBatch(sessionStorage,batchKey,current.member_id,items,note),batchKey,async(accepted,uncertain,draft)=>{batchRetry=uncertain?draft:null;if(accepted){note='';cart.clear();cartOpen=false;tab='queue';}await refresh(true);},!!batchRetry,saveResume).catch(e=>toast(errorText(e),true));}catch(e){toast(errorText(e),true);}}else if(selected&&canOrder)order(confirm,view,async(force,accepted,uncertain,draft)=>{singleRetry=uncertain?draft:(sessionStorage.getItem(singleKey)?singleRetry:null);if(accepted){note='';selected=null;cartOpen=false;tab='queue';}await refresh(force);},note,saveResume).catch(e=>toast(errorText(e),true));};
  }
  repaint=()=>{if(!document.getElementById('sheetBackdrop')?.classList.contains('hide'))paint(cached);};
  let refreshFlight=null,refreshSequence=0,failures=0;
  async function refresh(force=false,reportActivity=false){
   const actor=getIdentity()?.id;if(!actor)return;
   if(refreshFlight&&!force&&!reportActivity)return refreshFlight;
   const sequence=++refreshSequence,full=tab==='history';
   const next=(async()=>{
    let data;try{data=await readMine({full,activity:reportActivity});}
    catch(error){if(guestToken&&!getUser()&&error.message==='guest_token_invalid'){clearGuestDevice(localStorage);leaveGuest();}throw error;}
    if(view!==epoch||sequence!==refreshSequence)return;
    if(getIdentity()?.id!==actor||!shopVisible()){clearTimeout(timer);return;}
    availability(data||[]);if(inflight)return;
    cached=data||[];const signatureNext=JSON.stringify(cached);if(!force&&signature===signatureNext)return;
    signature=signatureNext;paint(cached);if(!full&&tab==='history')await refresh(true);
   })();
   refreshFlight=next;
   try{return await next;}finally{if(refreshFlight===next)refreshFlight=null;}
  }
  function scheduleRefresh(delay=tab==='history'?60000:12000){
   clearTimeout(timer);if(view!==epoch)return;
   timer=setTimeout(async()=>{
    if(view!==epoch||!shopVisible())return;
    if(document.hidden){scheduleRefresh(12000);return;}
    try{await refresh();failures=0;}catch{failures++;}
    scheduleRefresh(Math.min(60000,(tab==='history'?60000:12000)*2**Math.min(failures,3)));
   },delay);
  }
  await refresh(true,true);if(view===epoch)scheduleRefresh();

 }
 async function order(b,view,refresh,note='',saveResume=null){
  if(inflight)return;inflight=true;mineRevision++;
  const root=document.getElementById('freeflowCustomer');root?.querySelectorAll('button').forEach(x=>x.disabled=true);
  const key='yt-ff-order:'+getIdentity().id,hadDraft=!!sessionStorage.getItem(key);let accepted=false,uncertain=false,submitted=false,draft;
  try{
   draft=freezeFreeflowRequest(sessionStorage,key,b.dataset.ffMember,b.dataset.ffDrink,undefined,note);b.textContent=t('sending');
   const policy=await readLocationPolicy(db),p=await serviceLocation(policy.freeflow_gps_required,{onRefresh:()=>{if(!saveResume||saveResume()===false)return false;if(!hadDraft)sessionStorage.removeItem(key);return true;}});if(view!==epoch)return;
   submitted=true;await rpc('order',{...draft,lat:p.lat,lng:p.lng});accepted=true;
  }catch(e){
   if(submitted){
    if(await checkOrderResult(draft)){accepted=true;}
    else if(!definiteOrderError(e)){uncertain=true;toast(uncertainMessage(),true);}
    else{sessionStorage.removeItem(key);toast(errorText(e),true);}
   }else{if(!hadDraft)sessionStorage.removeItem(key);if(e?.code==='location_cancelled'){}else if(e.code===1||e.code===2||e.code===3)toast(t('gps_failed'),true);else toast(errorText(e),true);}
  }finally{
   if(accepted){orderNotice=true;sessionStorage.removeItem(key);toast(t('sent'));}
   mineRevision++;inflight=false;
   if(view===epoch){try{await refresh(true,accepted,uncertain,draft);}catch{root?.querySelectorAll('button').forEach(x=>x.disabled=false);toast(t(accepted?'submitted_refresh_failed':'refresh_failed'),true);}}
  }
 }
 async function batchOrder(view,draft,key,refresh,wasUncertain=false,saveResume=null){
  if(inflight)return;inflight=true;mineRevision++;
  document.getElementById('freeflowCustomer')?.querySelectorAll('button,input,textarea').forEach(x=>x.disabled=true);
  let accepted=false,uncertain=false,submitted=false;
  try{
   const policy=await readLocationPolicy(db),p=await serviceLocation(policy.freeflow_gps_required,{onRefresh:()=>{if(!saveResume||saveResume()===false)return false;if(!wasUncertain)sessionStorage.removeItem(key);return true;}});if(view!==epoch)return;
   submitted=true;await rpc('order',{...draft,lat:p.lat,lng:p.lng});accepted=true;
  }catch(e){
   if(submitted){
    if(await checkOrderResult(draft)){accepted=true;}
    else if(!definiteOrderError(e)){uncertain=true;toast(uncertainMessage(),true);}
    else{sessionStorage.removeItem(key);toast(errorText(e),true);}
   }else if(e?.code==='location_cancelled'){uncertain=wasUncertain;if(!wasUncertain)sessionStorage.removeItem(key);}
   else{uncertain=true;toast(errorText(e),true);}
  }finally{
   if(accepted){orderNotice=true;sessionStorage.removeItem(key);toast(t('sent'));}
   mineRevision++;inflight=false;
   if(view===epoch)try{await refresh(accepted,uncertain,draft);}catch{toast(t(accepted?'submitted_refresh_failed':'refresh_failed'),true);}
  }
 }
 async function saveToMember(){if(inflight)return;prepareGuestImport(localStorage);if(getUser())return importPending();await closeSheet();clear();await onImportLogin();}
 async function importPending(options={}){if(importing||!getUser()||!hasPendingGuestImport(localStorage))return false;importing=true;const save=document.getElementById('ffSaveMember');if(save)save.disabled=true;try{const credential=readGuestCredential(localStorage);const {error}=await db.rpc('yt_freeflow_import_guest',{p_credential:credential});if(error)throw Error(error.message);const intent=readBindingIntent(sessionStorage);sessionStorage.setItem(importReceiptKey,JSON.stringify({userId:getUser().id,token:intent?.kind==='freeflow'?intent.token:null,at:Date.now()}));clearGuestDevice(localStorage);clear();await refreshAccess();toast(t('saved_member'));if(options.open!==false)await open('history');return true;}finally{importing=false;if(save?.isConnected)save.disabled=false;}}
 function clear(){repaint=null;chooserPaint=null;guestToken=null;onGuestMode(false);epoch++;accessEpoch++;clearTimeout(timer);clearInterval(accessTimer);accessTimer=null;accessLoading=false;inflight=false;availability([]);}
 return {resumeLocation:async resume=>{const actor=guestToken&&!getUser()?'guest:'+guestToken:getUser()?.id;if(resume.actor!==actor)return false;await open('menu',resume);return true;},formatError:errorText,mount,open,bind,requestBind,completeMemberLogin,completeGuestLogin,loginFromGuest,syncLanguage,importPending,saveToMember,restore,resumeGuest,clear,refreshAccess,hideGuestView:()=>clear()};
}
