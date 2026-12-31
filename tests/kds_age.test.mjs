import {test} from 'node:test';
import assert from 'node:assert/strict';
import {kdsAge,updateKdsAges} from '../play/pos/kds-age.mjs';
const start='2026-12-31T02:00:00Z',at=Date.parse(start);
test('uses the configured threshold and reports total waiting minutes',()=>{
 assert.deepEqual(kdsAge(start,5,at+299999),{overdue:false,minutes:4});
 assert.deepEqual(kdsAge(start,5,at+300000),{overdue:true,minutes:5});
 assert.deepEqual(kdsAge(start,10,at+32*60000),{overdue:true,minutes:32});
 assert.equal(kdsAge(start,40,at+32*60000).overdue,false);
 assert.equal(kdsAge('invalid',5,at).overdue,false);
 assert.equal(kdsAge(start,5,at-1).overdue,false);
});
test('adds and removes the card badge without replacing the ticket',()=>{
 let badge=null,overdue=false;
 const card={dataset:{kdsStart:start},classList:{toggle(_name,value){overdue=value}},querySelector(){return badge},
  ownerDocument:{createElement(){return {textContent:'',setAttribute(){},remove(){badge=null}}}}};
 const table={after(element){badge=element}};
 card.querySelector=(selector)=>selector==='.kds-age-badge'?badge:{querySelector:()=>table};
 const root={querySelectorAll:()=>[card]};
 updateKdsAges(root,5,at+6*60000);assert.equal(overdue,true);assert.equal(badge.textContent,'已等 6 分钟');
 updateKdsAges(root,5,at+7*60000);assert.equal(badge.textContent,'已等 7 分钟');
 updateKdsAges(root,10,at+7*60000);assert.equal(overdue,false);assert.equal(badge,null);
});
