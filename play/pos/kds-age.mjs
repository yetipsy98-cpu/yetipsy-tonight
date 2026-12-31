// Display elapsed wait using the same threshold as the KDS reminders.
export function kdsAge(start,thresholdMinutes=5,now=Date.now()){
 const at=Date.parse(start),threshold=Math.max(1,Math.min(1440,Number(thresholdMinutes)||5));
 if(!Number.isFinite(at)||at>now)return {overdue:false,minutes:0};
 const minutes=Math.floor((now-at)/60000);
 return {overdue:now-at>=threshold*60000,minutes};
}
export function updateKdsAges(root,thresholdMinutes=5,now=Date.now()){
 if(!root)return;
 for(const card of root.querySelectorAll('.kds-production-card[data-kds-start]')){
  const age=kdsAge(card.dataset.kdsStart,thresholdMinutes,now);
  card.classList.toggle('is-kds-overdue',age.overdue);
  let badge=card.querySelector('.kds-age-badge');
  if(!age.overdue){badge?.remove();continue;}
  if(!badge){
   const head=card.querySelector('.kds-ticket-main');if(!head)continue;
   badge=card.ownerDocument.createElement('span');badge.className='kds-age-badge';const table=head.querySelector('.kds-table-number');if(table)table.after(badge);else head.append(badge);
  }
  const label='已等 '+age.minutes+' 分钟';
  if(badge.textContent!==label)badge.textContent=label;
  badge.setAttribute('aria-label','订单超时，'+label);
 }
}
