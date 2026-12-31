export function serviceBellSpeech(rows=[]){
 const tables=[...new Set(rows.map(r=>String(r.table||'').trim()).filter(Boolean))];
 const spoken=tables.map(t=>/桌$/.test(t)?t:/^\d+$/.test(t)?t+'号桌':t+'桌').join('，');
 return spoken?spoken+'呼叫服务员':'顾客需要服务';
}
import {askReason} from './reason-picker.mjs?v=20261127-stock-reasons-v46';
import {createRefreshGate} from './live-refresh.mjs?v=20261124-live-refresh-v27';
// Cashier and Owner additions for Play. No direct browser writes to upgrade tables.
export function createPlayWork({db,notice,isOwner,isCashier,isCashierAccount=()=>false,queueVoice=()=>{},pruneVoice=()=>{},playBellSound=()=>{},qrLibrary,getOrders,refreshOrders,onMemberBound}){
 const $=id=>document.getElementById(id);
 const rpc=async(name,args={})=>{const {data,error}=await db.rpc(name,args);if(error)throw error;return data;};
 const esc=value=>String(value??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
 let settings=null,refreshSchedule=null,seen=new Map(),scanner=null,leafletMap=null,leafletCircle=null,staffSettingsLoaded=false,bellEpoch=0,lastAnnouncementAt=0;
 const acknowledging=new Set();
 const elapsed=(start,end=Date.now())=>Math.max(0,Math.floor(((typeof end==='number'?end:Date.parse(end))-Date.parse(start))/1000)||0);
 const duration=seconds=>seconds<60?`${seconds} 秒`:`${Math.floor(seconds/60)} 分${seconds%60?` ${seconds%60} 秒`:''}`;
 const bellTime=value=>{const date=new Date(value);return Number.isNaN(date.getTime())?'—':date.toLocaleString('zh-MY',{year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hour12:false});};
 function mount(){
  if(!$('playBindDialog')){const dialog=document.createElement('div');dialog.id='playBindDialog';dialog.className='play-bind-overlay hidden';document.body.append(dialog);dialog.onclick=e=>{if(e.target===dialog)dialog.classList.add('hidden');};}
  if(!$('tab-bell')){const pane=document.createElement('section');pane.id='tab-bell';pane.className='tab-view hidden';pane.innerHTML=`<article class="card bell-workspace"><header class="bell-header"><div><p class="kicker">SERVICE BELL · 服务看板</p><h2>服务铃</h2><p class="bell-subtitle">顾客呼叫，及时回应。</p></div><div class="bell-header-actions"><span class="bell-audio-badge">Cashier 声音提醒</span><button type="button" class="quiet" id="bellSoundPreview">试听提醒</button><button type="button" class="quiet" id="bellRefresh">刷新呼叫 ↻</button></div></header><div id="bellOverview" class="bell-overview"></div><div class="bell-section-heading"><h3>待处理呼叫 <span id="bellPendingCount">0</span></h3><small>按呼叫时间排列 · 最早优先</small></div><div id="bellQueue" class="bell-board"></div><details class="bell-history"><summary><span>服务记录与响应统计</span><small>展开查看</small></summary><div id="bellHistory"></div></details></article>`;
   ($('tab-orders')?.parentElement||$('dashboard')).append(pane);
   if($('bellSoundPreview'))$('bellSoundPreview').onclick=()=>{lastAnnouncementAt=0;announce([{table:'8'}]);};
   $('bellRefresh').onclick=async()=>{const button=$('bellRefresh');button.disabled=true;try{await poll();}finally{button.disabled=false;}};
   $('bellHistory')?.closest('details')?.addEventListener('toggle',event=>{if(event.currentTarget.open)poll();});
  }
  $('bellSoundPreview')?.classList.toggle('hidden',!isCashierAccount());
  if(!$('serviceBellBanner')){const banner=document.createElement('aside');banner.id='serviceBellBanner';banner.className='service-bell-banner hidden';banner.setAttribute('role','status');banner.setAttribute('aria-live','polite');banner.innerHTML='<span class="service-bell-banner-icon" aria-hidden="true">!</span><div class="service-bell-banner-copy"><strong>有顾客正在呼叫服务</strong><p id="serviceBellBannerText"></p></div><button type="button" class="quiet" id="serviceBellBannerOpen">处理服务铃 →</button>';document.querySelector('#dashboard .intro')?.after(banner);$('serviceBellBannerOpen').onclick=()=>document.querySelector('#nav [data-tab="bell"]')?.click();}
  if(isOwner()&&!$('playBellSettingsCard')){
   const service=$('playBellSettingsRoot'),member=$('playInviteSettingsRoot');
   if(service){service.innerHTML=`<article id="playBellSettingsCard" class="card"><p class="kicker">SERVICE BELL</p><h2>服务铃及KDS设置</h2><p class="field-note">服务铃固定开启。设置顾客可呼叫的范围、提醒时间与服务类型；只有 Cashier 端播放语音。</p><label class="check-row"><input id="playBellGpsRequired" type="checkbox">服务铃 · 限场内 GPS</label><label class="check-row"><input id="playFreeflowGpsRequired" type="checkbox">FreeFlow · 限场内 GPS</label><p class="field-note">关闭对应开关后，任何地点都可使用，无需提供定位。两项共用下方场地范围。</p><div id="playBellMap" class="play-bell-map"></div><div class="pair"><label>纬度<input id="playBellLat" type="number" step="any" min="-90" max="90"></label><label>经度<input id="playBellLng" type="number" step="any" min="-180" max="180"></label></div><div class="pair"><label>半径（30–300 米）<input id="playBellRadius" type="number" min="30" max="300"></label><label>提醒间隔（秒）<input id="playBellRemind" type="number" min="10" max="300"></label><label>确认后完成（秒）<input id="playBellComplete" type="number" min="10" max="3600"></label></div><button id="playSettingsSave" type="button" class="main-button">保存服务铃设置</button><section class="pos-alert-settings"><h3>KDS 超时与语音提醒</h3><form id="posAlertSettingsForm">
    <div class="pair"><label>订单超时门槛（分钟）<input name="threshold_minutes" type="number" min="1" max="1440" required></label><label>重复提醒间隔（秒）<input name="repeat_seconds" type="number" min="30" max="3600" required></label></div>
    <label class="check-row"><input name="kds_voice_enabled" type="checkbox">KDS 超时语音播报</label>
    <label class="check-row"><input name="bell_voice_enabled" type="checkbox">服务铃桌号语音播报</label>
    <p class="field-note">关闭语音后仍会播放提示音。KDS 按每杯下单时间计算，出品或取消后停止。</p>
    <button type="submit" class="quiet" disabled>保存提醒设置</button><span role="status"></span>
   </form></section><h3>服务类型</h3><div id="playBellTypes"></div><button id="playBellAddType" type="button" class="quiet">新增服务类型</button></article><article id="playRefreshScheduleCard" class="card"><p class="kicker">WORKSPACE REFRESH</p><h2>自动刷新时段</h2><p class="field-note">控制工作台的一般自动刷新。Cashier 的服务铃、订单与超时声音提醒会在登录后独立检查，无需打开对应页面。</p><label class="check-row"><input id="playRefreshEnabled" type="checkbox">启用营业时段自动刷新</label><div class="pair"><label>开始时间<input id="playRefreshStart" type="time"></label><label>结束时间<input id="playRefreshEnd" type="time"></label></div><label>刷新间隔<select id="playRefreshInterval"><option value="15">15 秒</option><option value="30">30 秒</option><option value="60">1 分钟</option><option value="120">2 分钟</option><option value="300">5 分钟</option></select></label><button id="playRefreshSave" type="button" class="main-button">保存自动刷新</button></article>`;}
   if(member){member.innerHTML=`<article class="card"><p class="kicker">INVITATION · FIRST PURCHASE</p><h2>邀请码有效消费</h2><p class="field-note">设置被邀请会员首笔消费门槛；留空表示不限。</p><label>首笔最低消费 RM<input id="playMinSpend" type="number" min="0" step="0.01" placeholder="留空不限"></label><button id="playInviteSave" type="button" class="quiet">保存邀请码设置</button></article><article class="card"><h2>待处理的会员奖励</h2><div id="playReferralPending"></div><h3>退款奖励待决定</h3><div id="playRefundPending"></div></article>`;}
   $('playSettingsSave')?.addEventListener('click',saveSettings);$('playRefreshSave')?.addEventListener('click',saveRefreshSchedule);$('playInviteSave')?.addEventListener('click',saveInviteSettings);$('playBellAddType')?.addEventListener('click',()=>editType());
   for(const id of ['playBellLat','playBellLng','playBellRadius'])$(id)?.addEventListener('change',syncMap);
   loadSettings().catch(e=>notice(e.message,true));loadAlertSettings().catch(e=>notice(e.message,true));loadRefreshSchedule().catch(e=>notice(e.message,true));}
 }
 async function loadAlertSettings(){
  const form=$('posAlertSettingsForm');if(!isOwner()||!form)return;
  const status=form.querySelector('[role=status]'),button=form.querySelector('button');
  const fill=data=>{for(const name of ['threshold_minutes','repeat_seconds'])form.elements[name].value=data[name];
   for(const name of ['kds_voice_enabled','bell_voice_enabled'])form.elements[name].checked=data[name]===true;};
  const data=await rpc('yt_pos_alert_settings');fill(data);button.disabled=false;
  form.onsubmit=async e=>{e.preventDefault();if(!isOwner()||button.disabled)return;button.disabled=true;status.textContent='保存中…';
   try{const values={threshold_minutes:Number(form.elements.threshold_minutes.value),repeat_seconds:Number(form.elements.repeat_seconds.value),
    kds_voice_enabled:form.elements.kds_voice_enabled.checked,bell_voice_enabled:form.elements.bell_voice_enabled.checked};
    fill(await rpc('yt_pos_alert_settings',{p_settings:values}));status.textContent='已保存';notice('服务铃及 KDS 提醒设置已保存');
   }catch(err){status.textContent='保存失败，请重试。';notice(err.message,true);}finally{button.disabled=false;}
  };
 }
 async function loadRefreshSchedule(){if(!isOwner()||!$('playRefreshScheduleCard'))return;refreshSchedule=await rpc('yt_pos_refresh_schedule',{p_data:null});$('playRefreshEnabled').checked=refreshSchedule.enabled===true;$('playRefreshStart').value=refreshSchedule.start_time||'18:30';$('playRefreshEnd').value=refreshSchedule.end_time||'00:30';$('playRefreshInterval').value=String(refreshSchedule.interval_seconds||15);}
 async function saveRefreshSchedule(){try{const data={enabled:$('playRefreshEnabled').checked,start_time:$('playRefreshStart').value,end_time:$('playRefreshEnd').value,interval_seconds:Number($('playRefreshInterval').value)};if(!data.start_time||!data.end_time||data.start_time===data.end_time)throw Error('开始和结束时间必须不同');refreshSchedule=await rpc('yt_pos_refresh_schedule',{p_data:data});window.dispatchEvent(new CustomEvent('yt-pos-refresh-schedule-updated',{detail:refreshSchedule}));notice('自动刷新时段已保存');}catch(e){const message=e?.message==='invalid_refresh_schedule'?'时间格式无效，请检查开始、结束时间和刷新间隔。':e?.message==='owner_only'?'只有 Owner 可以修改此设置。':e.message;notice(message,true);}}
 async function loadSettings(){if(!isOwner()||!$('playBellSettingsRoot'))return;settings=await rpc('yt_play_bell_settings');
  $('playBellGpsRequired').checked=settings.bell_gps_required!==false;$('playFreeflowGpsRequired').checked=settings.freeflow_gps_required!==false;
  $('playBellLat').value=settings.bell_lat??'';$('playBellLng').value=settings.bell_lng??'';
  $('playBellRadius').value=settings.bell_radius_m??100;$('playBellRemind').value=settings.bell_remind_seconds??30;
  $('playBellComplete').value=settings.bell_complete_seconds??60;
  $('playBellTypes').innerHTML=(settings.types||[]).map(t=>`<div class="action-row"><span>${esc(t.label_zh)} / ${esc(t.label_en)} · ${t.enabled?'启用':'关闭'}</span><button type="button" data-bell-type="${esc(t.id)}" class="quiet">编辑</button></div>`).join('');
  $('playBellTypes').onclick=e=>{const b=e.target.closest('[data-bell-type]');if(b)editType(settings.types.find(t=>t.id===b.dataset.bellType));};
  await mapInit();}
 async function loadInviteSettings(){if(!isOwner()||!$('playInviteSettingsRoot'))return;settings=await rpc('yt_play_bell_settings');$('playMinSpend').value=settings.invite_min_spend_rm??'';await loadPending();await loadRefundPending();}
 async function saveInviteSettings(){try{settings=settings||await rpc('yt_play_bell_settings');const value=$('playMinSpend').value.trim();if(value!==''&&(!Number.isFinite(Number(value))||Number(value)<0))throw Error('最低消费金额不正确');const data={invite_min_spend_rm:value===''?null:Number(value)};settings=await rpc('yt_play_bell_settings',{p_data:data});notice('邀请码消费门槛已保存');}catch(e){notice(e.message,true);}}
 async function loadPending(){const rows=await rpc('yt_play_referral_pending');const root=$('playReferralPending');if(!root)return;
  root.innerHTML=rows.length?rows.map(r=>`<div class="action-row"><span>会员 ${esc(r.customer_id)} · 订单 ${esc(r.order_id)} · ${new Date(r.created_at).toLocaleString('zh-MY')}</span><button type="button" class="quiet" data-referral-retry="${esc(r.customer_id)}">重试发放</button></div>`).join(''):'<p class="field-note">没有待处理的邀请奖励。</p>';
  root.onclick=async e=>{const button=e.target.closest('[data-referral-retry]');if(!button)return;button.disabled=true;try{const result=await rpc('yt_play_referral_retry',{p_customer:button.dataset.referralRetry});notice(result.status==='awarded'?'奖励已发放':'仍需人工核查');await loadPending();}catch(error){notice(error.message,true);button.disabled=false;}};}
 async function loadRefundPending(){const rows=await rpc('yt_play_refund_pending');const root=$('playRefundPending');if(!root)return;
  root.innerHTML=rows.length?rows.map(r=>`<div class="action-row"><span>订单 ${esc(r.order_id)} · ${esc(r.status)}</span><button type="button" class="quiet" data-refund-decide="${esc(r.order_id)}">处理奖励</button></div>`).join(''):'<p class="field-note">没有待决定的退款奖励。</p>';
  root.onclick=async e=>{const button=e.target.closest('[data-refund-decide]');if(button){await refundDecision(button.dataset.refundDecide);await loadRefundPending();}};}
 async function mapInit(){if(leafletMap||!$('playBellMap'))return;
  if(!window.L){const css=document.createElement('link');css.rel='stylesheet';css.href='https://unpkg.com/leaflet@1.9.4/dist/leaflet.css';document.head.append(css);await new Promise((resolve,reject)=>{const js=document.createElement('script');js.src='https://unpkg.com/leaflet@1.9.4/dist/leaflet.js';js.onload=resolve;js.onerror=reject;document.head.append(js);});}
  const lat=Number(settings.bell_lat)||2.03,lng=Number(settings.bell_lng)||103.32;
  leafletMap=window.L.map('playBellMap').setView([lat,lng],17);
  window.L.tileLayer('https://{s}.tile.openstreetmap.org/{z}/{x}/{y}.png',{maxZoom:19,attribution:'© OpenStreetMap contributors'}).addTo(leafletMap);
  leafletCircle=window.L.circle([lat,lng],{radius:Number(settings.bell_radius_m)||100,color:'#b6954f'}).addTo(leafletMap);
  leafletMap.on('click',e=>{setCenter(e.latlng);});
  const marker=window.L.marker([lat,lng],{draggable:true}).addTo(leafletMap);marker.on('dragend',()=>setCenter(marker.getLatLng()));
  function setCenter(point){$('playBellLat').value=point.lat.toFixed(6);$('playBellLng').value=point.lng.toFixed(6);marker.setLatLng(point);syncMap();}
  setTimeout(()=>leafletMap.invalidateSize(),100);
 }
 function syncMap(){if(!leafletCircle)return;const lat=Number($('playBellLat').value),lng=Number($('playBellLng').value),radius=Number($('playBellRadius').value);if(Number.isFinite(lat)&&Number.isFinite(lng)){leafletCircle.setLatLng([lat,lng]);if(Number.isFinite(radius)&&radius>0)leafletCircle.setRadius(radius);}}
 async function saveSettings(){try{const data={invite_min_spend_rm:settings?.invite_min_spend_rm??null,bell_enabled:true,bell_gps_required:$('playBellGpsRequired').checked,freeflow_gps_required:$('playFreeflowGpsRequired').checked,
   bell_lat:$('playBellLat').value?Number($('playBellLat').value):null,bell_lng:$('playBellLng').value?Number($('playBellLng').value):null,
   bell_radius_m:Number($('playBellRadius').value),bell_remind_seconds:Number($('playBellRemind').value),bell_complete_seconds:Number($('playBellComplete').value)};
  if((data.bell_gps_required||data.freeflow_gps_required)&&(data.bell_lat===null||data.bell_lng===null))throw Error('请先设置场地定位中心点');
  settings=await rpc('yt_play_bell_settings',{p_data:data});notice('Yetipsy Play 设置已保存');}catch(e){notice(e.message,true);}}
 async function editType(t){const id=t?.id||prompt('服务 ID（英文小写、数字、下划线）');if(!id)return;
  const zh=prompt('中文名称',t?.label_zh||'');if(zh===null)return;const en=prompt('English name',t?.label_en||'');if(en===null)return;
  const sortText=prompt('排序数字（越小越靠前）',String(t?.sort_order??99));if(sortText===null)return;const sort=Number(sortText);if(!Number.isInteger(sort))return notice('排序必须是整数',true);
  const active=confirm('确认启用此服务类型？选择取消则保存为关闭');try{await rpc('yt_play_bell_type_save',{p_id:id,p_zh:zh,p_en:en,p_sort:sort,p_enabled:active});await loadSettings();}catch(e){notice(e.message,true);}}
 async function announce(rows=[]){
  if(!isCashierAccount())return;
  if(Date.now()-lastAnnouncementAt>=2500){lastAnnouncementAt=Date.now();playBellSound();}
  if(settings?.bell_voice_enabled===false)return;
  for(const row of rows)queueVoice({key:'bell:'+String(row.id||'preview'),priority:0,text:serviceBellSpeech([row]),
   isValid:()=>isCashierAccount()&&settings?.bell_voice_enabled!==false&&(!row.id||seen.has(row.id))});
 }

 const bellRefreshGate=createRefreshGate(pollOnce);
 function clear(){bellEpoch++;bellRefreshGate.clear();seen.clear();settings=null;staffSettingsLoaded=false;lastAnnouncementAt=0;acknowledging.clear();}
 function poll(){return bellRefreshGate.request();}
 async function pollOnce(){if(!isCashier()&&!isOwner())return;const epoch=bellEpoch;try{
  const rows=await rpc('yt_play_bell_list'),pending=rows.filter(r=>r.status==='pending').sort((a,b)=>Date.parse(a.created_at)-Date.parse(b.created_at)),now=Date.now();if(epoch!==bellEpoch)return;
  // Refresh settings when an announcement is due so open cashier screens pick up Owner changes.
  if(!staffSettingsLoaded||pending.some(row=>now-(seen.get(row.id)||0)>=(settings?.bell_remind_seconds||30)*1000)){
   try{const basic=await rpc('yt_play_bell_staff_config');if(epoch!==bellEpoch)return;settings={...settings,...basic};staffSettingsLoaded=true;}
   catch(error){console.warn('Service bell settings:',error?.message||error);}
  }
  const due=[];
  for(const row of pending){const last=seen.get(row.id)||0;if(now-last>=((settings?.bell_remind_seconds||30)*1000)){seen.set(row.id,now);due.push(row);}}
  if(due.length&&isCashierAccount())announce(due);
  for(const id of seen.keys())if(!pending.some(r=>r.id===id))seen.delete(id);pruneVoice();
  const onBell=document.getElementById('tab-bell')&&!document.getElementById('tab-bell').classList.contains('hidden'),bellButton=document.querySelector('#nav [data-tab="bell"]'),banner=$('serviceBellBanner');if(bellButton){bellButton.classList.toggle('has-alert',pending.length>0);bellButton.removeAttribute('data-pending-count');bellButton.setAttribute('aria-label',pending.length?'服务铃有待确认呼叫':'服务铃');}if(banner){banner.classList.toggle('hidden',!pending.length||onBell);if(pending.length)$('serviceBellBannerText').textContent=`${pending[0].table||'未标桌号'} · ${pending[0].label_zh||'需要协助'}`;}
  const root=$('bellQueue');if(!root)return;
  const confirmed=rows.filter(r=>r.acknowledged_at&&!r.cancelled_at),cancelledRows=rows.filter(r=>r.cancelled_at||r.status==='cancelled');
  $('bellPendingCount').textContent=String(pending.length);
  $('bellOverview').innerHTML=`<div class="bell-metric bell-metric-primary"><span>待确认呼叫</span><strong>${pending.length}<small> 个</small></strong></div><div class="bell-metric"><span>最长等待</span><strong>${pending.length?duration(elapsed(pending[0].created_at,now)):'—'}</strong></div><div class="bell-metric"><span>近 24 小时 · 已确认</span><strong>${confirmed.length}<small> 次</small></strong></div><div class="bell-metric"><span>近 24 小时 · 顾客取消</span><strong>${cancelledRows.length}<small> 次</small></strong></div>`;
  root.innerHTML=pending.length?pending.map(r=>{const wait=elapsed(r.created_at,now),busy=acknowledging.has(r.id);return `<article class="kds-ticket service-ticket${wait>=120?' bell-waiting-long':''}"><div class="bell-ticket-top"><span class="bell-ticket-source">SERVICE REQUEST</span><span class="bell-status bell-status-pending">待确认</span></div><div class="bell-table-block"><span>桌号 / TABLE</span><h3 class="bell-table-number">${esc(r.table||'待填桌号')}</h3></div><div class="bell-request"><span class="bell-request-icon" aria-hidden="true">!</span><div><h4>${esc(r.label_zh||r.label_en||'呼叫店员')}</h4>${r.label_en?`<small>${esc(r.label_en)}</small>`:''}</div></div>${r.note?`<p class="bell-request-note"><span>备注</span>${esc(r.note)}</p>`:''}<div class="bell-ticket-time"><span>已等待 <strong>${duration(wait)}</strong></span><time datetime="${esc(r.created_at)}">${bellTime(r.created_at)}</time></div><button type="button" class="main-button bell-ack" data-bell-ack="${esc(r.id)}"${busy?' disabled':''}>${busy?'确认中…':'✓ 确认服务'}</button></article>`;}).join(''):'<div class="bell-empty"><span class="bell-empty-icon" aria-hidden="true">✓</span><h3>暂无待处理呼叫</h3><p>目前没有待确认的呼叫</p></div>';
  root.onclick=async e=>{const b=e.target.closest('[data-bell-ack]');if(!b||acknowledging.has(b.dataset.bellAck))return;const id=b.dataset.bellAck;acknowledging.add(id);b.disabled=true;b.textContent='确认中…';try{await rpc('yt_play_bell_ack',{p_id:id});await poll();}catch(error){notice(error.message,true);}finally{acknowledging.delete(id);const current=Array.from(root.querySelectorAll('[data-bell-ack]')).find(button=>button.dataset.bellAck===id);if(current){current.disabled=false;current.textContent='✓ 确认服务';}}};
  const history=$('bellHistory'),historyDetails=history?.closest('details');if(history&&onBell&&historyDetails?.open){const all=(isOwner()?await rpc('yt_play_bell_history'):rows).slice().sort((a,b)=>Date.parse(b.created_at)-Date.parse(a.created_at));const completed=all.filter(r=>r.acknowledged_at&&!r.cancelled_at),cancelled=all.filter(r=>r.status==='cancelled'||r.cancelled_at),avg=completed.length?Math.round(completed.reduce((sum,r)=>sum+elapsed(r.created_at,r.acknowledged_at),0)/completed.length):0;
   if(epoch!==bellEpoch)return;history.innerHTML=`<p class="bell-history-scope">${isOwner()?'最近':'近 24 小时'} ${all.length} 次呼叫</p><div class="bell-history-stats"><span>已确认 <b>${completed.length}</b></span><span>顾客取消 <b>${cancelled.length}</b></span><span>平均响应 <b>${completed.length?duration(avg):'—'}</b></span></div>${all.length?`<div class="bell-history-scroll" tabindex="0" role="region" aria-label="服务记录"><table class="bell-history-table"><thead><tr><th>呼叫时间</th><th>桌号</th><th>服务内容</th><th>状态</th><th>响应时间</th></tr></thead><tbody>${all.map(r=>{const cancelled=r.cancelled_at||r.status==='cancelled',state=cancelled?'cancelled':r.acknowledged_at?'confirmed':'pending';return `<tr><td><time datetime="${esc(r.created_at)}">${bellTime(r.created_at)}</time></td><td><strong>${esc(r.table||'待填桌号')}</strong></td><td>${esc(r.label_zh||r.label_en||r.type||'呼叫店员')}</td><td><span class="bell-status bell-status-${state}">${cancelled?'顾客已取消':r.acknowledged_at?'已确认':'待确认'}</span></td><td>${!cancelled&&r.acknowledged_at?duration(elapsed(r.created_at,r.acknowledged_at)):'—'}</td></tr>`;}).join('')}</tbody></table></div>`:'<p class="bell-history-scope">暂无服务记录</p>'}`;}
 }catch(e){console.warn('Bell poll:',e.message);}}
 async function showOrderCode(orderId){try{const result=await rpc('yt_play_order_token',{p_order:orderId});const url=new URL(location.pathname.includes('/admin/')?'../../':'../',location.href);url.search='';url.searchParams.set('bind',result.token);
  const root=$('playBindDialog');root.classList.remove('hidden');root.innerHTML='<div class="play-bind-card card"><button type="button" id="playBindClose" class="quiet">关闭</button><h2>顾客扫码绑定本单</h2><p>挂单可预绑定；整单付款后才计入有效消费。</p><div id="playBindQr" class="qr-screen"></div><p id="playBindLink"></p></div>';
  $('playBindClose').onclick=()=>root.classList.add('hidden');$('playBindLink').textContent=url.href;if(await qrLibrary())new window.QRCode($('playBindQr'),{text:url.href,width:220,height:220});
 }catch(e){notice(e.message,true);}}
 async function scanMember(orderId,customOnly=false){const root=$('playBindDialog');root.classList.remove('hidden');root.innerHTML=`<div class="play-bind-card card"><button type="button" id="playBindClose" class="quiet">关闭</button><h2>${customOnly?'绑定本单订制':'扫描顾客会员码'}</h2><p>${customOnly?'只将本单订制饮品加入顾客「我的订制」，不绑定积分。':'扫描会员码绑定本单会员权益。'}</p><div id="playMemberCamera"></div><input id="playMemberInput" placeholder="member:xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"><button id="playMemberSubmit" class="main-button">${customOnly?'绑定到本单':'确认绑定本单'}</button></div>`;
  const close=async()=>{if(scanner){await scanner.stop().catch(()=>{});await scanner.clear().catch(()=>{});scanner=null;}root.classList.add('hidden');};$('playBindClose').onclick=close;
  const error=document.createElement('p');error.id='playMemberError';error.className='field-note error';error.setAttribute('role','alert');error.setAttribute('aria-live','assertive');error.hidden=true;$('playMemberSubmit').after(error);
  const messages={custom_order_not_paid:'这笔订制订单尚未完整付款。',custom_order_no_custom_items:'订单中没有可保存的订制饮品。',custom_order_already_bound:'本单已绑定其他会员；其他订单的订制关联不受影响。',custom_already_bound:'订制饮品已绑定其他会员。',custom_member_binding_invalid:'订制会员码无效，请重新扫描。',member_code_expired:'会员码已过期，请让顾客打开会员码重新扫描。',order_already_bound:'这张订单已经绑定其他会员。',binding_business_day_closed:'这张订单已超过当前营业日，不能再补绑积分。',member_binding_window_closed:'订单付款已超过 24 小时，不能再补绑积分。',order_benefit_already_selected:'本单已选择 Gamepass、Lucky Box 或积分其中一种，不能重复领取。',points_binding_disabled_by_activity:'GamePass / Lucky Box 活动已开启，本单不开放积分绑定。',binding_cancel_unpaid_orders_only:'只有未付款挂单才能取消绑定。',cashier_only:'需要 Cashier 或 Owner 权限。',customer_only:'这个二维码不是有效的顾客会员码。',order_not_eligible:'这张订单已取消、拒绝或退款，不能绑定。'};
  let submitting=false;
  const stopCamera=async()=>{if(!scanner)return;const current=scanner;scanner=null;try{await current.stop();}catch{}try{await current.clear();}catch{}};
  const showFailure=e=>{const raw=[e?.message,e?.details,e?.hint].map(x=>String(x||'').trim()).filter(Boolean).join(' · ');const code=e?.code?` [${e.code}]`:'';error.textContent=messages[e?.message]||`绑定失败${code}：${raw||e?.name||'服务器没有返回错误详情，请重新扫描后再试。'}`;error.hidden=false;notice(error.textContent,true);};
  const submit=async text=>{if(submitting)return;submitting=true;const button=$('playMemberSubmit');button.disabled=true;error.hidden=true;try{const token=String(text).trim().replace(/^member:/i,'');if(!/^[0-9a-f-]{36}$/i.test(token))throw Error('会员码格式不正确');await stopCamera();const result=await rpc(customOnly?'yt_pos_custom_bind_member':'yt_play_bind_member',{p_order:orderId,p_token:token});await close();notice(customOnly?(result.already_bound?'订制已在该顾客的「我的订制」中':'订制已加入顾客「我的订制」，没有发放积分'):result.valid_purchase?'已绑定有效消费':'已预先绑定，付款后生效');try{await refreshOrders?.(false);}catch(refreshError){notice('会员已绑定；订单列表刷新失败，请点刷新查看。',true);console.error('Member binding succeeded but order refresh failed:',refreshError);}try{await onMemberBound?.();}catch(refreshError){notice('会员已绑定；付款窗口未能刷新，请关闭后重新打开。',true);console.error('Member binding succeeded but checkout refresh failed:',refreshError);}}catch(e){showFailure(e);}finally{submitting=false;if(button.isConnected)button.disabled=false;}};
  $('playMemberSubmit').onclick=()=>submit($('playMemberInput').value);
  try{if(!window.Html5Qrcode)await new Promise((resolve,reject)=>{const s=document.createElement('script');s.src='https://cdn.jsdelivr.net/npm/html5-qrcode@2.3.8/html5-qrcode.min.js';s.onload=resolve;s.onerror=reject;document.head.append(s);});
   scanner=new window.Html5Qrcode('playMemberCamera');await scanner.start({facingMode:'environment'},{fps:8,qrbox:200},async text=>{if(scanner&&!submitting)await submit(text);});
  }catch{notice('相机不可用，可粘贴会员码',true);}}
 async function unbindMember(orderId){if(!confirm('只取消这张未付款挂单的会员绑定，确认继续？'))return;try{await rpc('yt_play_unbind_member',{p_order:orderId});notice('会员绑定已取消，可以重新绑定。');await refreshOrders?.(false);}catch(e){notice(({binding_cancel_unpaid_orders_only:'只有未付款挂单才能取消绑定。',member_binding_not_cancellable:'这张订单没有可取消的会员码绑定。',cashier_only:'需要 Cashier 或 Owner 权限。'})[e.message]||e.message,true);}}
 async function refundDecision(orderId){if(!isOwner())return;const revoke=confirm('本单已退款。是否撤回邀请人奖励？\n确认 = 撤回；取消 = 保留。');
  const note=await askReason({title:'退款奖励处理原因',kind:'refund'});if(note===null||note.trim().length<2){notice('退款已记录；邀请奖励待 Owner 决定，请补充处理原因。',true);return;}
  try{const result=await rpc('yt_play_refund_decide',{p_order:orderId,p_revoke:revoke,p_note:note.trim()});notice(result.status==='reversed'?'邀请奖励已撤回':result.status==='reversal_requested'?'奖励已使用，已转 Owner 人工复核':result.status==='retained'?'已记录保留邀请奖励':'本单无邀请奖励');await loadRefundPending();}catch(e){notice(e.message,true);}}
 function bindOrderClicks(){document.body.addEventListener('click',e=>{const qr=e.target.closest('[data-play-order-qr]');if(qr)showOrderCode(qr.dataset.playOrderQr);const scan=e.target.closest('[data-play-member-scan]');if(scan)scanMember(scan.dataset.playMemberScan);const customScan=e.target.closest('[data-play-custom-member-scan]');if(customScan)scanMember(customScan.dataset.playCustomMemberScan,true);const unbind=e.target.closest('[data-play-member-unbind]');if(unbind)unbindMember(unbind.dataset.playMemberUnbind);});}
 return {mount,poll,clear,bindOrderClicks,refundDecision,loadSettings,loadInviteSettings,mapRefresh:()=>setTimeout(()=>leafletMap?.invalidateSize(),100)};
}
