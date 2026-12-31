import {test} from 'node:test';
import assert from 'node:assert/strict';
import {mountFreeflowReturnReport} from '../play/pos/freeflow-return-report.js';
function fixture(result,error=null){
 const prev={},next={},button={},body={querySelector:s=>s.includes('prev')?prev:next};
 const root={isConnected:true,querySelector:s=>s.includes('load')?button:body};
 const calls=[],notices=[];
 const db={async rpc(name,args){calls.push({name,args});return {data:result,error}}};
 mountFreeflowReturnReport(root,{db,start:'2026-12-01',end:'2026-12-31',notice:(...args)=>notices.push(args)});
 return {root,button,body,prev,next,calls,notices};
}
const tick=()=>new Promise(resolve=>setImmediate(resolve));
test('only calculates on request and renders rates, history and unassigned counts',async()=>{
 const f=fixture({people:2,returning:1,first:1,members:1,guests:1,member_returning:1,guest_returning:0,
 avg_sessions:1.5,avg_gap:7,unbound_seats:3,unassigned_cups:4,cohort_mature:0,cohort_returned:0,cohort_observing:1,
 monthly:[{month_day:'2026-12-01',people:2,is_returning:1}],packages:[],
 details:[{name:'<客人>',type:'会员',returning:true,sessions:2,lifetime_sessions:2,cups:5,first:'2026-12-01',last:'2026-12-08',history:[]}]});
 assert.equal(f.calls.length,0);f.button.onclick();await tick();
 assert.equal(f.calls[0].name,'yt_freeflow_return_report');
 assert.equal(f.calls[0].args.p_start,'2026-12-01');
 assert.match(f.body.innerHTML,/50.0%/);assert.match(f.body.innerHTML,/&lt;客人&gt;/);
 assert.match(f.body.innerHTML,/未绑定名额 3/);assert.match(f.body.innerHTML,/30 天内回访率/);
});
test('errors can be retried',async()=>{
 const f=fixture(null,{message:'owner_only'});f.button.onclick();await tick();
 assert.equal(f.button.disabled,false);assert.match(f.notices[0][0],/Owner/);
});
