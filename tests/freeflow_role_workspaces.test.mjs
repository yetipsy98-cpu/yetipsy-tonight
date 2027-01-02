import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {workCardState,renderWorkBoard} from '../play/pos/freeflow-work-board.mjs';

const now=Date.parse('2027-01-02T12:00:00Z');
const card={id:'session',order_id:'order',order_no:'123',name:'FreeFlow',table_label:'T1',status:'active',
 starts_at:'2027-01-02T11:00:00Z',ends_at:'2027-01-02T13:00:00Z',capacity:4,bound_count:2,pending_cups:1,balance:45};
test('active, future and Last Call cards retain distinct actions',()=>{
 assert.deepEqual(workCardState(card,now),{live:true,ordering:true,lastCall:false,waiting:false,canBind:true});
 assert.equal(workCardState({...card,starts_at:'2027-01-02T12:30:00Z'},now).waiting,true);
 const expired={...card,ends_at:'2027-01-02T11:30:00Z',last_call_available:true};
 assert.deepEqual(workCardState(expired,now),{live:true,ordering:false,lastCall:true,waiting:false,canBind:false});
 assert.equal(workCardState({...expired,last_call_used_at:'2027-01-02T12:00:00Z'},now).live,false);
 assert.equal(workCardState({...expired,status:'closed'},now).live,false);
});

// Inspect rendered controls without requiring a browser or a DOM dependency.
function render(cashier){
 const list={innerHTML:'',querySelectorAll:()=>[]};
 const search={};
 const root={innerHTML:'',querySelector:s=>s==='.ff-role-cards'?list:s==='[data-work-search]'?search:{append(){}},querySelectorAll:()=>[]};
 renderWorkBoard(root,{cashier,sessions:[{...card,starts_at:new Date(Date.now()-60000).toISOString(),ends_at:new Date(Date.now()+60000).toISOString()}],unbound_orders:[]},
  {state:{filter:'live',query:''},onAction:()=>{}});
 return root.innerHTML+list.innerHTML;
}
test('staff gets operational actions while cashier also gets payment and management controls',()=>{
 const staff=render(false),cashier=render(true);
 for(const html of [staff,cashier]){
  assert.match(html,/data-work-action="billing"/);
  assert.match(html,/data-work-action="order"/);
  assert.match(html,/data-work-action="code"/);
 }
 for(const action of ['payment','table','time','history','new']){
  assert.doesNotMatch(staff,new RegExp('data-work-action="'+action+'"'));
  assert.match(cashier,new RegExp('data-work-action="'+action+'"'));
 }
 assert.doesNotMatch(staff,/整单待收|待收款单/);
 assert.match(cashier,/整单待收/);
});
test('privileged board stays private and upgrade requires authenticated work staff',()=>{
 const migration=readFileSync(new URL('../supabase/migrations/20270102075614_freeflow_role_workspaces.sql',import.meta.url),'utf8');
 const wrapper=readFileSync(new URL('../supabase/migrations/20270102075813_freeflow_work_board_invoker.sql',import.meta.url),'utf8');
 assert.match(migration,/p_actor IS DISTINCT FROM auth\.uid\(\) OR NOT coalesce\(private\.yt_pos_work_staff\(\),false\)/);
 assert.match(migration,/IF auth\.uid\(\) IS NULL OR NOT coalesce\(private\.yt_pos_work_staff\(\),false\)/);
 assert.match(migration,/CASE WHEN cashier THEN greatest/);
 assert.match(wrapper,/SET SCHEMA private/);
 assert.match(wrapper,/SECURITY INVOKER/);
 assert.match(wrapper,/FROM PUBLIC, anon/);
});
