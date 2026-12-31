const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const pos=fs.readFileSync('play/pos/pos.js','utf8');
const snippet=pos.slice(pos.indexOf('const orderScopeFlights='),pos.indexOf(' function refreshOrders(',pos.indexOf('const orderScopeFlights=')));
(async()=>{
 let calls=0,resolve;
 const db={rpc:()=>{calls++;return new Promise(r=>{resolve=r;});}};
 const ctx=vm.createContext({db,Promise,Map});vm.runInContext(snippet,ctx);
 const a=vm.runInContext("readOrderScope('active')",ctx),b=vm.runInContext("readOrderScope('active')",ctx);
 assert.equal(a,b);assert.equal(calls,1);resolve({data:[]});await a;
 const c=vm.runInContext("readOrderScope('active',true)",ctx);assert.equal(calls,2);resolve({data:[]});await c;
 assert.match(pos,/Promise\.allSettled\(calls\.map\(unpackPromise\)\)/);
 assert.match(pos,/orderReadRetryAt=Date\.now\(\)\+Math\.min/);
 assert.match(pos,/if\(!state\.businessDay\|\|!state\.catalogReady\)/);
 console.log('PASS POS read sharing and recovery guards');
})().catch(e=>{console.error(e);process.exitCode=1;});
