export async function readLocationPolicy(db){
 const {data,error}=await db.rpc('yt_play_location_config');
 if(error)throw Error(error.message);
 if(!data||typeof data.bell_gps_required!=='boolean'||typeof data.freeflow_gps_required!=='boolean')throw Error('location_policy_unavailable');
 return data;
}

export function locationHelpContent(userAgent='',platform='',touchPoints=0,lang='zh',reason=0){
 const ios=/iPad|iPhone|iPod/i.test(userAgent)||(platform==='MacIntel'&&touchPoints>1);
 const android=/Android/i.test(userAgent);
 const embedded=/MicroMessenger|FBAN|FBAV|Instagram|Line\/|; wv\)/i.test(userAgent);
 const en=lang.toLowerCase().startsWith('en');
 const steps=ios?[
  en?'Settings → Privacy & Security → Location Services → On.':'设置 → 隐私与安全性 → 定位服务 → 开启。',
  en?'Select Safari Websites or your browser → While Using the App. Enable Precise Location.':'选择 Safari 网站或当前浏览器 → 使用 App 期间允许，并开启精确位置。',
  en?'Allow location for this website in Safari website settings.':'在 Safari 的网站设置中允许此网站使用位置。'
 ]:android?[
  en?'Settings → Location → Use location → On.':'设置 → 位置 → 开启使用位置信息。',
  en?'Settings → Apps → Chrome or your browser → Permissions → Location → Allow only while using.':'设置 → 应用 → Chrome 或当前浏览器 → 权限 → 位置 → 仅在使用时允许。',
  en?'In Chrome, open Site settings → Location and allow this website.':'在 Chrome 的网站设置 → 位置信息中允许此网站。'
 ]:[en?'Enable location in your device settings.':'在设备设置中开启定位。',en?'Allow location for your browser and this website in browser site settings.':'在浏览器的网站设置中允许此网站使用位置。'];
 if(embedded)steps.unshift(en?'Open this page in Safari or Chrome using the app menu.':'通过应用菜单选择在 Safari 或 Chrome 中打开此网页。');
 const message=reason===1?(en?'Location permission was denied or disabled.':'定位权限被拒绝或关闭。'):reason===3?(en?'Getting your location timed out.':'获取位置超时。'):reason===4?(en?'This browser cannot access location here. Open the secure HTTPS page in your browser.':'当前浏览器无法在此获取位置，请使用浏览器打开 HTTPS 正式网页。'):(en?'Your location is currently unavailable.':'暂时无法获取位置。');
 return {title:en?'Enable location':'请开启定位',message,steps,retry:en?'Refresh and retry':'刷新并重试',cancel:en?'Cancel':'取消',busy:en?'Getting location…':'正在获取定位…'};
}

const resumeKey='yt-location-resume-v1';
export function saveLocationResume(value,storage=sessionStorage){
 try{storage.setItem(resumeKey,JSON.stringify({...value,at:Date.now()}));return true;}catch{return false;}
}
export function readLocationResume(storage=sessionStorage){
 try{const value=JSON.parse(storage.getItem(resumeKey)||'null');return value&&Date.now()-value.at>=0&&Date.now()-value.at<600000?value:null;}catch{return null;}
}
export function clearLocationResume(storage=sessionStorage){try{storage.removeItem(resumeKey);}catch{}}
function getPosition(){
 return new Promise((resolve,reject)=>{
  if(typeof navigator==='undefined'||!navigator.geolocation||(typeof window!=='undefined'&&window.isSecureContext===false)){reject({code:4});return;}
  // Some mobile browsers never invoke either callback after returning from Settings.
  const timer=setTimeout(()=>reject({code:3}),20000);
  const done=fn=>value=>{clearTimeout(timer);fn(value);};
  try{navigator.geolocation.getCurrentPosition(done(resolve),done(reject),{enableHighAccuracy:true,timeout:12000,maximumAge:0});}
  catch(error){clearTimeout(timer);reject(error);}
 });
}
function cancelled(){return Object.assign(Error('location_cancelled'),{code:'location_cancelled'});}
let helpFlight=null;
function showLocationHelp(reason,onRefresh){
 if(helpFlight)return helpFlight;
 helpFlight=new Promise((resolve,reject)=>{
  const nav=navigator;
  let content=locationHelpContent(nav.userAgent,nav.platform,nav.maxTouchPoints,document.documentElement.lang||'zh',reason);
  const previous=document.activeElement;
  const dialog=document.createElement('dialog');
  dialog.className='yt-location-help';
  dialog.setAttribute('aria-labelledby','yt-location-help-title');
  const style=document.createElement('style');
  style.textContent=`
   .yt-location-help{box-sizing:border-box;max-width:min(440px,calc(100vw - 32px));width:100%;max-height:calc(100dvh - 40px);overflow:auto;background:#1c3026;color:#f2ead8;border:1px solid #8b805e;border-radius:18px;padding:20px;box-shadow:0 12px 48px #0008;font:inherit}
   .yt-location-help::backdrop{background:#0009}
   .yt-location-help h2{font-size:1.2rem;margin:0 0 10px;color:#e6c98e}
   .yt-location-help p,.yt-location-help li{font-size:.9rem;line-height:1.55}
   .yt-location-help ol{padding-left:22px;margin:12px 0 18px}
   .yt-location-help li+li{margin-top:8px}
   .yt-location-help .yt-location-actions{display:flex;gap:10px;justify-content:flex-end;flex-wrap:wrap}
   .yt-location-help button{border:1px solid #75806a;border-radius:10px;background:transparent;color:inherit;padding:10px 14px;font:inherit;cursor:pointer}
   .yt-location-help button[data-retry]{background:#e6c98e;color:#19261e;border-color:#e6c98e;font-weight:700}
   .yt-location-help[open].yt-location-fallback{position:fixed;inset:0;margin:auto;z-index:2147483647;height:fit-content}
  `;
  const title=document.createElement('h2');title.id='yt-location-help-title';title.textContent=content.title;
  const message=document.createElement('p');message.textContent=content.message;message.setAttribute('role','status');
  const list=document.createElement('ol');
  for(const step of content.steps){const li=document.createElement('li');li.textContent=step;list.append(li);}
  let hint=null;
  if(onRefresh){
   hint=document.createElement('p');hint.textContent=document.documentElement.lang?.startsWith('en')?'Your selections will be kept. After refreshing, confirm again to request location.':'已选内容会保留。刷新后请再次确认以获取定位。';
  }
  const actions=document.createElement('div');actions.className='yt-location-actions';
  const cancel=document.createElement('button');cancel.type='button';cancel.textContent=content.cancel;
  const retry=document.createElement('button');retry.type='button';retry.dataset.retry='';retry.textContent=content.retry;
  actions.append(cancel,retry);dialog.append(style,title,message,list);if(hint)dialog.append(hint);dialog.append(actions);
  let finished=false;
  function finish(position){
   if(finished)return;finished=true;
   if(dialog.open&&typeof dialog.close==='function')dialog.close();
   dialog.remove();window.removeEventListener('pagehide',onCancel);
   if(previous?.isConnected)previous.focus();
   if(position)resolve(position);else reject(cancelled());
  }
  function onCancel(){finish(null);}
  cancel.onclick=onCancel;
  dialog.addEventListener('cancel',e=>{e.preventDefault();onCancel();});
  window.addEventListener('pagehide',onCancel,{once:true});
  retry.onclick=async()=>{
   if(onRefresh){
    try{
     if(onRefresh()===false)throw Error('storage');
     retry.disabled=true;retry.textContent=content.busy;window.location.reload();return;
    }catch{
     message.textContent=document.documentElement.lang?.startsWith('en')?'Unable to save this screen. Please refresh the page manually.':'无法保存当前画面，请手动刷新网页后重试。';
     return;
    }
   }
   retry.disabled=true;retry.textContent=content.busy;
   try{const p=await getPosition();finish(p);}
   catch(e){if(finished)return;content=locationHelpContent(nav.userAgent,nav.platform,nav.maxTouchPoints,document.documentElement.lang||'zh',e?.code);message.textContent=content.message;}
   finally{retry.disabled=false;retry.textContent=content.retry;}
  };
  document.body.append(dialog);
  try{dialog.showModal();}catch{dialog.classList.add('yt-location-fallback');dialog.setAttribute('open','');dialog.setAttribute('role','alertdialog');dialog.setAttribute('aria-modal','true');}
  cancel.focus();
 }).finally(()=>{helpFlight=null;});
 return helpFlight;
}
export async function serviceLocation(required,{onRefresh=null}={}){
 if(required===false)return {lat:null,lng:null};
 let p;
 try{p=await getPosition();}
 catch(e){
  if(typeof document==='undefined'||typeof window==='undefined')throw e;
  p=await showLocationHelp(e?.code,onRefresh);
 }
 return {lat:p.coords.latitude,lng:p.coords.longitude};
}
