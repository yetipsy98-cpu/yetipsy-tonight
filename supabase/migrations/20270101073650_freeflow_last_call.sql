-- Last Call controls are private and scoped to the Malaysian business day.
create table private.yt_ff_last_call_days (
 business_day date primary key, enabled_at timestamptz not null default clock_timestamp(),
 enabled_by uuid not null, disabled_at timestamptz, disabled_by uuid
);
create table private.yt_ff_last_call_challenges (
 actor_id uuid primary key, business_day date not null, token uuid not null,
 expires_at timestamptz not null
);
create table private.yt_ff_last_call_groups (
 session_id uuid primary key references public.yt_freeflow_sessions(id),
 business_day date not null, granted_by uuid not null, granted_at timestamptz not null default clock_timestamp()
);
create table private.yt_ff_last_call_uses (
 session_id uuid primary key references public.yt_freeflow_sessions(id),
 request_id uuid not null unique, actor_id uuid not null, quantity integer not null check(quantity>0),
 used_at timestamptz not null default clock_timestamp()
);
alter table private.yt_ff_last_call_days enable row level security;
alter table private.yt_ff_last_call_challenges enable row level security;
alter table private.yt_ff_last_call_groups enable row level security;
alter table private.yt_ff_last_call_uses enable row level security;
revoke all on private.yt_ff_last_call_days,private.yt_ff_last_call_challenges,private.yt_ff_last_call_groups,private.yt_ff_last_call_uses from public,anon,authenticated;
alter table public.yt_freeflow_requests add column is_last_call boolean not null default false;

create function private.yt_ff_last_call_available(p_session uuid) returns boolean
language sql stable set search_path='' as $f$
 select exists(
  select 1 from public.yt_freeflow_sessions s
  join private.yt_ff_last_call_days d on d.business_day=s.business_day and d.disabled_at is null
  where s.id=p_session and s.business_day=private.yt_business_day(now())
   and s.status='active' and s.starts_at<=now()
   and exists(select 1 from public.yt_freeflow_menus m where m.id=s.menu_id and m.active)
   and exists(select 1 from public.yt_member_orders o where o.id=s.order_id and o.status not in('pending','cancelled','refunded')
    and o.payment_status<>'refunded' and not o.cancel_after_refund and o.backdate_approval_status<>'pending')
   and (s.holiday_limit_at is null or exists(select 1 from private.yt_ff_last_call_groups g where g.session_id=s.id))
   and not exists(select 1 from private.yt_ff_last_call_uses u where u.session_id=s.id)
 )
$f$;

create function private.yt_ff_last_call_control(a text,d jsonb) returns jsonb
language plpgsql security definer set search_path='' as $f$
declare actor uuid:=auth.uid(); day date:=private.yt_business_day(now());
 token uuid; s public.yt_freeflow_sessions%rowtype; state private.yt_ff_last_call_days%rowtype;
begin
 if actor is null or not coalesce(private.yt_pos_work_cashier(),false) then raise exception 'cashier_only';end if;
 perform pg_advisory_xact_lock(hashtextextended('freeflow-last-call:'||day::text,0));
 select * into state from private.yt_ff_last_call_days where business_day=day;
 if a='prepare' then
  if found then raise exception 'freeflow_last_call_day_used';end if;
  token:=gen_random_uuid();
  insert into private.yt_ff_last_call_challenges(actor_id,business_day,token,expires_at)
   values(actor,day,token,clock_timestamp()+interval '2 minutes')
   on conflict(actor_id) do update set business_day=excluded.business_day,token=excluded.token,expires_at=excluded.expires_at;
  return jsonb_build_object('token',token);
 elsif a='enable' then
  if state.business_day is not null then raise exception 'freeflow_last_call_day_used';end if;
  if not exists(select 1 from private.yt_ff_last_call_challenges c where c.actor_id=actor and c.business_day=day
    and c.token::text=d->>'token' and c.expires_at>clock_timestamp()) then raise exception 'freeflow_last_call_confirmation';end if;
  insert into private.yt_ff_last_call_days(business_day,enabled_by) values(day,actor);
  delete from private.yt_ff_last_call_challenges where actor_id=actor;
 elsif a='disable' then
  update private.yt_ff_last_call_days set disabled_at=clock_timestamp(),disabled_by=actor where business_day=day and disabled_at is null;
 elsif a='grant' then
  if state.business_day is null or state.disabled_at is not null then raise exception 'freeflow_last_call_unavailable';end if;
  select * into s from public.yt_freeflow_sessions where id=(d->>'session_id')::uuid for update;
  if not found or s.business_day<>day or s.holiday_limit_at is null or s.status<>'active' or s.starts_at>clock_timestamp()
   or exists(select 1 from private.yt_ff_last_call_uses where session_id=s.id)
   or not exists(select 1 from public.yt_member_orders o where o.id=s.order_id and o.status not in('pending','cancelled','refunded')
    and o.payment_status<>'refunded' and not o.cancel_after_refund and o.backdate_approval_status<>'pending')
  then raise exception 'freeflow_last_call_unavailable';end if;
  insert into private.yt_ff_last_call_groups(session_id,business_day,granted_by) values(s.id,day,actor) on conflict do nothing;
 else raise exception 'invalid_freeflow_action';end if;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
  values(actor,'freeflow.last_call_'||a,'freeflow_last_call',s.id,jsonb_build_object('business_day',day));
 select * into state from private.yt_ff_last_call_days where business_day=day;
 return jsonb_build_object('day',day,'enabled',state.business_day is not null and state.disabled_at is null,
  'used',state.business_day is not null,'enabled_at',state.enabled_at,'disabled_at',state.disabled_at);
end$f$;
CREATE OR REPLACE FUNCTION private.yt_freeflow_core_before_last_call(p_actor uuid, p_guest boolean, p_action text, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare result jsonb; sessions jsonb;
begin
 if p_action in ('upgrade_options','upgrade_quote','upgrade') then
  return private.yt_ff_upgrade(p_actor,p_action,p_data);
 end if;
 result:=private.yt_freeflow_core_before_feedback(p_actor,p_guest,p_action,p_data);

 -- Both individual and whole-table customer orders use the order action.
 -- Staff orders use staff_order. Retries return idempotent=true.
 if p_action='order' and result is not null and not coalesce((result->>'idempotent')::boolean,false) then
  update public.yt_freeflow_members
   set browser_info_at=clock_timestamp()
   where id=nullif(p_data->>'member_id','')::uuid
    and coalesce(customer_id,guest_id)=p_actor
    and (browser_info_at is null or browser_info_at<clock_timestamp()-interval '30 seconds');
 end if;

 if p_action='mine' and jsonb_typeof(result)='array' then
  select coalesce(jsonb_agg(s.value||jsonb_build_object('products',coalesce((
   select jsonb_agg(p.value||jsonb_build_object('category',coalesce(nullif(btrim(sp.category),''),'未分类')) order by p.ordinality)
   from jsonb_array_elements(coalesce(s.value->'products','[]'::jsonb)) with ordinality p(value,ordinality)
   left join public.yt_shop_products sp on sp.id=nullif(p.value->>'id','')::uuid
  ),'[]'::jsonb)) order by s.ordinality),'[]'::jsonb)
  into sessions from jsonb_array_elements(result) with ordinality s(value,ordinality);
  result:=sessions;
 end if;
 return result;
end $function$
;
CREATE OR REPLACE FUNCTION private.yt_ff_group_order(p_actor uuid, p_guest boolean, p_staff boolean, d jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare s public.yt_freeflow_sessions%rowtype;m public.yt_freeflow_members%rowtype;o public.yt_member_orders%rowtype;
 cfg public.yt_play_upgrade_settings%rowtype;product public.yt_shop_products%rowtype;j jsonb;items jsonb:=d->'items';
 req uuid;first public.yt_freeflow_requests%rowtype;payload jsonb;legacy_payload jsonb;qty integer;total integer:=0;n integer:=0;cup_id uuid;ids jsonb:='[]';owner boolean:=false;counts_quota boolean:=true;cross_package boolean:=false;package_id uuid;lat float8;lng float8;distance_m float8;lc boolean:=false;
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
 if d?'last_call' and d->>'last_call' not in ('true','false') then raise exception 'invalid_freeflow_batch';end if;
 lc:=coalesce((d->>'last_call')::boolean,false);
 if lc and (not p_staff or owner) then raise exception 'invalid_freeflow_action';end if;
 if lc then counts_quota:=false;cross_package:=false;end if;
 req:=(d->>'request_id')::uuid;
 if req is null or items is null or jsonb_typeof(items)<>'array' or jsonb_array_length(items) not between 1 and 100 or char_length(coalesce(d->>'note',''))>160 then raise exception 'invalid_freeflow_batch';end if;
 legacy_payload:=jsonb_build_object('actor',p_actor,'guest',p_guest,'staff',p_staff,'session',s.id,'items',items,'note',btrim(coalesce(d->>'note','')));
 payload:=case when p_staff then legacy_payload||jsonb_build_object('consume_quota',counts_quota,'cross_package',cross_package) else legacy_payload end;
 if lc then payload:=payload||jsonb_build_object('last_call',true);end if;
 select * into first from public.yt_freeflow_requests where request_id=md5(req::text||':1')::uuid;
 if found then
  if first.batch_payload is distinct from payload and not (p_staff and first.batch_payload=legacy_payload) and not (not p_staff and first.session_id=s.id and first.submitted_member_id=m.id and first.batch_payload=jsonb_build_object('member_id',m.id,'items',items,'note',btrim(coalesce(d->>'note','')),'actor',p_actor,'guest',p_guest)) then raise exception 'request_conflict';end if;
  return jsonb_build_object('id',first.id,'idempotent',true);
 end if;
 if not owner and exists(select 1 from private.yt_ff_last_call_uses where session_id=s.id) then raise exception 'freeflow_last_call_used';end if;
 if lc then perform 1 from private.yt_ff_last_call_days where business_day=s.business_day for share;end if;
 if lc and not private.yt_ff_last_call_available(s.id) then raise exception 'freeflow_last_call_unavailable';end if;
 select * into o from public.yt_member_orders where id=s.order_id;
 if o.status in('pending','cancelled','refunded') or o.payment_status='refunded' or o.cancel_after_refund or o.backdate_approval_status='pending' then raise exception 'freeflow_order_invalid';end if;
 if s.status<>'active' or (not p_staff and m.status<>'active') or (not owner and not lc and (clock_timestamp()<s.starts_at or clock_timestamp()>=s.ends_at)) then raise exception 'freeflow_unavailable';end if;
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
 if lc and total>s.capacity then raise exception 'freeflow_last_call_limit';end if;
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
 if lc then
  update public.yt_freeflow_requests set is_last_call=true where session_id=s.id and batch_id=req;
  insert into private.yt_ff_last_call_uses(session_id,request_id,actor_id,quantity) values(s.id,req,p_actor,total);
 end if;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata) values(case when not p_guest then p_actor end,'freeflow.group_order','freeflow_session',s.id,jsonb_build_object('request_id',req,'quantity',total,'owner_override',owner,'counts_toward_quota',counts_quota,'cross_package',cross_package,'staff',p_staff,'last_call',lc));
 return jsonb_build_object('ids',ids,'quantity',total,'status','pending');
end$function$
;

create or replace function private.yt_freeflow_core(p_actor uuid,p_guest boolean,p_action text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $f$
declare result jsonb; sessions jsonb; sid uuid; used_at timestamptz; day date:=private.yt_business_day(now());
 state private.yt_ff_last_call_days%rowtype; owner boolean:=not p_guest and coalesce(private.yt_work_owner(),false);
 requested_last boolean:=false; available boolean; allowed boolean; s public.yt_freeflow_sessions%rowtype;
begin
 if p_actor is null or p_guest is null then raise exception 'not_authenticated';end if;
 if p_action in('last_call_prepare','last_call_enable','last_call_disable','last_call_grant') then
  if p_guest or p_actor is distinct from auth.uid() then raise exception 'cashier_only';end if;
  return private.yt_ff_last_call_control(replace(p_action,'last_call_',''),p_data);
 end if;
 -- Single customer orders also take the session lock before checking the Last Call marker.
 -- Batch orders perform the same check inside yt_ff_group_order after taking that lock.
 if p_action='order' and not (p_data?'items') then
  select m.session_id into sid from public.yt_freeflow_members m
   where m.id=nullif(p_data->>'member_id','')::uuid and coalesce(m.customer_id,m.guest_id)=p_actor;
  if sid is not null then
   perform 1 from public.yt_freeflow_sessions where id=sid for update;
   if not owner and exists(select 1 from private.yt_ff_last_call_uses where session_id=sid)
    and not exists(select 1 from public.yt_freeflow_requests where request_id=nullif(p_data->>'request_id','')::uuid)
   then raise exception 'freeflow_last_call_used';end if;
  end if;
 end if;
 result:=private.yt_freeflow_core_before_last_call(p_actor,p_guest,p_action,p_data);
 if p_action='work_menu' then
  sid:=nullif(p_data->>'session_id','')::uuid;
  select * into s from public.yt_freeflow_sessions where id=sid;
  select u.used_at into used_at from private.yt_ff_last_call_uses u where u.session_id=sid;
  available:=private.yt_ff_last_call_available(sid);
  requested_last:=coalesce(p_data->>'last_call'='true',false);
  if requested_last then
   if p_guest or owner or p_actor is distinct from auth.uid() or not coalesce(private.yt_pos_work_staff(),false) then raise exception 'staff_only';end if;
   allowed:=available and exists(select 1 from public.yt_freeflow_menus m where m.id=s.menu_id and m.active)
    and exists(select 1 from public.yt_member_orders o where o.id=s.order_id and o.status not in('pending','cancelled','refunded')
      and o.payment_status<>'refunded' and not o.cancel_after_refund and o.backdate_approval_status<>'pending');
   result:=result||jsonb_build_object('can_order',coalesce(allowed,false));
  elsif used_at is not null and not owner then
   result:=result||jsonb_build_object('can_order',false);
  end if;
  result:=result||jsonb_build_object('last_call_available',available,'last_call_used_at',used_at,'last_call_limit',s.capacity);
 elsif p_action='manage' and not p_guest and jsonb_typeof(result->'sessions')='array' then
  select * into state from private.yt_ff_last_call_days where business_day=day;
  select coalesce(jsonb_agg(x.value||jsonb_build_object(
    'last_call_limited',s.holiday_limit_at is not null,
    'last_call_granted',exists(select 1 from private.yt_ff_last_call_groups g where g.session_id=s.id),
    'last_call_used_at',u.used_at,
    'last_call_available',private.yt_ff_last_call_available(s.id)
   ) order by x.ord),'[]'::jsonb) into sessions
   from jsonb_array_elements(result->'sessions') with ordinality x(value,ord)
   join public.yt_freeflow_sessions s on s.id=(x.value->>'id')::uuid
   left join private.yt_ff_last_call_uses u on u.session_id=s.id;
  result:=result||jsonb_build_object('sessions',sessions,'last_call',jsonb_build_object(
   'day',day,'enabled',coalesce(state.business_day is not null and state.disabled_at is null,false),
   'used',state.business_day is not null,'enabled_at',state.enabled_at,'disabled_at',state.disabled_at));
 elsif p_action='mine' and jsonb_typeof(result)='array' then
  select coalesce(jsonb_agg(case when u.session_id is not null and x.value->>'status' in('active','upcoming')
   then x.value||jsonb_build_object('status','expired','last_call_used_at',u.used_at) else x.value end order by x.ord),'[]'::jsonb)
   into result from jsonb_array_elements(result) with ordinality x(value,ord)
   left join private.yt_ff_last_call_uses u on u.session_id=(x.value->>'session_id')::uuid;
 elsif p_action='queue' and jsonb_typeof(result)='array' then
  select coalesce(jsonb_agg(x.value||jsonb_build_object('last_call',coalesce(r.is_last_call,false)) order by x.ord),'[]'::jsonb)
   into result from jsonb_array_elements(result) with ordinality x(value,ord)
   left join public.yt_freeflow_requests r on r.id=(x.value->>'id')::uuid;
 end if;
 return result;
end$f$;

revoke all on function private.yt_ff_last_call_available(uuid) from public,anon,authenticated;
revoke all on function private.yt_ff_last_call_control(text,jsonb) from public,anon,authenticated;
revoke all on function private.yt_freeflow_core_before_last_call(uuid,boolean,text,jsonb) from public,anon,authenticated;
