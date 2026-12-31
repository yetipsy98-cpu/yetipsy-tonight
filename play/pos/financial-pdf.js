const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const amount=v=>{const n=Number(v)||0;return (n<0?'−':'')+'RM '+Math.abs(n).toLocaleString('en-MY',{minimumFractionDigits:2,maximumFractionDigits:2});};
const count=v=>Number(v||0).toLocaleString('en-MY');
const methods={cash:'现金',duitnow:'DuitNow',foodcourt:'食阁',card:'刷卡',bank_transfer:'转账',other:'其他',AB_Cash:'AB · 现金',AB_DuitNow:'AB · DuitNow',AB_Foodcourt:'AB · 食阁',AB_Card:'AB · 刷卡',AB_Bank_Transfer:'AB · 转账',AB_Other:'AB · 其他'};
const method=v=>String(v||'').split(',').map(x=>methods[x.trim()]||(/^freeflow[-_]/i.test(x.trim())?'FreeFlow · '+(({cash:'现金',duitnow:'DuitNow',foodcourt:'食阁',card:'刷卡',bank_transfer:'转账',other:'其他'})[x.trim().replace(/^freeflow[-_]/i,'').toLowerCase()]||x.trim().replace(/^freeflow[-_]/i,'')):x.trim())).filter(Boolean).join(' / ')||'—';
const stamp=v=>v?new Intl.DateTimeFormat('zh-CN',{timeZone:'Asia/Kuala_Lumpur',year:'numeric',month:'2-digit',day:'2-digit',hour:'2-digit',minute:'2-digit',hour12:false}).format(new Date(v)):'—';
const cell=v=>`<td${/^(?:−?RM |[\d,.]+$)/.test(String(v))?' class="num"':''}>${esc(v).replace(/\n/g,'<br>')}</td>`;
const table=(title,heads,rows,note='')=>`<section><h2>${esc(title)}</h2>${note?`<p class="note">${esc(note)}</p>`:''}<table><thead><tr>${heads.map(h=>'<th>'+esc(h)+'</th>').join('')}</tr></thead><tbody>${rows.length?rows.map(row=>'<tr>'+row.map(cell).join('')+'</tr>').join(''):`<tr><td class="empty" colspan="${heads.length}">本期间暂无记录</td></tr>`}</tbody></table></section>`;
export function buildFinancialReportHTML(d){
 if(!d||d.complete!==true||!/^\d{4}-\d{2}-\d{2}$/.test(d.start||'')||!/^\d{4}-\d{2}-\d{2}$/.test(d.end||'')||d.start>d.end)throw Error('完整报表数据无效，请重新导出');
 const s=d.summary||{},i=d.item_summary||{},month=d.start.slice(0,7)===d.end.slice(0,7)?d.start.slice(0,4)+'年'+Number(d.start.slice(5,7))+'月经营月报':'经营报表';
 const byDay=new Map((d.days||[]).map(x=>[x.day,x])),daily=[];
 for(let day=d.start,n=0;day<=d.end;day=new Date(Date.parse(day+'T12:00:00Z')+86400000).toISOString().slice(0,10)){if(++n>366)throw Error('报表日期范围过长');const x=byDay.get(day)||{};daily.push([day,count(x.orders),amount(x.sales_rm),amount(x.adjustments_rm),amount(x.refunds_rm),amount(x.net_rm)]);}
 if(daily.length)daily.push(['合计',count(s.orders),amount(s.sales_rm),amount(s.adjustments_rm),amount(s.refunds_rm),amount(s.net_rm)]);
 const overview=`<section class="overview"><div class="cards">${[['净实收',s.net_rm],['原收款',s.sales_rm],['补收',s.adjustments_rm],['退款',s.refunds_rm]].map(([label,value])=>`<div><span>${esc(label)}</span><strong>${amount(value)}</strong></div>`).join('')}</div><p class="metrics">收款订单 <b>${count(s.orders)}</b> 张　｜　商品 <b>${count(i.quantity)}</b> 杯／份　｜　商品种类 <b>${count(i.products)}</b>　｜　每单净实收 <b>${amount(s.orders?Number(s.net_rm)/Number(s.orders):0)}</b></p><p class="basis">净实收 = 原收款 + 补收 − 退款。补收／退款计入原订单营业日，实际修改时间见备注。</p></section>`;
 const payments=(d.payments||[]).map(x=>[method(x.method),count(x.orders),amount(x.sales_rm),amount(x.adjustments_rm),amount(x.refunds_rm),amount(x.net_rm)]);
 if(payments.length)payments.push(['合计','—',amount(s.sales_rm),amount(s.adjustments_rm),amount(s.refunds_rm),amount(s.net_rm)]);
 const categories=(d.categories||[]).map(x=>[x.category,x.series_name,count(x.quantity),amount(x.gross_rm),amount(x.discount_rm),amount(x.net_rm)]);
 if(categories.length)categories.push(['合计','',count(i.quantity),amount(i.gross_rm),amount(i.discount_rm),amount(i.net_rm)]);
 const paymentOrder=['cash','duitnow','foodcourt','card','bank_transfer','other','AB_Cash','AB_DuitNow','AB_Foodcourt','AB_Card','AB_Bank_Transfer','AB_Other'];
 const rank=v=>{const n=paymentOrder.indexOf(v);return n<0?paymentOrder.length:n;};
 const products=[...(d.products||[])].sort((a,b)=>rank(a.payment_method)-rank(b.payment_method)||method(a.payment_method).localeCompare(method(b.payment_method),'zh-Hans')||String(a.category||'').localeCompare(String(b.category||''),'zh-Hans')||String(a.item_name||'').localeCompare(String(b.item_name||''),'zh-Hans')||String(a.series_name||'').localeCompare(String(b.series_name||''),'zh-Hans')).map(x=>[x.item_name+'\n'+x.category+' / '+(x.series_name||x.category),method(x.payment_method),count(x.quantity),amount(x.gross_rm),amount(x.discount_rm),amount(x.net_rm)]);
 const ff=d.freeflow||{};
 const freeflow=table('06　FreeFlow 出杯统计',['项目','杯数'],[['已出品总杯数',count(ff.cups)]],'按场次营业日统计，仅计算已出品；待出品及取消不计，FreeFlow 杯数不重复计入营业额。')
  +table('FreeFlow · 分组出杯前 5 位',['排名','分组／订单','已出品杯数'],(ff.top5||[]).slice(0,5).map((x,i)=>[i+1,x.name,count(x.cups)]))
  +table('FreeFlow · 酒款统计',['酒款','已出品杯数'],(ff.drinks||[]).map(x=>[x.name,count(x.cups)]));
 const fr=d.freeflow_return;
 const rate=(a,b)=>Number(b)>0?(100*Number(a||0)/Number(b)).toFixed(1)+'%':'—';
 const returns=fr?table('06A　FreeFlow · 回头客分析',['项目','人数／比例'],[
  ['已识别顾客',count(fr.people)],['回头客',count(fr.returning)],['回头客比例',rate(fr.returning,fr.people)],
  ['首次参与',count(fr.first)],['会员',count(fr.members)],['访客',count(fr.guests)],['会员回头客',count(fr.member_returning)],
  ['访客回头客',count(fr.guest_returning)],['每人平均参与场次',count(fr.avg_sessions)],
  ['平均回访间隔（天）',fr.avg_gap==null?'—':count(fr.avg_gap)],
  ['30 天内回访率',rate(fr.cohort_returned,fr.cohort_mature)],
  ['已满 30 天观察期',count(fr.cohort_mature)],['30 天内回访',count(fr.cohort_returned)],
  ['观察中',count(fr.cohort_observing)],['未绑定名额',count(fr.unbound_seats)],['整组代点出杯',count(fr.unassigned_cups)]
 ],'回头客按不同营业日再次参与计算。仅统计已付款且有效的场次；访客身份无法跨设备识别时可能低估回访。')+
 table('FreeFlow · 每月回访趋势',['月份','已识别','回头客','回头率'],(fr.monthly||[]).map(x=>[String(x.month_day).slice(0,7),count(x.people),count(x.is_returning),rate(x.is_returning,x.people)]))+
 table('FreeFlow · 配套回访',['配套','已识别','回头客','回头率'],(fr.packages||[]).map(x=>[x.package,count(x.people),count(x.is_returning),rate(x.is_returning,x.people)]))+
 table('FreeFlow · 顾客参与明细',['顾客','身份','回头客','期间／累计场次','已归属杯数','首次／最近'],(fr.details||[]).map(x=>[x.name,x.type,x.returning?'是':'否',count(x.sessions)+' / '+count(x.lifetime_sessions),count(x.cups),x.first+' / '+x.last]),'场次与杯数按所选结束日统计；整桌代点不归属个人。'):'';
 const adjustments=(d.adjustments||[]).map(x=>[x.business_day+'\n'+x.order_no,x.kind==='refund'?'退款':'补收',method(x.method),amount(x.amount_rm),'于 '+stamp(x.modified_at)+' 修改\n'+(x.note||'—')]);
 const orders=(d.orders||[]).map(x=>[x.business_day+'\n'+x.order_no+'\n'+(x.table_label||'Walk-in'),method(x.payment_method),amount(x.bill_rm),amount(x.net_rm),amount(x.balance_rm),x.amendment_note||'—']);
 return `<!doctype html><html lang="zh-Hans"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Yetipsy ${esc(month)} ${esc(d.start)}_${esc(d.end)}</title><style>
 @page{size:A4 portrait;margin:15mm 13mm 17mm;@bottom-left{content:"YETIPSY · 经营报表";font-size:8pt;color:#67746c}@bottom-right{content:counter(page) " / " counter(pages);font-size:8pt;color:#67746c}}
 *{box-sizing:border-box}body{margin:0;color:#182b22;background:white;font:9pt/1.55 Arial,"Noto Sans CJK SC","Microsoft YaHei",sans-serif}header{display:flex;justify-content:space-between;gap:20px;border-bottom:3px solid #a38742;padding-bottom:16px;margin-bottom:18px}.brand{letter-spacing:3px;font-weight:bold;font-size:20pt}.eyebrow{color:#82692f;font-size:8pt;letter-spacing:2px;margin:0 0 5px}h1{font-size:21pt;margin:8px 0 4px;line-height:1.25}.meta{text-align:right;font-size:8pt;color:#58675e;padding-top:6px}.meta p{margin:3px 0}.cards{display:table;width:100%;table-layout:fixed;border-collapse:separate;border-spacing:5px 0}.cards>div{display:table-cell;border:1px solid #d7dfd8;border-top:3px solid #a38742;padding:10px 9px}.cards span{display:block;color:#58675e;font-size:8pt}.cards strong{display:block;font-size:14pt;margin-top:5px;white-space:nowrap}.metrics{margin:12px 5px 5px}.basis,.note{color:#617066;font-size:8pt;margin:5px 0 9px}.overview{break-inside:avoid;margin-bottom:20px}section{margin-bottom:20px}h2{font-size:12pt;margin:16px 0 7px;padding-bottom:5px;border-bottom:1px solid #aebdb2;break-after:avoid}table{width:100%;border-collapse:collapse;table-layout:auto;font-size:8pt}thead{display:table-header-group}th{background:#eaf0eb;color:#244333;text-align:left;font-weight:bold;padding:7px 6px;border-bottom:1px solid #9aac9f}td{padding:6px;vertical-align:top;border-bottom:1px solid #e0e5e1;overflow-wrap:anywhere;word-break:normal}tr{break-inside:avoid}td.num{white-space:nowrap;text-align:right;font-variant-numeric:tabular-nums}tbody tr:last-child td{border-bottom:1px solid #9aac9f}th:first-child,td:first-child{min-width:24mm}td:last-child{max-width:55mm}.empty{padding:18px;text-align:center;color:#6c786f}.appendix{break-before:page}.footnote{border-top:1px solid #b8c4bb;padding-top:10px;color:#66746a;font-size:8pt}.toolbar{background:#edf2ed;padding:12px;margin-bottom:20px;display:flex;gap:10px;align-items:center}.toolbar button{background:#264b37;color:white;border:0;border-radius:5px;padding:9px 15px;cursor:pointer}.toolbar span{font-size:9pt}.no-print{}.counts{font-size:8pt;color:#617066} @media screen{body{max-width:210mm;margin:24px auto;padding:18px;box-shadow:0 1px 15px #ccc}}@media print{.no-print{display:none!important}body{max-width:none;box-shadow:none;padding:0;margin:0}th{-webkit-print-color-adjust:exact;print-color-adjust:exact}}
 </style></head><body><div class="toolbar no-print"><button id="printReport">打印 / 保存为 PDF</button><button id="closeReport">关闭</button><span>在打印窗口选择“另存为 PDF”，纸张选 A4。</span></div><header><div><p class="eyebrow">MONTHLY BUSINESS REPORT</p><div class="brand">YE·TIPSY</div><h1>${esc(month)}</h1><div>${esc(d.start)} 至 ${esc(d.end)}</div></div><div class="meta"><p>KLUANG · MALAYSIA</p><p>币种：MYR / RM</p><p>按原订单营业日统计</p><p>生成：${esc(stamp(d.generated_at))}</p></div></header>${overview}
 ${table('01　每日业绩',['营业日','订单','原收款','补收','退款','净实收'],daily)}
 ${table('02　付款方式',['方式','涉及订单','原收款','补收','退款','净实收'],payments,'同一订单涉及多种付款方式时，会分别出现在对应方式中；涉及订单数不相加。')}
 ${table('03　商品分类／权益类别',['分类','权益类别','杯／份','商品原价','奖励优惠','商品净额'],categories)}
 ${table('04　商品明细 · '+count(products.length)+' 行',['商品／分类／权益类别','原付款方式','杯／份','原价','优惠','商品净额'],products,'先按付款方式排序，同一付款方式内按商品分类和名称排列；同一商品及相同原付款方式合并。商品金额与净实收可能因待补收／退款而不同，差额见订单明细。')}
 ${table('05　补收与退款 · '+count(adjustments.length)+' 笔',['归属营业日／单号','类型','付款方式','金额','修改时间／备注'],adjustments,'这些款项已计入原营业日的每日业绩，不会再次计入修改当天的 sales。')}
 ${freeflow}
 ${returns}
 <div class="appendix">${table('07　订单明细 · '+count(orders.length)+' 张',['营业日／单号／桌号','付款方式','修订账单','本期净实收','待补／退','修改备注'],orders,'待补／退：正数为待补收，负数为待退款。订单明细完整导出，不受页面显示数量限制。')}</div><p class="footnote">此报表用于店铺经营核对，非税务发票。统计截至生成时已记录的数据；修改记录按原营业日归账。核对：________________　日期：________________</p></body></html>`;
}
export async function showFinancialReport(popup,data,{autoPrint=true}={}){
 const html=buildFinancialReportHTML(data);popup.document.open();popup.document.write(html);popup.document.close();popup.document.getElementById('printReport')?.addEventListener('click',()=>popup.print());popup.document.getElementById('closeReport')?.addEventListener('click',()=>popup.close());
 if(autoPrint&&typeof popup.print==='function'){try{if(popup.document.fonts?.ready)await popup.document.fonts.ready;if(!popup.closed){popup.focus();popup.print();}}catch{/* The visible print button remains available. */}}
 return html;
}
