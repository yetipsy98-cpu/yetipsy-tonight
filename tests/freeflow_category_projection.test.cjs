const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const sql=fs.readFileSync(path.join(__dirname,'../supabase/migrations/20261218041317_freeflow_customer_menu_categories.sql'),'utf8');

test('FreeFlow category projection changes only customer menu reads',()=>{
 assert.match(sql,/private\.yt_freeflow_core_before_feedback\(p_actor, p_guest, p_action, p_data\)/);
 assert.match(sql,/IF p_action = 'mine' AND jsonb_typeof\(result\) = 'array' THEN/);
 assert.match(sql,/product\.value\s*\|\|\s*jsonb_build_object\(\s*'category',\s*coalesce\(nullif\(btrim\(p\.category\), ''\), '未分类'\)\s*\)/);
 assert.doesNotMatch(sql,/\b(?:INSERT\s+INTO|UPDATE\s+public\.|DELETE\s+FROM|DROP\s+TABLE|TRUNCATE|ALTER\s+TABLE)\b/i);
});
