const {JSDOM}=require('jsdom'),assert=require('node:assert/strict');
(async()=>{
 const dom=new JSDOM('<div id="kdsBoard"></div><div id="kdsModeControls"></div>',{url:'https://example.test/',pretendToBeVisual:true});
 for(const k of ['window','document','sessionStorage'])global[k]=dom.window[k];
 const originalInterval=global.setInterval;global.setInterval=()=>1;
 const {createMultiKds}=await import('../play/pos/kds-multi.mjs');
 const targets=['a','b'].map((target,i)=>({kind:'freeflow',target,parent:'batch',order_no:'YT1',table_label:'A1',name:'Drink '+target,created_at:'2026-12-31T12:00:00Z',units:[{cup:1,state:'pending',detail:{name:'Drink '+target}}]}));
 const calls=[];let firstResolve,first=true,holdSnapshot=false,snapshotResolve;
 const db={rpc:async(_name,{p_action:a,p_data:d})=>{
  calls.push({a,d:structuredClone(d)});
  if(a==='snapshot'){
   const response={data:{enabled:true,version:1,actor:'cashier',can_manage:true,targets:structuredClone(targets)}};
   if(holdSnapshot){holdSnapshot=false;return await new Promise(r=>{snapshotResolve=()=>r(response);});}
   return response;
  }
  if(a==='claim'&&d.items[0].target==='a'&&first){first=false;return await new Promise(r=>{firstResolve=r;});}
  if(a==='claim'){targets.find(t=>t.target===d.items[0].target).units[0].state='claimed';targets.find(t=>t.target===d.items[0].target).units[0].owner='cashier';}
  return {data:{ok:true,boxes:[]}};
 }};
 const wait=async fn=>{for(let i=0;i<300;i++){if(fn())return;await new Promise(r=>setTimeout(r,2));}throw Error('timeout');};
 const q=s=>document.querySelector(s),lines=()=>[...document.querySelectorAll('.kds-multi-line')];
 const ui=createMultiKds({db,getActor:()=> 'cashier',isActive:()=>true,isKdsVisible:()=>true,notice(){},onChanged:()=>new Promise(()=>{})});
 ui.start();await wait(()=>lines().length===2);
 lines()[0].querySelector('[data-kds-op=claim]').click();await wait(()=>firstResolve);
 assert(lines()[0].querySelector('[data-kds-op]').disabled);
 assert(!lines()[1].querySelector('[data-kds-op]').disabled,'another cup stays usable');
 holdSnapshot=true;const staleRead=ui.refresh(true);await wait(()=>snapshotResolve);
 lines()[1].querySelector('[data-kds-op=claim]').click();
 await wait(()=>lines()[1]?.classList.contains('is-mine'));
 snapshotResolve();await staleRead;
 assert(lines()[1].classList.contains('is-mine'),'stale snapshot cannot undo a confirmed claim');
 firstResolve({error:{code:'57014',message:'statement timeout'}});
 await wait(()=>q('[data-kds-retry]')&&!q('[data-kds-retry]').disabled);
 assert(lines()[0].querySelector('[data-kds-op]').disabled,'uncertain cup remains locked');
 assert(!lines()[1].querySelector('[data-kds-op]').disabled,'confirmed cup remains usable');
 const saved=JSON.parse(sessionStorage.getItem('yt-kds-operation:cashier'));assert.equal(saved.length,1);
 q('[data-kds-retry]').click();await wait(()=>!q('[data-kds-retry]')&&lines().every(x=>x.classList.contains('is-mine')));
 const a=calls.filter(c=>c.a==='claim'&&c.d.items[0].target==='a');assert.equal(a.length,2);assert.equal(a[0].d.request_id,a[1].d.request_id);
 assert.equal(sessionStorage.getItem('yt-kds-operation:cashier'),null);
 ui.clear();global.setInterval=originalInterval;dom.window.close();
 console.log('PASS independent cups, immediate confirmed state, timeout recovery and exact retry');
})().catch(e=>{console.error(e);process.exitCode=1;});
