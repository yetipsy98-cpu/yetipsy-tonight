import {test} from 'node:test';
import assert from 'node:assert/strict';
import {multiKdsGroups} from '../play/pos/kds-multi.mjs';
import {compareKdsTimes,sortKdsBoard} from '../play/pos/kds-order.mjs';
const time=m=>'2026-12-31T10:'+String(m).padStart(2,'0')+':00Z';
test('all sources follow order time in multi-account mode',()=>{
 const targets=[['freeflow',4],['order',1],['storebox',2],['order',5]].map(([kind,m],i)=>({kind,parent:String(i),target:String(i),created_at:time(m),units:[{cup:1,state:'pending'}]}));
 assert.deepEqual(multiKdsGroups({targets}).map(c=>c.key),['order:1','storebox:2','freeflow:0','order:3']);
});
test('group time is the earliest remaining request and unknown times go last',()=>{
 const targets=[{kind:'freeflow',parent:'a',target:'1',created_at:time(4),units:[{cup:1,state:'pending'}]},{kind:'freeflow',parent:'a',target:'2',created_at:time(1),units:[{cup:1,state:'pending'}]},{kind:'order',parent:'b',target:'3',created_at:time(2),units:[{cup:1,state:'pending'}]}];
 assert.deepEqual(multiKdsGroups({targets}).map(c=>c.key),['freeflow:a','order:b']);
 assert(compareKdsTimes('invalid',time(1))>0);
});
test('legacy grid orders mixed cards without moving event-bound elements',()=>{
 const cards=[4,1,3,2].map(m=>({dataset:{kdsStart:time(m)},style:{}}));
 sortKdsBoard({querySelectorAll:()=>cards});
 assert.deepEqual(cards.map(c=>c.style.order),['3','0','2','1']);
});
