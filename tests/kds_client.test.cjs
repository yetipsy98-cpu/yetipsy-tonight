const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const root=path.join(__dirname,'..');
const js=fs.readFileSync(path.join(root,'play/pos/pos.js'),'utf8');

test('all work entry points expose one KDS and one open-tab window',()=>{
 const html=fs.readFileSync(path.join(root,'play/admin/pos/index.html'),'utf8');
 for(const id of ['tab-orders','kdsBoard','storeBoxOrderQueue','activeList','tab-unpaid','unpaidList','checkoutPayNow','checkoutPayLater'])assert.match(html,new RegExp(`id="${id}"`),id);
 assert.match(html,/待出品/);assert.match(html,/已出品/);assert.match(html,/后付 \/ 挂单/);
 for(const role of ['pos','owner','staff','cashier'])assert(fs.readFileSync(path.join(root,`play/${role}/index.html`),'utf8').includes('admin/pos/'),role+' alias route');
});

test('KDS and settlement queues are separated by order state',()=>{
 assert.match(js,/!\['pending','approved'\]\.includes\(row\.backdate_approval_status\)/);
 assert.match(js,/row\.backdate_approval_status==='approved'&&!!row\.backdate_collected_at/);
 assert.match(js,/!\['awaiting_payment','rejected'\]\.includes\(row\.backdate_approval_status\)/);
 assert.match(js,/function productionItems\(row\)/);assert.match(js,/if\(item\.name==='Freeflow Male'\|\|item\.name==='Freeflow Female'\|\|state\.catalog\.some/);
 assert.match(js,/if\(item\.store_box_item\)\{const prep=row\.package_preps/);
 assert.match(js,/yt_pos_kds_package_preps/);
 assert.match(js,/已进入 KDS/);
 assert.match(js,/function unpaidRows\(\)[^]*?row\.payment_status==='unpaid'/);
 assert.match(js,/renderKdsOrder/);
 assert.match(js,/目前没有待付款挂单/);
 assert.match(js,/yt_pos_create_order_with_rewards_v4/);
 assert.match(js,/p_checkout_mode:/);
});

test('Cashier KDS announces all origins except this Cashier account own order',()=>{
 assert.match(js,/row\.created_by===state\.authUserId/);
 assert.match(js,/row=>!state\.seenKds\.has\(row\.id\)/);
 assert.match(js,/Staff 待审核订单/);
 assert.match(js,/吧台新增/);
 assert.match(js,/ping\('approval'\)/);
 assert.match(js,/ping\('kds'\)/);
 assert.match(js,/announceNewOrder\(\)\{if\(state\.identity\?\.role!=='cashier'\)return;/);
});