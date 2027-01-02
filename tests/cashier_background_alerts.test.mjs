import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const pos=readFileSync('play/pos/pos.js','utf8');
const kds=readFileSync('play/pos/kds-multi.mjs','utf8');
const html=readFileSync('play/admin/pos/index.html','utf8');
const css=readFileSync('play/pos/console.css','utf8');
test('operational audio is restricted to the independent cashier account',()=>{
 assert.match(pos,/const cashierAudio=\(\)=>state\.identity\?\.role==='cashier'&&!isOwner\(\)&&!limitedRole\(\)/);
 assert.match(pos,/function ping\(kind='kds'\)\{if\(!cashierAudio\(\)\)return/);
 assert.match(pos,/queueVoice:item=>cashierAudio\(\)&&voiceQueue\.enqueue/);
 assert.match(pos,/canAnnounce:cashierAudio/);
});
test('cashier alerts run outside the KDS tab while ordinary refresh retains its schedule',()=>{
 assert.match(kds,/function tick\(\)\{if\(isActive\(\)\)updateReminders\(\)/);
 assert.match(kds,/data\.overdue_repeat_seconds,canAnnounce\(\)/);
 assert.match(pos,/if\(cashierAudio\(\)\)\{\s*syncRead\('cashier-alerts',[\s\S]*?pollCashierOrderAlerts\(\)/);
 assert.match(pos,/state.currentTab==='orders'\|\|cashierAudio\(\)/);
 assert.match(pos,/if\(!schedule\|\|!isRefreshWindowOpen\(schedule,new Date\(\)\)\)return/);
});
test('bar focus hides only navigation and retains an exit button',()=>{
 assert.match(html,/id="focusKds"/);
 assert.match(css,/body\.bar-focus #nav,body\.bar-focus #orderTabs\{display:none!important\}/);
 assert.match(pos,/classList\.toggle\('bar-focus',barFocus&&tab==='orders'\)/);
});
