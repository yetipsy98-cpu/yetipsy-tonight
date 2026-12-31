import {renderIouCard} from '../member-iou.js?v=20261231-iou-v1';
const esc=v=>String(v??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const labels={pending:'待确认',active:'已确认',settled:'已销账',rejected:'已拒绝',cancelled:'已取消'};
const date=v=>v?new Intl.DateTimeFormat('zh-CN',{timeZone:'Asia/Kuala_Lumpur',dateStyle:'short',timeStyle:'short'}).format(new Date(v)):'—';
export function createIouAdmin({db,root,isOwner,notice}){
 const href=new URL('../member-iou.css?v=20261231-iou-v1',import.meta.url).href;
 if(![...document.querySelectorAll('link[rel=stylesheet]')].some(x=>x.href===href)){const link=document.createElement('link');link.rel='stylesheet';link.href=href;document.head.append(link);}
 let epoch=0,offset=0,rows=[];
 const rpc=async(action,data={})=>{if(!isOwner())throw Error('仅限 Owner 查看');const r=await db.rpc('yt_member_iou',{p_action:action,p_data:data,p_credential:null});if(r.error)throw Error(r.error.message);return r.data;};
 async function detail(id){const ticket=++epoch;try{const r=await rpc('admin_get',{id});if(ticket!==epoch||!isOwner())return;
  root.innerHTML='<p class="kicker">IOU AGREEMENT</p><h3>'+esc(r.debtor_name+' → '+r.creditor_name)+'</h3><p>'+esc(labels[r.status]||r.status)+' · '+esc(date(r.created_at))+'</p><p>'+esc(r.reason)+'</p><p>'+esc(r.remaining+' / '+r.quantity)+' 杯</p><div class="iou-admin-card"></div><button type="button" data-back>返回列表</button>';
  root.querySelector('[data-back]').onclick=()=>load(offset);
  const canvas=await renderIouCard(r);if(ticket===epoch&&root.isConnected){canvas.style.cssText='display:block;width:min(100%,380px);height:auto;margin:12px auto';root.querySelector('.iou-admin-card')?.append(canvas);}
 }catch(e){if(ticket===epoch)notice(e.message||'加载失败',true);}}
 async function load(start=0){const ticket=++epoch;offset=start;root.textContent='正在读取酒债凭证…';try{const data=await rpc('admin_list',{offset:start});if(ticket!==epoch||!isOwner())return;rows=data;
  root.innerHTML='<p class="kicker">MEMBER ENTERTAINMENT</p><h3>酒债凭证记录</h3><p class="muted">仅供查看，不计入经营报表。</p><div class="iou-admin-list">'+(rows.length?rows.map((r,i)=>'<button type="button" class="quiet" data-row="'+i+'"><strong>'+esc(r.debtor_name+' → '+r.creditor_name)+'</strong><span>'+esc(labels[r.status]||r.status)+' · '+esc(r.remaining)+' 杯 · '+esc(date(r.created_at))+'</span></button>').join(''):'<p>暂无记录</p>')+'</div><div class="action-row"><button type="button" class="quiet" data-prev '+(start===0?'disabled':'')+'>上一页</button><button type="button" class="quiet" data-next '+(rows.length<50?'disabled':'')+'>下一页</button><button type="button" class="quiet" data-refresh>刷新</button></div>';
  root.querySelectorAll('[data-row]').forEach(b=>b.onclick=()=>detail(rows[Number(b.dataset.row)].id));
  root.querySelector('[data-prev]').onclick=()=>load(Math.max(0,start-50));root.querySelector('[data-next]').onclick=()=>load(start+50);root.querySelector('[data-refresh]').onclick=()=>load(start);
 }catch(e){if(ticket===epoch){root.textContent='读取失败，请重新打开。';notice(e.message||'加载失败',true);}}}
 return {load,cancel(){epoch++;root.replaceChildren();}};
}
