-- Owner-only controls for assisted FreeFlow group orders.
begin;
alter table public.yt_freeflow_requests
 add column counts_toward_quota boolean not null default true,
 add column owner_package_product_id uuid references public.yt_freeflow_packages(product_id);

-- Existing Owner-special pending cups default to quota-exempt, matching the new switch default.
update public.yt_freeflow_requests set counts_toward_quota=false where owner_override and status='pending';

create or replace function private.yt_ff_group_order(p_actor uuid,p_guest boolean,p_staff boolean,d jsonb) returns jsonb language plpgsql set search_path='' as $$
declare s public.yt_freeflow_sessions%rowtype;m public.yt_freeflow_members%rowtype;o public.yt_member_orders%rowtype;
 cfg public.yt_play_upgrade_settings%rowtype;product public.yt_shop_products%rowtype;j jsonb;items jsonb:=d->'items';
 req uuid;first public.yt_freeflow_requests%rowtype;payload jsonb;legacy_payload jsonb;qty integer;total integer:=0;n integer:=0;cup_id uuid;ids jsonb:='[]';owner boolean:=false;counts_quota boolean:=true;cross_package boolean:=false;package_id uuid;lat float8;lng float8;distance_m float8;
begin
 if p_actor is null or p_guest is null or p_staff is null then raise exception 'not_authenticated';end if;
 if p_staff then
  if p_guest or p_actor is distinct from auth.uid() or not private.yt_pos_work_staff() then raise exception 'staff_only';end if;
  owner:=private.yt_work_owner();
  if owner then
   if d?'consume_quota' and d->>'consume_quota' not in('true','false') then raise exception 'invalid_freeflow_batch';end if;
   if d?'cross_package' and d->>'cross_package' not in('true','false') then raise exception 'invalid_freeflow_batch';end if;
   counts_quota:=coalesce((d->>'consume_quota')::boolean,false);cross_package:=coalesce((d->>'cross_package')::boolean,false);
  end if;
  select * into s from public.yt_freeflow_sessions where id=(d->>'session_id')::uuid for update;
 else
  select * into m from public.yt_freeflow_members where id=(d->>'member_id')::uuid and coalesce(customer_id,guest_id)=p_actor;
  if not found then raise exception 'freeflow_member_missing';end if;
  select * into s from public.yt_freeflow_sessions where id=m.session_id for update;
 end if;
 if s.id is null then raise exception 'freeflow_session_missing';end if;
 req:=(d->>'request_id')::uuid;
 if req is null or items is null or jsonb_typeof(items)<>'array' or jsonb_array_length(items) not between 1 and 100 or char_length(coalesce(d->>'note',''))>160 then raise exception 'invalid_freeflow_batch';end if;
 legacy_payload:=jsonb_build_object('actor',p_actor,'guest',p_guest,'staff',p_staff,'session',s.id,'items',items,'note',btrim(coalesce(d->>'note','')));
 payload:=case when p_staff then legacy_payload||jsonb_build_object('consume_quota',counts_quota,'cross_package',cross_package) else legacy_payload end;
 select * into first from public.yt_freeflow_requests where request_id=md5(req::text||':1')::uuid;
 if found then
  if first.batch_payload is distinct from payload and not (p_staff and first.batch_payload=legacy_payload) and not (not p_staff and first.session_id=s.id and first.submitted_member_id=m.id and first.batch_payload=jsonb_build_object('member_id',m.id,'items',items,'note',btrim(coalesce(d->>'note','')),'actor',p_actor,'guest',p_guest)) then raise exception 'request_conflict';end if;
  return jsonb_build_object('id',first.id,'idempotent',true);
 end if;
 select * into o from public.yt_member_orders where id=s.order_id;
 if o.status in('pending','cancelled','refunded') or o.payment_status='refunded' or o.cancel_after_refund or o.backdate_approval_status='pending' then raise exception 'freeflow_order_invalid';end if;
 if s.status<>'active' or (not p_staff and m.status<>'active') or (not owner and (clock_timestamp()<s.starts_at or clock_timestamp()>=s.ends_at)) then raise exception 'freeflow_unavailable';end if;
 if not exists(select 1 from public.yt_freeflow_menus where id=s.menu_id and active) then raise exception 'freeflow_unavailable';end if;
 if not p_staff then
  select * into cfg from public.yt_play_upgrade_settings where id;
  if cfg.freeflow_gps_required then
   lat:=(d->>'lat')::float8;lng:=(d->>'lng')::float8;
   if cfg.bell_lat is null or cfg.bell_lng is null then raise exception 'bell_disabled';end if;
   if lat is null or lng is null or lat not between -90 and 90 or lng not between -180 and 180 then raise exception 'location_required';end if;
   distance_m:=6371000*2*asin(least(1,sqrt(power(sin(radians(lat-cfg.bell_lat)/2),2)+cos(radians(cfg.bell_lat))*cos(radians(lat))*power(sin(radians(lng-cfg.bell_lng)/2),2))));
   if distance_m>cfg.bell_radius_m then raise exception 'outside_service_area';end if;
  end if;
 end if;
 for j in select value from jsonb_array_elements(items) loop
  if jsonb_typeof(j)<>'object' or coalesce(j->>'quantity','')!~'^[0-9]{1,3}$' then raise exception 'invalid_freeflow_batch';end if;
  qty:=(j->>'quantity')::integer;
  if qty not between 1 and 500 then raise exception 'invalid_freeflow_batch';end if;total:=total+qty;
 end loop;
 if total>500 or (counts_quota and total+(select count(*) from public.yt_freeflow_requests where session_id=s.id and status='pending' and counts_toward_quota)>s.capacity) then raise exception 'freeflow_group_full';end if;
 for j in select value from jsonb_array_elements(items) loop
  package_id:=case when owner and cross_package then nullif(j->>'package_product_id','')::uuid else s.package_product_id end;
  if owner and cross_package and package_id is not null then
   select p.* into product from public.yt_freeflow_packages fp join public.yt_freeflow_menus fm on fm.id=fp.menu_id and fm.active join public.yt_freeflow_menu_items mi on mi.menu_id=fp.menu_id join public.yt_shop_products p on p.id=mi.product_id where fp.product_id=package_id and fp.active and p.id=(j->>'product_id')::uuid and p.active and p.is_drink;
  else
   select p.* into product from public.yt_shop_products p join public.yt_freeflow_menu_items mi on mi.product_id=p.id where mi.menu_id=s.menu_id and p.id=(j->>'product_id')::uuid and p.active and p.is_drink;
   if owner and cross_package then package_id:=s.package_product_id;end if;
  end if;
  if not found then raise exception 'product_unavailable';end if;
  for qty in 1..(j->>'quantity')::integer loop
   n:=n+1;
   insert into public.yt_freeflow_requests(session_id,is_group_order,submitted_member_id,requested_by,owner_override,counts_toward_quota,owner_package_product_id,product_id,item_name,table_label,request_id,note,batch_id,batch_payload)
   values(s.id,true,case when not p_staff then m.id end,case when not p_guest then p_actor end,owner,counts_quota,case when owner then package_id end,product.id,product.title,s.table_label,md5(req::text||':'||n::text)::uuid,btrim(coalesce(d->>'note','')),req,case when n=1 then payload end) returning yt_freeflow_requests.id into cup_id;
   ids:=ids||jsonb_build_array(cup_id);
  end loop;
 end loop;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata) values(case when not p_guest then p_actor end,'freeflow.group_order','freeflow_session',s.id,jsonb_build_object('request_id',req,'quantity',total,'owner_override',owner,'counts_toward_quota',counts_quota,'cross_package',cross_package,'staff',p_staff));
 return jsonb_build_object('ids',ids,'quantity',total,'status','pending');
end$$;
revoke all on function private.yt_ff_group_order(uuid,boolean,boolean,jsonb) from public,anon,authenticated;

create or replace function private.yt_ff_work_menu(d jsonb) returns jsonb language plpgsql set search_path='' as $$
declare s public.yt_freeflow_sessions%rowtype;o public.yt_member_orders%rowtype;cross_package boolean:=false;
begin
 if not private.yt_pos_work_staff() then raise exception 'staff_only';end if;
 if d?'cross_package' and d->>'cross_package' not in('true','false') then raise exception 'invalid_freeflow_batch';end if;
 cross_package:=private.yt_work_owner() and coalesce((d->>'cross_package')::boolean,false);
 select * into s from public.yt_freeflow_sessions where id=(d->>'session_id')::uuid;
 if not found then raise exception 'freeflow_session_missing';end if;
 select * into o from public.yt_member_orders where id=s.order_id;
 return jsonb_build_object(
  'session_id',s.id,'order_no',o.order_no,'table_label',s.table_label,'name',coalesce(s.package_name,(select name from public.yt_freeflow_menus where id=s.menu_id)),
  'capacity',s.capacity,'pending',(select count(*) from public.yt_freeflow_requests where session_id=s.id and status='pending' and counts_toward_quota),'owner_override',private.yt_work_owner(),
  'current_package_product_id',s.package_product_id,'cross_package',cross_package,
  'can_order',s.status='active' and exists(select 1 from public.yt_freeflow_menus where id=s.menu_id and active) and (private.yt_work_owner() or clock_timestamp() between s.starts_at and s.ends_at) and o.status not in('pending','cancelled','refunded') and o.payment_status<>'refunded' and not o.cancel_after_refund and o.backdate_approval_status<>'pending',
  'products',case when cross_package then coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'name',p.title,'package_product_id',fp.product_id,'package_name',pkg.title,'package_price_rm',pkg.price_rm) order by pkg.price_rm,pkg.title,p.sort_order,p.title) from public.yt_freeflow_packages fp join public.yt_freeflow_menus fm on fm.id=fp.menu_id and fm.active join public.yt_shop_products pkg on pkg.id=fp.product_id and pkg.active join public.yt_freeflow_menu_items mi on mi.menu_id=fp.menu_id join public.yt_shop_products p on p.id=mi.product_id where fp.active and p.active and p.is_drink),'[]'::jsonb)
  else coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'name',p.title,'package_product_id',s.package_product_id,'package_name',coalesce(s.package_name,'本组配套'),'package_price_rm',pkg.price_rm) order by p.sort_order,p.title) from public.yt_freeflow_menu_items mi join public.yt_shop_products p on p.id=mi.product_id left join public.yt_shop_products pkg on pkg.id=s.package_product_id where mi.menu_id=s.menu_id and p.active and p.is_drink),'[]'::jsonb) end
 );
end$$;
revoke all on function private.yt_ff_work_menu(jsonb) from public,anon,authenticated;


-- Customer one-cup orders must ignore owner-only orders that do not consume quota.
do $migration$
declare definition text;old_text text;new_text text;
begin
 definition:=pg_get_functiondef('private.yt_freeflow_core_before_stock(uuid,boolean,text,jsonb)'::regprocedure);
 old_text:=$old$if (select count(*) from public.yt_freeflow_requests r where r.session_id=v_session.id and r.status='pending')>=v_session.capacity then raise exception 'freeflow_group_full';end if;$old$;
 new_text:=$new$if (select count(*) from public.yt_freeflow_requests r where r.session_id=v_session.id and r.status='pending' and r.counts_toward_quota)>=v_session.capacity then raise exception 'freeflow_group_full';end if;$new$;
 if position(old_text in definition)=0 then raise exception 'owner_freeflow_customer_quota_patch_missing';end if;
 definition:=replace(definition,old_text,new_text);
 old_text:=$old$'group_pending',(select count(*) from public.yt_freeflow_requests gr where gr.session_id=s.id and gr.status='pending'),$old$;
 new_text:=$new$'group_pending',(select count(*) from public.yt_freeflow_requests gr where gr.session_id=s.id and gr.status='pending' and gr.counts_toward_quota),$new$;
 if position(old_text in definition)=0 then raise exception 'owner_freeflow_customer_summary_patch_missing';end if;
 execute replace(definition,old_text,new_text);
end$migration$;

do $revision$
declare definition text;old_text text;new_text text;
begin
 definition:=pg_get_functiondef('private.yt_pos_revision_lines(uuid,jsonb,boolean)'::regprocedure);
 old_text:=$old$(select count(*) from public.yt_freeflow_requests r where r.session_id=session and r.status='pending')$old$;
 new_text:=$new$(select count(*) from public.yt_freeflow_requests r where r.session_id=session and r.status='pending' and r.counts_toward_quota)$new$;
 if position(old_text in definition)=0 then raise exception 'owner_freeflow_revision_capacity_patch_missing';end if;
 definition:=replace(definition,old_text,new_text);
 old_text:=$old$(select count(*) from public.yt_freeflow_requests where session_id=ff_group.id and status='pending')$old$;
 new_text:=$new$(select count(*) from public.yt_freeflow_requests where session_id=ff_group.id and status='pending' and counts_toward_quota)$new$;
 if position(old_text in definition)=0 then raise exception 'owner_freeflow_revision_group_capacity_patch_missing';end if;
 execute replace(definition,old_text,new_text);
end$revision$;

commit;
