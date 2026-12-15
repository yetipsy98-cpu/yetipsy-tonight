// Keep permission-filtered controls and handlers. Mobile overflow uses the same buttons.
const paths={shift:'M3 3h18v18H3zM3 11h18M11 11v10',
 create:'M4 5h16v15H4z M8 3v4m8-4v4M8 12h8m-8 4h5',
 freeflow:'M3 4h18L12 14ZM12 14v6m-5 0h10M8 9h8',
 orders:'M3 17h18M5 16a7 7 0 0 1 14 0M12 9V6m-2 0h4M5 20h14',
 unpaid:'M4 5h16v16l-4-2-4 2-4-2-4 2zM8 10h8m-8 4h4',
 admin:'M4 4h6v6H4zM14 4h6v6h-6zM4 14h6v6H4zM14 14h6v6h-6z',
 storebox:'M3 4h18v5H3zM5 9v11h14V9M10 13h4',
 bell:'M4 17h16l-2-4V9a6 6 0 0 0-12 0v4ZM10 20h4',
 benefits:'M4 5h16v5a2 2 0 0 0 0 4v5H4v-5a2 2 0 0 0 0-4ZM14 6v2m0 3v2m0 3v2',
 custompricing:'M4 6h16M4 12h16M4 18h16M8 4v4m8 2v4m-6 2v4',
 more:'M5 11h1v1H5zM12 11h1v1h-1zM19 11h1v1h-1z',
 ambassador:'M5 4h14v16H5zM8 9h8m-4-3v6m-4 4h8'
}
function icon(name){return '<svg width="21" height="21" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="'+(paths[name]||paths.admin)+'"/></svg>'}
export function drawNav(nav,tabs,show,limited,cashier){
 const order=['shift','create','orders','freeflow','unpaid','admin','bell','benefits','storebox','custompricing','ambassador']
 if(!limited&&cashier)tabs.push(['unpaid','挂单'])
 if(!limited)tabs.sort((a,b)=>order.indexOf(a[0])-order.indexOf(b[0]))
 const more=document.createElement('button')
 function close(){nav.classList.remove('expanded');more.setAttribute('aria-expanded','false')}
 nav.replaceChildren()
 tabs.forEach(([key,name],i)=>{
 const b=document.createElement('button');b.type='button';b.dataset.tab=key
 b.innerHTML=icon(key)+'<span>'+(key==='orders'?'出品 / 订单':key==='freeflow'?'畅饮管理':name)+'</span>'
 if(i>=4)b.className='extraNav'
 b.onclick=()=>{close();show(key)}
 nav.append(b)
 })
 if(tabs.length>4){
 more.type='button';more.id='showTools';more.innerHTML=icon('more')+'<span>更多</span>';close()
 more.onclick=()=>more.setAttribute('aria-expanded',String(nav.classList.toggle('expanded')))
 nav.append(more)
 }
}
document.addEventListener('click',e=>{const n=document.querySelector('#nav.expanded');if(n&&!n.contains(e.target))n.querySelector('#showTools')?.click()})
document.addEventListener('keydown',e=>{if(e.key==='Escape')document.querySelector('#nav.expanded #showTools')?.click()})
export function showCounts(pending,unpaid,kds){
 for(const [sel,n] of [['#nav [data-tab=unpaid]',unpaid],['#nav [data-tab=orders]',kds+pending],['#orderPendingTab',pending],['#orderUnpaidTab',unpaid]]){
 const b=document.querySelector(sel);if(!b)continue
 if(n)b.dataset.queue=String(n);else delete b.dataset.queue
 }
}
