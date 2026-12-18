const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const source=fs.readFileSync(require('node:path').join(__dirname,'../play/pos/reservation.js'),'utf8');

test('reservation workspace keeps scan as the first active tab and separates the three work areas',()=>{
 assert.match(source,/<nav class="reservation-tabs" role="tablist"/);
 assert.match(source,/data-r-tab="scan" aria-selected="true">扫码/);
 assert.match(source,/data-r-tab="booking" aria-selected="false">预约/);
 assert.match(source,/data-r-tab="records" aria-selected="false">记录/);
 for(const pane of ['scan','booking','records'])assert.match(source,new RegExp(`data-r-pane="${pane}"`));
});

test('reservation offers follow the reservation date and check-in continues through the existing order opener',()=>{
 assert.match(source,/refreshOfferOptions\(e\.target\.value\)/);
 assert.match(source,/yt_pos_reservation_offer_list/);
 assert.match(source,/localParts\(r\.reservation_at\)\.date/);
 assert.match(source,/yt_pos_reservation_lookup/);
 assert.match(source,/yt_pos_reservation_open/);
 assert.match(source,/onOpenOrder\?\.\(result\.order_id\)/);
 assert.match(source,/yt_pos_reservation_cancel/);
});
