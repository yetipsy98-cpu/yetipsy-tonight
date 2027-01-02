const {test}=require('node:test'),assert=require('node:assert/strict'),fs=require('node:fs');
const read=p=>fs.readFileSync(p,'utf8');
test('Last Call enforces independent group cap and one use in the database',()=>{
 const sql=read('supabase/migrations/20270101073650_freeflow_last_call.sql');
 assert.match(sql,/if lc and total>s.capacity then raise exception 'freeflow_last_call_limit'/);
 assert.match(sql,/yt_ff_last_call_uses \(\s*session_id uuid primary key/);
 assert.match(sql,/if lc then counts_quota:=false;cross_package:=false/);
 assert.match(sql,/if not owner and exists\(select 1 from private.yt_ff_last_call_uses/);
 assert.match(sql,/select \* into first[\s\S]*?if found then[\s\S]*?freeflow_last_call_used/);
 assert.match(sql,/if lc and not private.yt_ff_last_call_available/);
 assert.match(sql,/private.yt_pos_work_cashier\(\)/);
});
test('Last Call uses existing POS entry and preserves Owner ordering',()=>{
 const ui=read('play/pos/freeflow.js'),cart=read('play/pos/freeflow-independent.js');
 assert.match(ui,/!isOwner\(\)&&!!s.last_call_available/);
 assert.match(cart,/lastCall\?Number\(info.capacity\)/);
 assert.match(cart,/last_call:lastCall/);
 assert.match(read('play/admin/pos/index.html'),/pos\.js\?v=20270102-ff-note-hint-v1/);
});
class Element{
 constructor(){this.children=[];this.attrs={};}
 append(...x){this.children.push(...x);}
 setAttribute(k,v){this.attrs[k]=v;}
 querySelector(){return {after:x=>this.inserted=x};}
}
test('enabling requires two confirmations and a server challenge',async()=>{
 const {mountLastCallControl}=await import('../play/pos/freeflow-last-call.js');
 const originalDoc=global.document,originalConfirm=global.confirm;
 try{
  global.document={createElement:()=>new Element(),createTextNode:s=>s};
  for(const answers of [[false],[true,false],[true,true]]){
   const root=new Element(),calls=[];let i=0,renders=0;
   global.confirm=()=>answers[i++];
   mountLastCallControl(root,{last_call:{enabled:false,used:false},sessions:[]},{
    rpc:async(a,d)=>{calls.push([a,d]);return {token:'challenge'};},
    render:async()=>renders++,guard:fn=>fn
   });
   const host=root.inserted,button=host.children[0].children[1];await button.onclick();
   assert.deepEqual(calls.map(x=>x[0]),answers.length===1?[]:answers[1]?['last_call_prepare','last_call_enable']:['last_call_prepare']);
   if(answers[1]){assert.deepEqual(calls[1][1],{token:'challenge'});assert.equal(renders,1);}
  }
 }finally{if(originalDoc===undefined)delete global.document;else global.document=originalDoc;if(originalConfirm===undefined)delete global.confirm;else global.confirm=originalConfirm;}
});
