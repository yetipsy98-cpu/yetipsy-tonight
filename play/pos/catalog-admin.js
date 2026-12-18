const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const money=v=>'RM'+Number(v||0).toFixed(2);

export function createCatalogAdmin({productsRoot,seriesRoot,products,series,canEdit}){
 const views=new Map();
 function teardown(root,v){for(const [type,handler] of v.handlers||[])root.removeEventListener(type,handler);root.replaceChildren();views.delete(root);}
 function init(root,kind){
  if(views.has(root))return views.get(root);
  const view={query:'',category:'',status:'all',page:1,kind};views.set(root,view);
  root.classList.add('catalog-admin-view');
  root.innerHTML=`<div class="catalog-admin-filters"><label class="catalog-admin-search">搜索${kind==='products'?'商品':'类别权益'}<input type="search" data-admin-search placeholder="${kind==='products'?'商品名 / 类别 / 权益类别':'类别名称'}"></label>${kind==='products'?'<label>点单类别<select data-admin-category><option value="">全部类别</option></select></label>':''}<label>状态<select data-admin-status><option value="all">全部状态</option><option value="active">${kind==='products'?'可点单':'权益开放'}</option><option value="inactive">${kind==='products'?'已停用':'权益关闭'}</option></select></label></div><p class="catalog-admin-count" data-admin-count role="status"></p><div data-admin-rows></div><nav data-admin-pages aria-label="管理列表分页"></nav>`;
  const input=e=>{if(e.target.matches('[data-admin-search]')){view.query=e.target.value;view.page=1;paint(root,view);}};
  const change=e=>{if(e.target.matches('[data-admin-category]'))view.category=e.target.value;else if(e.target.matches('[data-admin-status]'))view.status=e.target.value;else return;view.page=1;paint(root,view);};
  const click=e=>{const b=e.target.closest('[data-admin-page]');if(!b)return;view.page=Number(b.dataset.adminPage);paint(root,view);};
  view.handlers=[['input',input],['change',change],['click',click]];for(const [type,handler] of view.handlers)root.addEventListener(type,handler);return view;
 }
 function paint(root,v){
  if(!canEdit()){teardown(root,v);return;}
  const all=v.kind==='products'?products():series().filter(s=>products().some(p=>p.is_drink&&p.series_id===s.id)),query=v.query.trim().toLocaleLowerCase();
  if(v.kind==='products'){
   const cats=[...new Set(all.map(p=>String(p.category||'未分类')))].sort();if(!cats.includes(v.category))v.category='';
   root.querySelector('[data-admin-category]').innerHTML='<option value="">全部类别</option>'+cats.map(c=>`<option value="${esc(c)}"${c===v.category?' selected':''}>${esc(c)}</option>`).join('');
   const datalist=document.getElementById('catalogCategoryOptions');if(datalist)datalist.innerHTML=cats.map(c=>`<option value="${esc(c)}"></option>`).join('');
  }
  const rows=all.filter(p=>(v.status==='all'||Boolean(p.active)===(v.status==='active'))&&(!v.category||String(p.category||'未分类')===v.category)&&(!query||[p.name,p.category,p.series_name].some(x=>String(x||'').toLocaleLowerCase().includes(query))));
  const pages=Math.max(1,Math.ceil(rows.length/24));v.page=Math.max(1,Math.min(v.page,pages));const shown=rows.slice((v.page-1)*24,v.page*24);
  root.querySelector('[data-admin-count]').textContent=`${rows.length} ${v.kind==='products'?'件商品':'个类别'}${rows.length>24?' · 第 '+v.page+' / '+pages+' 页':''}`;
  const markup=shown.map(p=>{
   if(v.kind==='products')return `<article class="catalog-admin-row"><div class="catalog-admin-info"><strong>${esc(p.name)}</strong><small>${esc(p.category||'未分类')}${p.freeflow_package?' · FreeFlow 套餐':''}</small><small>权益类别：${esc(p.series_name||p.category||'待绑定类别')}${p.benefit_mode==='pending'?' · 待绑定':p.benefit_mode==='none'?' · 无权益':''}</small></div><div class="catalog-admin-value"><b>${money(p.price_rm)}</b><span class="catalog-admin-status ${p.active?'active':'inactive'}">${p.active?'可点单':'已停用'}</span></div><div class="catalog-admin-actions"><button type="button" data-product="${esc(p.id)}">编辑</button><button type="button" class="quiet" data-copy-product="${esc(p.id)}">复制</button></div></article>`;
   const benefit={games:'GamePass 游戏资格',choose:'GamePass 选择游戏领取',none:'不赠送权益',pending:'待绑定类别'}[p.benefit_mode]||p.benefit_mode;
   const detail=['games','choose'].includes(p.benefit_mode)?` · 每杯 ${Number(p.game_plays||0)} 次${Number(p.game_plays)>1?' · 暂不可发放':''}`:'';
   const linked=products().filter(x=>x.series_id===p.id).length;
   return `<article class="catalog-admin-row"><div class="catalog-admin-info"><strong>${esc(p.name)}</strong><small>${esc(benefit)}${detail}</small><small>${linked} 件商品</small></div><div class="catalog-admin-value"><span class="catalog-admin-status ${p.active?'active':'inactive'}">${p.active?'权益开放':'权益关闭'}</span></div><div class="catalog-admin-actions"><button type="button" data-series="${esc(p.id)}">设置类别</button></div></article>`;
  }).join('');
  root.querySelector('[data-admin-rows]').innerHTML=markup||'<div class="empty">没有符合条件的记录。</div>';
  root.querySelector('[data-admin-pages]').innerHTML=pages>1?`<button type="button" class="quiet" data-admin-page="${v.page-1}"${v.page===1?' disabled':''}>上一页</button><span>${v.page} / ${pages}</span><button type="button" class="quiet" data-admin-page="${v.page+1}"${v.page===pages?' disabled':''}>下一页</button>`:'';
 }
 return {renderProducts(){if(canEdit())paint(productsRoot,init(productsRoot,'products'));},renderSeries(){if(canEdit())paint(seriesRoot,init(seriesRoot,'series'));},clear(){for(const [root,v] of views)teardown(root,v);}};
}
