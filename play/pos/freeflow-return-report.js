const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const num=v=>Number(v||0).toLocaleString('en-MY');
const rate=(part,total)=>Number(total)>0?(Number(part)*100/Number(total)).toFixed(1)+'%':'—';
const card=(title,value,note='',highlight=false)=>`<article class="report-stat ${highlight?'highlight':''}"><span>${esc(title)}</span><strong>${esc(value)}</strong><small>${esc(note)}</small></article>`;
const table=(title,heads,rows)=>`<details class="report-table-block"><summary>${esc(title)} <small>${rows.length} 行</small></summary><div class="report-table-scroll"><table><thead><tr>${heads.map(h=>`<th>${esc(h)}</th>`).join('')}</tr></thead><tbody>${rows.length?rows.map(row=>`<tr>${row.map(v=>`<td>${esc(v)}</td>`).join('')}</tr>`).join(''):`<tr><td colspan="${heads.length}">暂无记录</td></tr>`}</tbody></table></div></details>`;
export function mountFreeflowReturnReport(root,{db,start,end,notice}){
 if(!root)return;
 let page=1,epoch=0,busy=false;
 root.innerHTML=`<section class="ff-return-report"><header class="report-section-title"><div><p class="kicker">CUSTOMER RETURN</p><h3>顾客回访分析</h3></div><button type="button" class="quiet" data-return-load>计算回头客</button></header><p class="field-note">按所选营业日查询，参考此前历史。点击后才计算。</p><div data-return-content aria-live="polite"></div></section>`;
 const button=root.querySelector('[data-return-load]'),body=root.querySelector('[data-return-content]');
 function render(d){
  const pct=rate(d.returning,d.people);
  body.innerHTML=`<div class="report-stats ff-return-stats">${[
   card('已识别顾客',num(d.people)+' 位','会员与访客身份去重'),
   card('回头客',num(d.returning)+' 位','曾在其他营业日参与'),
   card('已识别回头率',pct,'回头客 ÷ 已识别顾客',true),
   card('首次参与',num(d.first)+' 位','历史首次参与在所选期间'),
   card('平均参与场数',num(d.avg_sessions),'所选期间每位顾客'),
   card('平均回访间隔',d.avg_gap==null?'—':num(d.avg_gap)+' 天','相邻参与营业日')
  ].join('')}</div>
  <h4>身份与覆盖范围</h4>`+
  table('会员与访客',['身份','已识别','回头客','回头率'],[
   ['会员',num(d.members),num(d.member_returning),rate(d.member_returning,d.members)],
   ['访客身份',num(d.guests),num(d.guest_returning),rate(d.guest_returning,d.guests)]])+
  `<p class="field-note">未绑定名额 ${num(d.unbound_seats)} 个，整桌代点出品 ${num(d.unassigned_cups)} 杯。名额不等于实际人数，代点杯数不归属个人。访客更换身份可能低估回访。</p>
  <h4>首次参与后 30 天</h4><div class="report-stats">${card('30 天内回访率',rate(d.cohort_returned,d.cohort_mature),num(d.cohort_returned)+' / '+num(d.cohort_mature)+' 位已满观察期')}${card('观察中',num(d.cohort_observing)+' 位','首次参与尚未满 30 天')}</div>`+
  table('每月回访趋势',['月份','已识别','回头客','回头率'],(d.monthly||[]).map(x=>[String(x.month_day).slice(0,7),num(x.people),num(x.is_returning),rate(x.is_returning,x.people)]))+
  table('配套回访',['配套','已识别','回头客','回头率'],(d.packages||[]).map(x=>[x.package,num(x.people),num(x.is_returning),rate(x.is_returning,x.people)]))+
  `<h4>顾客明细</h4><div class="ff-return-people">${(d.details||[]).map(x=>`<details class="ff-return-person"><summary><strong>${esc(x.name)}</strong><span>${esc(x.type)} · ${x.returning?'回头客':'首次参与'}</span><small>${num(x.sessions)} 场 / 累计 ${num(x.lifetime_sessions)} 场</small></summary><p>首次 ${esc(x.first)} · 最近 ${esc(x.last)} · 已归属 ${num(x.cups)} 杯</p><ul>${(x.history||[]).map(h=>`<li>${esc(h.day)} · ${esc(h.package)}</li>`).join('')}</ul></details>`).join('')||'<p class="field-note">暂无已识别顾客。</p>'}</div>
  <div class="ff-return-pages"><button type="button" class="quiet" data-return-prev ${page<=1?'disabled':''}>上一页</button><span>第 ${page} 页</span><button type="button" class="quiet" data-return-next ${page*40>=Number(d.people)?'disabled':''}>下一页</button></div>
  <p class="field-note">同一营业日只计一次回访日。首次参与后在本期间再次到访也计为回头客。明细最多显示截至所选结束日最近 30 条参与日期与配套。</p>`;
  body.querySelector('[data-return-prev]').onclick=()=>{if(page>1){page--;load();}};
  body.querySelector('[data-return-next]').onclick=()=>{if(page*40<Number(d.people)){page++;load();}};
 }
 async function load(){
  if(busy)return;busy=true;const ticket=++epoch;button.disabled=true;body.textContent='正在计算历史记录…';
  try{const r=await db.rpc('yt_freeflow_return_report',{p_start:start,p_end:end,p_page:page});
   if(ticket!==epoch||!root.isConnected)return;if(r.error)throw Error(r.error.message);render(r.data);button.textContent='重新计算';
  }catch(e){if(ticket===epoch&&root.isConnected){body.textContent='计算失败，请重试。';notice(e.message==='owner_only'?'仅限 Owner 查看回访分析':e.message,true);}}
  finally{busy=false;button.disabled=false;}
 }
 button.onclick=()=>{page=1;load();};
}
