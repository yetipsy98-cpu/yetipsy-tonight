import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createSyncReads,readRpc} from '../play/pos/sync-reads.mjs';
import {createWorkspaceLiveRefresh} from '../play/pos/live-refresh.mjs';
const turn=()=>new Promise(resolve=>setImmediate(resolve));
test('polls share flights, events request one trailing read, and disconnected intervals adapt',async()=>{
 let time=0,count=0,release;
 const sync=createSyncReads({now:()=>time});
 const read=async()=>{count++;if(count===1)await new Promise(r=>release=r);};
 const first=sync.request('orders',read,{interval:60000});
 await turn();
 for(let i=0;i<100;i++)assert.equal(sync.request('orders',read,{urgent:true}),first);
 release();await first;assert.equal(count,2);
 time=16000;await sync.request('orders',read,{interval:60000});assert.equal(count,2);
 await sync.request('orders',read,{interval:15000});assert.equal(count,3);
});
test('failed reads back off, including events, and recover after retry',async()=>{
 let time=0,count=0,errors=0;
 const sync=createSyncReads({now:()=>time,onError:()=>errors++});
 const read=async()=>{if(++count<3)throw Error('offline');};
 await sync.request('x',read);await sync.request('x',read,{urgent:true});assert.equal(count,1);
 time=5000;await sync.request('x',read);assert.equal(count,2);
 time=15000;await sync.request('x',read);assert.equal(count,3);assert.equal(errors,2);
});
test('read timeout supplies an abort signal',async()=>{
 const db={rpc:()=>({abortSignal:signal=>new Promise(resolve=>signal.addEventListener('abort',()=>resolve({error:'aborted'})))})};
 assert.deepEqual(await readRpc(db,'read',{},5),{error:'aborted'});
});
test('connection health tracks subscription status and clears on stop',()=>{
 let status;const db={channel:()=>({on(){return this;},subscribe(fn){status=fn;return this;}}),removeChannel:()=>Promise.resolve()};
 const live=createWorkspaceLiveRefresh({db,readers:{orders:()=>{}},isVisible:()=>true,retryDelay:60000});
 live.start();assert.equal(live.isConnected('orders'),false);
 status('SUBSCRIBED');assert.equal(live.isConnected('orders'),true);
 status('TIMED_OUT');assert.equal(live.isConnected('orders'),false);
 live.stop();status('SUBSCRIBED');assert.equal(live.isConnected('orders'),false);
});
