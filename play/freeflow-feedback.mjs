const esc=v=>String(v??'');
const labels=[
 {id:'饮品品质',zh:'饮品品质',en:'Drink quality'},
 {id:'等候时间',zh:'等候时间',en:'Wait time'},
 {id:'服务体验',zh:'服务体验',en:'Service'},
 {id:'环境氛围',zh:'环境氛围',en:'Atmosphere'},
 {id:'其他',zh:'其他',en:'Other'}
];
const dateText=v=>v?new Intl.DateTimeFormat('zh-MY',{timeZone:'Asia/Kuala_Lumpur',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hour12:false}).format(new Date(v)):'';
export function createFreeflowFeedback({db,getUser,getCredential,getLocale=()=> 'zh'}){
 let host=null,rows=[],selected='',busy=false,draftRating=0;
 const en=()=>String(getLocale()||'zh').startsWith('en');
 const txt=(zh,english)=>en()?english:zh;
 async function request(action,data={}){
  const user=getUser();let result;
  if(user) result=await db.rpc('yt_freeflow_review',{p_action:action,p_data:data});
  else{
   const credential=getCredential();
   if(!credential)throw Error('guest_token_invalid');
   result=await db.rpc('yt_freeflow_guest_review',{p_action:action,p_credential:credential,p_data:data});
  }
  if(result.error)throw Error(result.error.message||'Feedback request failed');
  return result.data;
 }
 const make=(tag,className='',text='')=>{const node=document.createElement(tag);if(className)node.className=className;if(text)node.textContent=text;return node;};
 function close(){host?.remove();host=null;rows=[];selected='';}
 function render(message=''){
  if(!host)return;
  const current=rows.find(r=>r.member_id===selected)||rows[0]||null;
  if(current&&!selected)selected=current.member_id;
  const review=current?.review||null,editable=!review||Date.now()<=Date.parse(review.edit_until),inProgress=current&&Date.parse(current.ends_at)>Date.now();
  const backdrop=make('div','ff-feedback-backdrop'),dialog=make('section','ff-feedback-dialog');
  dialog.setAttribute('role','dialog');dialog.setAttribute('aria-modal','true');dialog.setAttribute('aria-labelledby','ffFeedbackTitle');
  const head=make('header','ff-feedback-head'),titleWrap=make('div'),over=make('span','ff-shop-overline','YETIPSY · FREEFLOW'),title=make('h3','',txt('评价与反馈','Feedback')),closeButton=make('button','ff-feedback-close','×');
  closeButton.type='button';closeButton.setAttribute('aria-label',txt('关闭','Close'));closeButton.onclick=close;
  title.id='ffFeedbackTitle';titleWrap.append(over,title);head.append(titleWrap,closeButton);dialog.append(head);
  dialog.append(make('p','ff-feedback-intro',txt('场次开始后 10 天内可以评价。提交后 24 小时内可修改，之后锁定。','You can review a session within 10 days after it starts. Edit within 24 hours after submitting; it is locked afterward.')));
  if(rows.length){
   const sessionList=make('div','ff-feedback-sessions');sessionList.setAttribute('role','list');
   for(const row of rows){
    const button=make('button','ff-feedback-session'+(row.member_id===current?.member_id?' is-selected':'')),info=make('span'),name=make('strong','',row.session_name||'FreeFlow');
    const meta=make('small','',dateText(row.starts_at)+(row.table_label?' · '+txt('桌号 ','Table ')+row.table_label:'')),state=make('em','',row.review?txt('已评价','Reviewed'):Date.parse(row.ends_at)>Date.now()?txt('进行中','In progress'):txt('可评价','Rate'));
    button.type='button';button.dataset.memberId=row.member_id;info.append(name,meta);button.append(info,state);
    button.onclick=()=>{selected=row.member_id;draftRating=Number(row.review?.rating||0);render();};sessionList.append(button);
   }
   dialog.append(sessionList);
   if(current){
    const form=make('form','ff-feedback-form');form.id='ffFeedbackForm';
    const formTitle=make('div','ff-feedback-form-title'),sessionName=make('strong','',current.session_name||'FreeFlow'),sessionState=make('span','',inProgress?txt('进行中','In progress'):txt('场次已结束','Session ended'));
    formTitle.append(sessionName,sessionState);form.append(formTitle);
    if(review&&!editable)form.append(make('p','ff-feedback-locked',txt('提交已超过 24 小时，评价已锁定。','The 24-hour edit period has ended. This review is locked.')));
    const fieldset=make('fieldset');fieldset.disabled=!editable;
    const ratingLegend=make('legend','',txt('整体体验','Overall experience'));fieldset.append(ratingLegend);
    const ratingBox=make('div','ff-feedback-rating');ratingBox.setAttribute('role','group');ratingBox.setAttribute('aria-label',txt('选择 1 到 5 分','Rate from 1 to 5'));
    const paintRating=()=>{for(const button of ratingBox.querySelectorAll('[data-rating]')){const n=Number(button.dataset.rating);button.setAttribute('aria-pressed',String(n===draftRating));button.querySelector('span').textContent=n<=draftRating?'★':'☆';}};
    for(let n=1;n<=5;n++){const b=make('button','',''+n),star=make('span','',n<=draftRating?'★':'☆');b.type='button';b.dataset.rating=String(n);b.append(star);b.onclick=()=>{draftRating=n;paintRating();};ratingBox.append(b);}
    fieldset.append(ratingBox);
    const tagWrap=make('div','ff-feedback-tags');tagWrap.append(make('span','',txt('想反馈的方面（可选）','What would you like to comment on? (Optional)')));
    for(const item of labels){const label=make('label'),input=make('input'),caption=make('span','',en()?item.en:item.zh);input.type='checkbox';input.name='feedbackTag';input.value=item.id;input.checked=(review?.tags||[]).includes(item.id);label.append(input,caption);tagWrap.append(label);}
    fieldset.append(tagWrap);
    const commentLabel=make('label','ff-feedback-field'),commentCaption=make('span','',txt('补充说明（可选）','Additional comments (Optional)')),comment=make('textarea');
    comment.name='comment';comment.maxLength=500;comment.rows=3;comment.placeholder=txt('告诉我们这场体验哪里做得好，或哪里还可以改善。','Tell us what went well or what we could improve.');comment.value=review?.comment||'';commentLabel.append(commentCaption,comment);fieldset.append(commentLabel);
    const phoneLabel=make('label','ff-feedback-field'),phoneCaption=make('span','',txt('手机号码（选填）','Phone number (Optional)')),phone=make('input');
    phone.type='tel';phone.name='phone';phone.maxLength=24;phone.autocomplete='tel';phone.value=review?.phone||'';phone.placeholder=txt('例如：012-345 6789','For example: +60 12-345 6789');phoneLabel.append(phoneCaption,phone);fieldset.append(phoneLabel);
    const consentLabel=make('label','ff-feedback-consent'),consent=make('input'),consentText=make('span','',txt('我同意 Yetipsy 就本次评价联系我，进一步了解我的使用体验。','If you agree, we may contact you to learn more about this review and your experience.'));
    consent.type='checkbox';consent.name='contactConsent';consent.checked=!!review?.contact_consent;consentLabel.append(consent,consentText);fieldset.append(consentLabel);form.append(fieldset);
    const status=make('p','ff-feedback-status',message);status.setAttribute('role','status');form.append(status);
    const footer=make('footer'),back=make('button','ff-feedback-cancel',txt('返回点单','Back to order')),save=make('button','ff-feedback-submit',review?txt('保存修改','Save changes'):txt('提交评价','Submit review'));
    back.type='button';back.onclick=close;save.type='submit';save.disabled=!editable;footer.append(back,save);form.append(footer);
    form.onsubmit=async e=>{
     e.preventDefault();if(busy)return;
     const rating=draftRating,enteredPhone=phone.value.trim(),allowedContact=consent.checked;
     if(!rating){status.textContent=txt('请先选择整体评分。','Choose an overall rating first.');return;}
     if(enteredPhone&&!allowedContact){status.textContent=txt('填写手机号前，请先同意我们就本次评价联系您。','Please consent to follow-up before providing a phone number.');return;}
     if(!enteredPhone&&allowedContact){status.textContent=txt('如同意客服联系，请填写手机号；否则请取消勾选。','Enter a phone number for follow-up, or clear the consent box.');return;}
     const tags=[...form.querySelectorAll('input[name="feedbackTag"]:checked')].map(x=>x.value);
     busy=true;save.disabled=true;
     try{
      await request('submit',{member_id:current.member_id,rating,tags,comment:comment.value.trim(),phone:enteredPhone,contact_consent:allowedContact});
      rows=await request('list');selected=current.member_id;draftRating=Number(rows.find(x=>x.member_id===selected)?.review?.rating||rating);render(txt('评价已保存。','Your review has been saved.'));
     }catch(err){
      status.textContent=err.message.includes('review_locked')?txt('修改期限已过，评价已锁定。','The edit period has ended; this review is locked.'):err.message.includes('review_expired')?txt('评价期限已过，无法提交。','The review period has ended.'):txt('提交失败，请稍后重试。','Could not save. Please try again.');
     }finally{busy=false;}
    };
    dialog.append(form);
   }
  }else dialog.append(make('div','ff-feedback-empty',txt('目前没有可评价的场次。场次开始后 10 天内可提交评价。','No sessions are currently available to review. Reviews are open for 10 days after a session starts.')));
  backdrop.append(dialog);backdrop.onclick=e=>{if(e.target===backdrop)close();};host.replaceChildren(backdrop);
 }
 async function open(){
  if(host)return;
  host=make('div','ff-feedback-host');document.body.append(host);
  host.innerHTML='<div class="ff-feedback-backdrop"><section class="ff-feedback-dialog"><p class="ff-feedback-empty">载入中…</p></section></div>';
  try{rows=await request('list');selected=rows.find(r=>!r.review)?.member_id||rows[0]?.member_id||'';draftRating=Number(rows.find(r=>r.member_id===selected)?.review?.rating||0);render();}
  catch(error){
   const message=error.message==='guest_token_invalid'?txt('访客凭证已过期，无法评价。','The visitor credential has expired.'):txt('载入失败，请重试。','Could not load reviews. Please try again.');
   host.innerHTML='';const backdrop=make('div','ff-feedback-backdrop'),dialog=make('section','ff-feedback-dialog'),head=make('header','ff-feedback-head'),title=make('h3','',txt('评价与反馈','Feedback')),closeButton=make('button','ff-feedback-close','×');closeButton.type='button';closeButton.onclick=close;head.append(title,closeButton);dialog.append(head,make('p','ff-feedback-empty',message));backdrop.append(dialog);backdrop.onclick=e=>{if(e.target===backdrop)close();};host.append(backdrop);
  }
 }
 return {open,close};
}
