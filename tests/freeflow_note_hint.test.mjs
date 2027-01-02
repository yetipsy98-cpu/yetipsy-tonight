import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read=p=>readFileSync(new URL('../'+p,import.meta.url),'utf8');
test('FreeFlow order guidance is a placeholder and preserves entered notes',()=>{
 const customer=read('play/customer-freeflow.js'),work=read('play/pos/freeflow-independent.js');
 assert.match(customer,/placeholder="\$\{esc\(language\(\)===/);
 assert.match(customer,/配方固定，您的特别要求我们会尽力满足/);
 assert.match(work,/placeholder="配方固定，您的特别要求我们会尽力满足/);
 assert.match(work,/note:note\.trim\(\)/);
 assert.match(read('play/freeflow.css'),/\.ff-note-field textarea::placeholder/);
});
