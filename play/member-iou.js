const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const asset=name=>new URL('./assets/iou/'+name,import.meta.url).href;
const errors={
 customer_only:['请先登录会员账号','Please sign in as a member'],iou_login_required:['此操作需要登录','Please sign in first'],
 iou_guest_invalid:['访客资格已失效，请重新进入 FreeFlow','Guest access expired. Reopen FreeFlow.'],
 iou_session_ended:['本场 FreeFlow 已结束','This FreeFlow session has ended'],
 iou_not_in_group:['对方不在本组或资格已变化','Group membership has changed'],
 iou_code_expired:['会员码已过期，请重新扫码','Member code expired. Scan again.'],
 iou_not_found:['找不到这张凭证','Certificate not found'],iou_not_allowed:['状态已变化，请刷新后重试','This action is no longer available'],
 iou_invalid_form:['请检查数量、事由及签名','Check quantity, reason and signature'],
 iou_invalid_signature:['请先手写签名','Please sign first'],iou_invalid_photo:['照片无法使用，请重新选择','Photo could not be used'],
 iou_self:['不能选择自己','Choose another person'],iou_member_missing:['找不到该会员','Member not found'],
 iou_invalid_name:['昵称须为 1–24 个字','Nickname must be 1–24 characters'],owner_only:['仅限 Owner 查看','Owner access only']
};
let cssLoaded=false;
function styles(){if(cssLoaded)return;cssLoaded=true;const link=document.createElement('link');link.rel='stylesheet';link.href=new URL('./member-iou.css?v=20261231-iou-v1',import.meta.url).href;document.head.append(link);}
const loadImage=src=>new Promise((resolve,reject)=>{const i=new Image();i.onload=()=>resolve(i);i.onerror=reject;i.src=src;});
function signature(canvas){
 const ctx=canvas.getContext('2d');let drawing=false,ink=false,last=null;
 const point=e=>{const r=canvas.getBoundingClientRect();return [(e.clientX-r.left)*canvas.width/r.width,(e.clientY-r.top)*canvas.height/r.height];};
 ctx.lineWidth=4;ctx.lineCap='round';ctx.lineJoin='round';ctx.strokeStyle='#193c31';
 canvas.addEventListener('pointerdown',e=>{e.preventDefault();canvas.setPointerCapture(e.pointerId);drawing=true;last=point(e);});
 canvas.addEventListener('pointermove',e=>{if(!drawing)return;e.preventDefault();const p=point(e);ctx.beginPath();ctx.moveTo(...last);ctx.lineTo(...p);ctx.stroke();last=p;ink=true;});
 const stop=()=>{drawing=false;last=null;};canvas.addEventListener('pointerup',stop);canvas.addEventListener('pointercancel',stop);
 return {clear(){ctx.clearRect(0,0,canvas.width,canvas.height);ink=false;},value(){return ink?canvas.toDataURL('image/png'):null;}};
}
function fitText(ctx,text,x,y,width,size=28){ctx.font='500 '+size+'px system-ui, sans-serif';while(ctx.measureText(text).width>width&&size>13){size--;ctx.font='500 '+size+'px system-ui, sans-serif';}ctx.fillText(text,x,y);}
function wrapText(ctx,text,x,y,width,lineHeight,maxLines=3){
 let line='',row=0;
 for(const ch of String(text||'')){if(ctx.measureText(line+ch).width>width&&line){ctx.fillText(line,x,y+row*lineHeight);line='';if(++row>=maxLines)return;}line+=ch;}
 if(line&&row<maxLines)ctx.fillText(line,x,y+row*lineHeight);
}
function drawFit(ctx,img,x,y,w,h){const scale=Math.min(w/img.width,h/img.height),iw=img.width*scale,ih=img.height*scale;ctx.drawImage(img,x+(w-iw)/2,y+(h-ih)/2,iw,ih);}
function drawCover(ctx,img,x,y,w,h){const s=Math.max(w/img.width,h/img.height);ctx.save();ctx.beginPath();ctx.rect(x,y,w,h);ctx.clip();ctx.drawImage(img,x+(w-img.width*s)/2,y+(h-img.height*s)/2,img.width*s,img.height*s);ctx.restore();}
async function photoData(file){
 if(!file)return null;
 if(!/^image\//.test(file.type))throw Error('iou_invalid_photo');
 const url=URL.createObjectURL(file);
 try{const img=await loadImage(url),c=document.createElement('canvas'),s=Math.min(1,800/Math.max(img.width,img.height));c.width=Math.round(img.width*s);c.height=Math.round(img.height*s);c.getContext('2d').drawImage(img,0,0,c.width,c.height);return c.toDataURL('image/jpeg',.78);}finally{URL.revokeObjectURL(url);}
}
export async function renderIouCard(record){
 const [bg,portrait]=await Promise.all([loadImage(asset('certificate.webp')),loadImage(record.photo||asset('cat.webp'))]);
 const c=document.createElement('canvas');c.width=940;c.height=1672;const g=c.getContext('2d');g.drawImage(bg,0,0,940,1672);
 g.fillStyle='#123427';fitText(g,record.debtor_name,238,558,280,30);fitText(g,record.creditor_name,238,675,280,30);
 fitText(g,record.quantity+' 杯 / drinks',238,793,280,27);g.font='500 23px system-ui, sans-serif';wrapText(g,record.reason,238,891,275,27,3);
 drawCover(g,portrait,543,506,351,483);
 if(record.debtor_signature)drawFit(g,await loadImage(record.debtor_signature),65,1008,355,132);
 if(record.creditor_signature)drawFit(g,await loadImage(record.creditor_signature),520,1008,355,132);
 if(record.status==='active'||record.status==='settled'){
  g.save();g.translate(470,1340);g.rotate(-.09);g.strokeStyle='#9b3028';g.fillStyle='#9b3028';g.lineWidth=4;
  g.beginPath();g.arc(0,0,74,0,Math.PI*2);g.stroke();g.textAlign='center';g.font='bold 28px serif';g.fillText(record.status==='settled'?'已销账':'已确认',0,-2);
  g.font='bold 13px serif';g.fillText(record.status==='settled'?'SETTLED':'CONFIRMED',0,20);g.restore();
 }
 g.fillStyle='#123427';g.textAlign='center';g.font='18px serif';g.fillText('No. YT-IOU-'+String(record.id).replace(/-/g,'').toUpperCase(),470,1470);g.textAlign='left';
 return c;
}
function memberToken(raw){const s=String(raw||'').trim().replace(/^member:/i,'');return /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(s)?s:null;}
async function qrLibrary(){
 if(globalThis.Html5Qrcode)return globalThis.Html5Qrcode;
 await new Promise((resolve,reject)=>{const s=document.createElement('script');s.src='https://cdn.jsdelivr.net/npm/html5-qrcode@2.3.8/html5-qrcode.min.js';s.onload=resolve;s.onerror=reject;document.head.append(s);});
 return globalThis.Html5Qrcode;
}
export function createIouFeature({db,getUser,getLocale=()=> 'zh'}){
 let current=null;
 const t=(z,e)=>String(getLocale()).startsWith('en')?e:z;
 const message=e=>{const pair=errors[e?.message];return pair?t(...pair):e?.message||t('操作失败，请重试','Please try again');};
 async function open(context={}){
  if(current)return;
  if(!db)return;styles();
  const user=getUser(),sid=context.sessionId||null,credential=!user&&sid?context.credential:null;
  if(!user&&!credential)return;
  const dialog=document.createElement('dialog');dialog.className='iou-dialog';document.body.append(dialog);
  const state={dialog,context:null,mode:'list',records:[],target:null,scanner:null,busy:false,closed:false};current=state;
  const rpc=async(action,data={})=>{const r=await db.rpc('yt_member_iou',{p_action:action,p_data:{...(sid?{session_id:sid}:{}),...data},p_credential:credential||null});if(r.error)throw Error(r.error.message);return r.data;};
  const stopScan=async()=>{if(state.scanner){const s=state.scanner;state.scanner=null;try{await s.stop();s.clear();}catch{}}};
  const close=()=>{state.closed=true;stopScan();if(dialog.open)dialog.close();dialog.remove();if(current===state)current=null;};
  dialog.addEventListener('cancel',e=>{e.preventDefault();close();});
  const shell=(title,body)=>{if(state.closed)return;stopScan();dialog.innerHTML='<header class="iou-head"><div><small>YETIPSY · PLAY</small><h2>'+esc(title)+'</h2></div><button type="button" data-close aria-label="Close">×</button></header><div class="iou-body">'+body+'</div><p class="iou-error" role="alert" hidden></p>';dialog.querySelector('[data-close]').onclick=close;};
  const error=e=>{if(state.closed)return;const box=dialog.querySelector('.iou-error');if(box){box.textContent=message(e);box.hidden=false;}};
  const run=async fn=>{if(state.busy)return;state.busy=true;dialog.setAttribute('aria-busy','true');try{await fn();}catch(e){error(e);}finally{state.busy=false;dialog.removeAttribute('aria-busy');}};
  const btn=(action,label,cls='')=>'<button type="button" data-action="'+action+'" class="'+cls+'">'+esc(label)+'</button>';
  const on=(action,fn)=>dialog.querySelector('[data-action="'+action+'"]')?.addEventListener('click',()=>run(fn));
  const statusName=s=>({pending:t('待确认','Pending'),active:t('已确认','Confirmed'),settled:t('已销账','Settled'),rejected:t('已拒绝','Declined'),cancelled:t('已取消','Cancelled')})[s]||s;
  const who=s=>s.startsWith('m:')&&s.slice(2)===user?.id; // Guest actions are identified by server-provided flags below.
  async function list(){
   const rows=[];for(let offset=0;;offset+=50){const page=await rpc('list',{offset});rows.push(...page);if(page.length<50||offset>=9950)break;}
   state.records=rows;
   const contextNote=!user?'<p class="iou-note">'+esc(t('仅适用于本场保存。长期保存请双方先登录会员。','Saved for this session only. Both parties must sign in for long-term access.'))+'</p>':'';
   shell(t('酒债凭证','IOU Agreement'),contextNote+'<div class="iou-actions">'+btn('new',t('发起凭证','New agreement'),'primary')+(user?btn('nickname',t('娱乐昵称','Nickname')):'')+'</div><h3>'+esc(t('我的凭证','My agreements'))+'</h3>'+
    (rows.length?rows.map((r,i)=>'<button class="iou-record" type="button" data-record="'+i+'"><strong>'+esc(r.debtor_name+' → '+r.creditor_name)+'</strong><span>'+esc(r.remaining+' '+t('杯','drinks')+' · '+statusName(r.status))+'</span></button>').join(''):'<p class="iou-note">'+esc(t('暂无凭证','No agreements yet'))+'</p>'));
   on('new',create);on('nickname',nickname);dialog.querySelectorAll('[data-record]').forEach(b=>b.onclick=()=>run(()=>detail(rows[Number(b.dataset.record)])));
  }
  async function nickname(){
   shell(t('娱乐昵称','Entertainment nickname'),'<p class="iou-note">'+esc(t('昵称仅用于酒债凭证。','This nickname is used only for IOU agreements.'))+'</p><label>'+esc(t('昵称','Nickname'))+'<input maxlength="24" id="iouNick" value="'+esc(state.context.name)+'"></label><div class="iou-actions">'+btn('save',t('保存','Save'),'primary')+btn('back',t('返回','Back'))+'</div>');
   on('save',async()=>{await rpc('nickname',{name:dialog.querySelector('#iouNick').value.trim()});state.context=await rpc('context');await list();});on('back',list);
  }
  async function create(){
   state.target=null;
   const group=sid?state.context.group||[]:null;
   const targetField=sid?'<label>'+esc(t('选择本组顾客','Choose a group member'))+'<select id="iouTarget"><option value="">'+esc(t('请选择','Select'))+'</option>'+group.map(g=>'<option value="'+esc(g.member_id)+'">'+esc(g.name)+'</option>').join('')+'</select></label>':
    '<label>'+esc(t('对方手机号','Recipient phone'))+'<div class="iou-inline"><select id="iouCountry"><option value="+60">+60</option><option value="+65">+65</option></select><input id="iouPhone" type="tel" autocomplete="off" placeholder="012…"></div></label>'+btn('lookup',t('查找会员','Find member'))+'<p id="iouFound" class="iou-note"></p>';
   shell(t('发起酒债凭证','New IOU agreement'),'<p class="iou-note">'+esc(t('欠酒人','Debtor'))+' · '+esc(state.context.name)+'</p>'+targetField+
    (user?'<div class="iou-actions">'+btn('scan',t('扫描会员码','Scan member code'))+'</div><div id="iouScan"></div>':'')+
    '<label>'+esc(t('酒债数量','Quantity'))+'<input id="iouQty" type="number" min="1" max="99" value="1"></label><label>'+esc(t('事由','Reason'))+'<input id="iouReason" maxlength="160" placeholder="'+esc(t('例如：游戏输了还不认账','e.g. Lost the game'))+'"></label>'+
    '<label class="iou-check"><input type="checkbox" id="iouPhotoOK"> '+esc(t('同意对方为本凭证拍照（可跳过）','Allow a photo for this agreement (optional)'))+'</label>'+
    '<label class="iou-check"><input type="checkbox" id="iouShare"> '+esc(t('同意双方保存及分享含我签名的凭证','Allow both parties to save and share my signature on the card'))+'</label>'+
    '<p>'+esc(t('欠酒人手写签名','Debtor signature'))+'</p><canvas class="iou-sign" width="640" height="190"></canvas><button type="button" data-clear>'+esc(t('清除签名','Clear signature'))+'</button><div class="iou-actions">'+btn('submit',t('签名并发送','Sign and send'),'primary')+btn('back',t('返回','Back'))+'</div>');
   const sig=signature(dialog.querySelector('.iou-sign'));dialog.querySelector('[data-clear]').onclick=()=>sig.clear();
   on('back',list);
   if(sid){const select=dialog.querySelector('#iouTarget');select.onchange=()=>{const isGuest=group.find(g=>g.member_id===select.value)?.guest;let note=dialog.querySelector('#iouGuestNote');if(!note){note=document.createElement('p');note.id='iouGuestNote';note.className='iou-note';select.closest('label').after(note);}note.textContent=isGuest?t('对方为访客，此凭证仅在本场有效。','This guest agreement is available for this session only.'):'';};}
   if(!sid)dialog.querySelector('#iouPhone').oninput=()=>{state.target=null;dialog.querySelector('#iouFound').textContent='';};
   if(!sid)on('lookup',async()=>{const country=dialog.querySelector('#iouCountry').value;let n=dialog.querySelector('#iouPhone').value.replace(/\D/g,'');if(n.startsWith(country.slice(1)))n=n.slice(2);if(country==='+60'&&n.startsWith('0'))n=n.slice(1);
    const r=await rpc('lookup',{phone:country+n});state.target=r.found?r.id:null;dialog.querySelector('#iouFound').textContent=r.limited?t('查询过于频繁，请稍后再试','Too many lookups. Try later.'):r.found?r.name:t('找不到该会员','Member not found');});
   on('scan',async()=>{await stopScan();const host=dialog.querySelector('#iouScan');host.innerHTML='<div id="iouQrCamera"></div><label>'+esc(t('或粘贴会员码','Or paste member code'))+'<input id="iouCode"></label>'+btn('code',t('核对会员码','Check code'));const resolve=async raw=>{const token=memberToken(raw);if(!token)throw Error('iou_code_expired');const r=await rpc('scan',{token});if(!r.found)throw Error('iou_member_missing');await stopScan();host.innerHTML='<p class="iou-note">'+esc(r.name)+'</p>';if(sid){dialog.querySelector('#iouTarget').value=r.member_id;}else state.target=r.id;};
    on('code',()=>resolve(dialog.querySelector('#iouCode').value));
    try{const QR=await qrLibrary();if(state.closed||!host.isConnected)return;const scanner=new QR('iouQrCamera',{verbose:false});state.scanner=scanner;await scanner.start({facingMode:'environment'},{fps:8,qrbox:220},raw=>{run(()=>resolve(raw));},()=>{});}catch{host.insertAdjacentHTML('beforeend','<p class="iou-note">'+esc(t('相机不可用，可粘贴会员码。','Camera unavailable. Paste the code instead.'))+'</p>');}
   });
   on('submit',async()=>{const signature=sig.value(),quantity=Number(dialog.querySelector('#iouQty').value),reason=dialog.querySelector('#iouReason').value.trim(),target=sid?dialog.querySelector('#iouTarget').value:state.target;
    if(!signature||!target||!Number.isInteger(quantity)||quantity<1||quantity>99||!reason)throw Error('iou_invalid_form');
    await rpc('create',{[sid?'target_member':'target_user']:target,quantity,reason,signature,photo_allowed:dialog.querySelector('#iouPhotoOK').checked,share:dialog.querySelector('#iouShare').checked});await list();});
  }
  async function detail(summary){
   const r=await rpc('get',{id:summary.id});
   const actorId=user?.id?'m:'+user.id:null;
   // The server authorizes every mutation. For guests, context supplies an opaque actor key.
   const me=state.context.actor||actorId;
   const debtor=r.debtor===me,creditor=r.creditor===me;
   const title=esc(r.debtor_name+' → '+r.creditor_name);
   let body='<div class="iou-detail"><strong>'+title+'</strong><p>'+esc(r.quantity+' '+t('杯','drinks')+' · '+statusName(r.status))+'</p><p>'+esc(r.reason)+'</p></div>';
   if(r.status==='pending'&&creditor)body+='<p>'+esc(t('确认内容后，请签名。','Review and sign to confirm.'))+'</p><label>'+esc(t('拍照（选填）','Photo (optional)'))+'<input id="iouPhoto" type="file" accept="image/*" capture="environment" '+(r.photo_allowed?'':'disabled')+'></label>'+
    '<label class="iou-check"><input type="checkbox" id="iouShare"> '+esc(t('同意双方保存及分享含我签名的凭证','Allow both parties to save and share my signature on the card'))+'</label><canvas class="iou-sign" width="640" height="190"></canvas><button type="button" data-clear>'+esc(t('清除签名','Clear signature'))+'</button><div class="iou-actions">'+btn('accept',t('签名同意','Sign and accept'),'primary')+btn('reject',t('拒绝','Decline'))+'</div>';
   if(r.status==='pending'&&debtor)body+='<div class="iou-actions">'+btn('cancel',t('取消申请','Cancel request'))+'</div>';
   if(r.status==='active'){
    if(debtor&&!r.settlement_requested)body+='<label>'+esc(t('申请销账杯数','Drinks to settle'))+'<input id="iouSettleQty" type="number" min="1" max="'+r.remaining+'" value="1"></label>'+btn('settle',t('申请销账','Request settlement'));
    if(r.settlement_requested){body+='<p>'+esc(t('待确认销账 ','Settlement pending: ')+r.settlement_requested)+'</p>';if(creditor)body+='<div class="iou-actions">'+btn('settleYes',t('同意销账','Approve'),'primary')+btn('settleNo',t('拒绝','Decline'))+'</div>';}
   }
   if(['active','settled'].includes(r.status))body+='<div class="iou-preview"><canvas id="iouCard"></canvas></div>'+((r.debtor_share&&r.creditor_share)?btn('download',t('保存凭证图片','Save card image'),'primary'):'<p class="iou-note">'+esc(t('双方同意分享后可保存图片。','Both parties must consent to sharing before saving.'))+'</p>');
   body+='<div class="iou-actions">'+btn('back',t('返回','Back'))+'</div>';
   shell(t('凭证详情','Agreement details'),body);on('back',list);
   if(r.status==='pending'&&creditor){const sig=signature(dialog.querySelector('.iou-sign'));dialog.querySelector('[data-clear]').onclick=()=>sig.clear();
    on('accept',async()=>{const signature=sig.value();if(!signature)throw Error('iou_invalid_signature');const photo=await photoData(dialog.querySelector('#iouPhoto').files[0]);await rpc('accept',{id:r.id,signature,photo,share:dialog.querySelector('#iouShare').checked});await list();});
    on('reject',async()=>{await rpc('reject',{id:r.id});await list();});}
   on('cancel',async()=>{await rpc('cancel',{id:r.id});await list();});
   on('settle',async()=>{const quantity=Number(dialog.querySelector('#iouSettleQty').value);if(!Number.isInteger(quantity)||quantity<1||quantity>r.remaining)throw Error('iou_invalid_form');await rpc('settle',{id:r.id,quantity});await list();});
   on('settleYes',async()=>{await rpc('settle_decide',{id:r.id,accept:true});await list();});on('settleNo',async()=>{await rpc('settle_decide',{id:r.id,accept:false});await list();});
   const card=dialog.querySelector('#iouCard');if(card){const rendered=await renderIouCard(r);if(!card.isConnected)return;card.width=rendered.width;card.height=rendered.height;card.getContext('2d').drawImage(rendered,0,0);on('download',async()=>{const a=document.createElement('a');a.download='YETIPSY-IOU-'+r.id.slice(0,8)+'.png';a.href=card.toDataURL('image/png');a.click();});}
  }
  dialog.showModal();shell(t('酒债凭证','IOU Agreement'),'<p>'+esc(t('加载中…','Loading…'))+'</p>');
  await run(async()=>{state.context=await rpc('context');await list();});
 }
 return {open};
}
