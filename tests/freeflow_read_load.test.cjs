const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const read=p=>fs.readFileSync(path.join(__dirname,'..',p),'utf8');
test('FreeFlow uses shared reads and bounded polling',()=>{
 const source=read('play/customer-freeflow.js');
 assert.match(source,/mineFlights\.has\(key\)/);
 assert.match(source,/shopVisible\(\)/);
 assert.match(source,/scheduleRefresh\(delay=tab==='history'\?60000:12000\)/);
 assert.match(source,/yt_freeflow_request_status/);
 assert.match(source,/checkOrderResult\(draft\)/);
});
test('FreeFlow and POS entry points load the updated assets',()=>{
 assert.match(read('play/app.js'),/customer-freeflow\.js\?v=20270101-freeflow-read-load-v1/);
 assert.match(read('play/index.html'),/app\.js\?v=20270101-freeflow-read-load-v1/);
 assert.match(read('play/admin/pos/index.html'),/pos\.js\?v=20270101-freeflow-read-load-v1/);
});
