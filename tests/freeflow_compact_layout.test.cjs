const {test}=require('node:test'),assert=require('node:assert/strict');
const http=require('node:http'),fs=require('node:fs'),path=require('node:path');
let chromium;try{({chromium}=require('playwright'));}catch{}
const executablePath=process.env.CHROMIUM_PATH|| (fs.existsSync('/usr/bin/chromium')?'/usr/bin/chromium':undefined);
test('FreeFlow mobile toolbar stays inside the sheet and polls only while visible',{skip:!chromium||!executablePath},async()=>{
 const root=path.resolve(__dirname,'..');
 const fixture=`<!doctype html><meta name="viewport" content="width=device-width,initial-scale=1"><link rel="stylesheet" href="/play/styles.css"><link rel="stylesheet" href="/play/freeflow.css">
 <div class="app-shell"><div id="homePage"></div><div id="accountPage"><div class="account-actions"></div></div><div id="sheetBackdrop" class="sheet-backdrop hide"><section class="bottom-sheet"><div class="sheet-handle"></div><div class="sheet-head"><div><div class="overline" id="sheetEyebrow"></div><h2 id="sheetTitle"></h2></div><button class="sheet-close">×</button></div><div id="sheetBody"></div></section></div></div>
 <script type="module">
 import {createCustomerFreeflow} from '/play/customer-freeflow.js';
 const row={member_id:'m1',session_id:'s1',name:'寻醉 SEEK',table_label:'Friend',status:'active',starts_at:'2026-12-17T10:30:00Z',ends_at:'2099-12-18T00:30:00Z',group_limit:2,group_pending:0,products:[{id:'p1',name:'龙舌兰日出 Tequila Sunrise'},{id:'p2',name:'自由古巴 Cuba Libre'}],drinks:[],group_orders:[]};
 window.calls=[];window.timers=[];window.actions=[];const original=setInterval;window.setInterval=(fn,ms)=>{window.timers.push({fn,ms});return original(fn,ms)};
 const db={rpc:async(n,p)=>{window.calls.push(p);return {data:[structuredClone(row)]}}};
 const ui=createCustomerFreeflow({db,getUser:()=>({id:'user'}),showSheet:(title)=>{document.querySelector('#sheetTitle').textContent=title;document.querySelector('#sheetBackdrop').classList.remove('hide')},sheetHtml:s=>document.querySelector('#sheetBody').innerHTML=s,toast:()=>{},onIou:()=>actions.push('iou'),onServiceBell:async()=>actions.push('bell')});
 document.querySelector('.sheet-close').onclick=()=>document.querySelector('#sheetBackdrop').classList.add('hide');
 window.ui=ui;await ui.refreshAccess();await ui.open();window.ready=true;
 </script>`;
 const server=http.createServer((req,res)=>{const url=new URL(req.url,'http://localhost');if(url.pathname==='/'){res.setHeader('content-type','text/html');res.end(fixture);return;}const file=path.resolve(root,'.'+url.pathname);if(!file.startsWith(root+path.sep)){res.writeHead(403).end();return;}try{res.setHeader('content-type',file.endsWith('.css')?'text/css':'text/javascript');res.end(fs.readFileSync(file));}catch{res.writeHead(404).end();}});
 await new Promise(r=>server.listen(0,'127.0.0.1',r));let browser;
 try{browser=await chromium.launch({executablePath,headless:true,args:['--no-sandbox']});
  for(const width of [320,360,390,520]){
   const page=await browser.newPage({viewport:{width,height:800}});const errors=[];page.on('pageerror',e=>errors.push(e.message));
   await page.goto('http://127.0.0.1:'+server.address().port+'/');await page.waitForFunction(()=>window.ready);
   const bounds=async()=>page.evaluate(()=>{const sheet=document.querySelector('.bottom-sheet'),r=sheet.getBoundingClientRect();return {left:r.left,right:r.right,scroll:sheet.scrollLeft,scrollWidth:sheet.scrollWidth,clientWidth:sheet.clientWidth,children:[...document.querySelectorAll('.ff-shop-toolbar button,.ff-proxy-header-toggle,.ff-menu-item')].map(x=>{const b=x.getBoundingClientRect();return [b.left,b.right]})};});
   const check=async()=>{const b=await bounds();assert(b.left>=-1&&b.right<=width+1,JSON.stringify(b));assert.equal(b.scroll,0);assert(b.scrollWidth<=b.clientWidth+1,JSON.stringify(b));for(const [l,r] of b.children)assert(l>=b.left-1&&r<=b.right+1,JSON.stringify(b));};
   await check();await page.locator('.ff-proxy-help-button').click();assert(await page.locator('.ff-proxy-warning-layer').isVisible());await page.locator('.ff-proxy-warning button').first().click();
   await page.locator('#ffIouOpen').click();await page.locator('#ffServiceBell').click();assert.deepEqual(await page.evaluate(()=>actions),['iou','bell']);
   await page.locator('#ffProxy').check();await page.locator('[data-ff-select]').first().click();await page.locator('#ffCartOpen').click();assert(await page.locator('.ff-cart-drawer').isVisible());await page.locator('#ffCartClose').click();
   await page.locator('[data-ff-language]').click();await check();
   const before=await page.evaluate(()=>calls.length);await page.evaluate(()=>timers.filter(x=>x.ms===60000).forEach(x=>x.fn()));await page.waitForTimeout(30);assert.equal(await page.evaluate(()=>calls.length),before,'idle access polling must not duplicate open shop queries');
   await page.locator('.sheet-close').click();await page.evaluate(()=>timers.filter(x=>x.ms===15000).forEach(x=>x.fn()));await page.waitForTimeout(30);assert.equal(await page.evaluate(()=>calls.length),before,'closed shop must not poll');
   assert.deepEqual(errors,[]);await page.close();
  }
 }finally{await browser?.close();await new Promise(r=>server.close(r));}
});
