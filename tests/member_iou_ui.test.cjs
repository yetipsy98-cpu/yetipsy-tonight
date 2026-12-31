// Run with Node and Playwright. Uses a mock API and never contacts production.
const assert=require('node:assert/strict'),http=require('node:http'),fs=require('node:fs'),path=require('node:path');
let chromium;try{({chromium}=require('playwright'));}catch{console.log('SKIP Playwright unavailable');process.exit(0);}
if(!process.env.CHROMIUM_PATH&&!fs.existsSync(chromium.executablePath())){console.log('SKIP Chromium unavailable');process.exit(0);}
const root=path.resolve(__dirname,'..');
const html=`<!doctype html><html><body><button id="open">Open</button><script type="module">
import {createIouFeature} from '/play/member-iou.js';
window.actor={id:'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'};window.rows=[];window.mode='member';
const db={async rpc(_,args){const a=args.p_action,d=args.p_data,me=window.mode==='guest'?'g:guest':'m:'+window.actor.id;let v;
if(a==='context')v={actor:me,name:'Abby',group:[{member_id:'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',name:'Kai'}]};
else if(a==='lookup')v={found:true,id:'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',name:'Kai'};
else if(a==='list')v=window.rows.map(({photo,debtor_signature,creditor_signature,...rest})=>rest);
else if(a==='create'){v={id:'cccccccc-cccc-cccc-cccc-cccccccccccc',debtor:me,creditor:'m:bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb',debtor_name:'Abby',creditor_name:'Kai',quantity:d.quantity,remaining:d.quantity,reason:d.reason,debtor_signature:d.signature,status:'pending',photo_allowed:d.photo_allowed,debtor_share:d.share};window.rows=[v];}
else if(a==='get')v=window.rows.find(r=>r.id===d.id);
else if(a==='accept'){v=Object.assign(window.rows[0],{status:'active',creditor_signature:d.signature,creditor_share:d.share});}
else throw Error(a);return {data:v,error:null};}};
const ui=createIouFeature({db,getUser:()=>window.mode==='guest'?null:window.actor});
document.querySelector('#open').onclick=()=>ui.open(window.mode==='guest'?{sessionId:'dddddddd-dddd-dddd-dddd-dddddddddddd',credential:'eeeeeeee-eeee-eeee-eeee-eeeeeeeeeeee'}:{});
</script></body></html>`;
const server=http.createServer((req,res)=>{const pathname=new URL(req.url,'http://localhost').pathname;if(pathname==='/'){res.setHeader('Content-Type','text/html');return res.end(html);}const f=path.resolve(root,'.'+pathname);if(!f.startsWith(root+path.sep)||!fs.existsSync(f)){res.statusCode=404;return res.end();}res.setHeader('Content-Type',f.endsWith('.js')?'text/javascript':f.endsWith('.css')?'text/css':f.endsWith('.webp')?'image/webp':'application/octet-stream');fs.createReadStream(f).pipe(res);});
(async()=>{await new Promise(r=>server.listen(0,'127.0.0.1',r));const browser=await chromium.launch({headless:true,executablePath:process.env.CHROMIUM_PATH||chromium.executablePath(),args:['--no-sandbox']});
try{const page=await browser.newPage();const errors=[];page.on('pageerror',e=>errors.push(e.message));await page.goto('http://127.0.0.1:'+server.address().port);await page.click('#open');await page.click('[data-action=new]');await page.fill('#iouPhone','0123456789');await page.click('[data-action=lookup]');await page.waitForSelector('#iouFound:has-text("Kai")');await page.fill('#iouReason','Game night');await page.check('#iouShare');
const sign=async()=>{await page.locator('canvas.iou-sign').scrollIntoViewIfNeeded();const b=await page.locator('canvas.iou-sign').boundingBox();await page.mouse.move(b.x+30,b.y+30);await page.mouse.down();await page.mouse.move(b.x+110,b.y+50,{steps:8});await page.mouse.up();};
await sign();await page.click('[data-action=submit]');await page.waitForSelector('[data-record]');await page.click('[data-close]');await page.evaluate(()=>window.actor={id:'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb'});await page.click('#open');await page.click('[data-record]');await sign();await page.check('#iouShare');await page.click('[data-action=accept]');await page.waitForSelector('[data-record]');await page.click('[data-record]');await page.waitForSelector('#iouCard');await page.waitForSelector('[data-action=download]');assert.deepEqual(errors,[]);
await page.click('[data-close]');await page.evaluate(()=>{window.mode='guest';window.rows=[];});await page.click('#open');await page.waitForSelector('.iou-note:has-text("仅适用于本场保存")');assert.equal(await page.locator('[data-action=nickname]').count(),0);await page.click('[data-action=new]');await page.selectOption('#iouTarget','bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb');assert.equal(await page.locator('#iouPhone').count(),0);
console.log('PASS member signing, confirmation, card render, guest group and login restrictions');
}finally{await browser.close();server.close();}})().catch(e=>{console.error(e);server.close();process.exitCode=1;});
