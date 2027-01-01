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
    'last_call_limited',fs.holiday_limit_at is not null,
    'last_call_granted',exists(select 1 from private.yt_ff_last_call_groups g where g.session_id=fs.id),
    'last_call_used_at',u.used_at,
    'last_call_available',private.yt_ff_last_call_available(fs.id)
   ) order by x.ord),'[]'::jsonb) into sessions
   from jsonb_array_elements(result->'sessions') with ordinality x(value,ord)
   join public.yt_freeflow_sessions fs on fs.id=(x.value->>'id')::uuid
   left join private.yt_ff_last_call_uses u on u.session_id=fs.id;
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

