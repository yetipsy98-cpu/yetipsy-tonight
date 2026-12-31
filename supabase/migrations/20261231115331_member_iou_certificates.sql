-- Standalone entertainment records. No writes to sales, FreeFlow, KDS or loyalty.
create table private.yt_iou_names (
 customer_id uuid primary key, nickname text not null check(char_length(nickname) between 1 and 24)
);
create table private.yt_iou_lookup_limits (
 customer_id uuid primary key, window_start timestamptz not null, attempts integer not null
);
create table private.yt_iou_certificates (
 id uuid primary key default gen_random_uuid(),
 debtor text not null, creditor text not null, debtor_name text not null, creditor_name text not null,
 session_id uuid, expires_at timestamptz,
 quantity integer not null check(quantity between 1 and 99),
 remaining integer not null check(remaining between 0 and quantity),
 reason text not null check(char_length(reason) between 1 and 160),
 debtor_signature text not null, creditor_signature text, photo text,
 debtor_share boolean not null default false, creditor_share boolean not null default false,
 photo_allowed boolean not null default false,
 status text not null default 'pending' check(status in ('pending','active','settled','rejected','cancelled')),
 settlement_requested integer check(settlement_requested between 1 and 99),
 created_at timestamptz not null default clock_timestamp(), confirmed_at timestamptz, updated_at timestamptz not null default clock_timestamp(),
 check(debtor<>creditor)
);
create index on private.yt_iou_certificates(debtor,created_at desc);
create index on private.yt_iou_certificates(creditor,created_at desc);
create index on private.yt_iou_certificates(expires_at) where expires_at is not null;
alter table private.yt_iou_names enable row level security;
alter table private.yt_iou_lookup_limits enable row level security;
alter table private.yt_iou_certificates enable row level security;
revoke all on private.yt_iou_names,private.yt_iou_lookup_limits,private.yt_iou_certificates from public,anon,authenticated;

create function private.yt_iou_id(v text) returns uuid language plpgsql immutable set search_path='' as $$
begin
 if v is null or v !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then raise exception 'iou_invalid_id';end if;
 return v::uuid;
end $$;
create function private.yt_iou_name(v text) returns text language sql stable security definer set search_path='' as $$
 select case when left(v,2)='g:' then '访客 '||upper(right(v,4))
 else coalesce((select n.nickname from private.yt_iou_names n where n.customer_id=substring(v from 3)::uuid),
 (select nullif(btrim(p.display_name),'') from public.profiles p where p.id=substring(v from 3)::uuid),
 '会员 '||upper(right(v,4))) end
$$;
create function private.yt_iou_signature(v text) returns boolean language sql immutable set search_path='' as $$
 select coalesce(char_length(v) between 100 and 160000 and v ~ '^data:image/png;base64,[A-Za-z0-9+/]+={0,2}$',false)
$$;
create function public.yt_member_iou(p_action text,p_data jsonb default '{}',p_credential uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 actor text; target text; sid uuid; gid uuid; member_id uuid; actor_member uuid; uid uuid; v_id uuid; v_name text;
 sess public.yt_freeflow_sessions%rowtype; rec private.yt_iou_certificates%rowtype;
 result jsonb; v_qty integer; sig text; img text; v_reason text; v_phone text; v_now timestamptz:=clock_timestamp();
begin
 if p_action is null or p_action not in ('context','nickname','lookup','scan','list','create','accept','reject','cancel','settle','settle_decide','get','admin_list','admin_get') then raise exception 'iou_invalid_action';end if;
 -- Expired guest records are removed on the next feature request.
 delete from private.yt_iou_certificates where expires_at is not null and expires_at<=v_now;
 delete from private.yt_iou_lookup_limits where window_start<v_now-interval '1 day';
 if p_action in ('admin_list','admin_get') then
  if auth.uid() is null or not coalesce(private.yt_work_owner(),false) then raise exception 'owner_only';end if;
  if p_action='admin_get' then
   select * into rec from private.yt_iou_certificates c where c.id=private.yt_iou_id(p_data->>'id');
   if not found then raise exception 'iou_not_found';end if;
   return to_jsonb(rec);
  end if;
  return coalesce((select jsonb_agg(to_jsonb(x)-'photo'-'debtor_signature'-'creditor_signature' order by x.created_at desc) from (
   select * from private.yt_iou_certificates order by created_at desc,id limit 50 offset greatest(0,least(coalesce((p_data->>'offset')::int,0),100000))
  ) x),'[]'::jsonb);
 end if;
 if p_data ? 'session_id' and nullif(p_data->>'session_id','') is not null then
  sid:=private.yt_iou_id(p_data->>'session_id');
  select s.* into sess from public.yt_freeflow_sessions s join public.yt_member_orders o on o.id=s.order_id
   where s.id=sid and s.status='active' and s.starts_at<=v_now and s.ends_at>v_now
    and o.status in ('confirmed','fulfilled') and o.payment_status='paid' and not coalesce(o.cancel_after_refund,false);
  if not found then raise exception 'iou_session_ended';end if;
 end if;
 if p_credential is not null then
  if sid is null or auth.uid() is not null then raise exception 'iou_guest_invalid';end if;
  select g.id into gid from public.yt_freeflow_guests g where g.token_hash=private.yt_play_hash(p_credential)
   and g.expires_at>v_now and g.imported_customer_id is null;
  if not found then raise exception 'iou_guest_invalid';end if;
  actor:='g:'||gid::text;
 else
  if auth.uid() is null or not coalesce(private.yt_play_customer(),false) then raise exception 'customer_only';end if;
  actor:='m:'||auth.uid()::text;
 end if;
 if sid is not null and not exists(select 1 from public.yt_freeflow_members m where m.session_id=sid and m.status='active'
  and ((gid is not null and m.guest_id=gid) or (gid is null and m.customer_id=auth.uid()))) then raise exception 'iou_not_in_group';end if;
 if gid is not null then
  select m.id into actor_member from public.yt_freeflow_members m where m.session_id=sid and m.guest_id=gid and m.status='active' limit 1;
 end if;
 if p_action='context' then
  return jsonb_build_object('actor',actor,'name',case when gid is not null then '访客 '||upper(right(actor_member::text,4)) else private.yt_iou_name(actor) end,'guest',gid is not null,'group',coalesce((
   select jsonb_agg(jsonb_build_object('member_id',m.id,'guest',m.guest_id is not null,'name',case when m.customer_id is not null then private.yt_iou_name('m:'||m.customer_id::text)
    else '访客 '||upper(right(m.id::text,4)) end) order by m.bound_at)
   from public.yt_freeflow_members m where m.session_id=sid and m.status='active'
    and ((m.customer_id is not null and 'm:'||m.customer_id::text<>actor) or (m.guest_id is not null and 'g:'||m.guest_id::text<>actor))
  ),'[]'::jsonb));
 end if;
 if p_action='nickname' then
  if gid is not null then raise exception 'iou_login_required';end if;
  v_name:=btrim(coalesce(p_data->>'name',''));
  if char_length(v_name) not between 1 and 24 or v_name ~ '[[:cntrl:]]' then raise exception 'iou_invalid_name';end if;
  insert into private.yt_iou_names(customer_id,nickname) values(auth.uid(),v_name)
   on conflict(customer_id) do update set nickname=excluded.nickname;
  return jsonb_build_object('name',v_name);
 end if;
 if p_action in ('lookup','scan') then
  if gid is not null or (sid is not null and p_action='lookup') then raise exception 'iou_login_required';end if;
  insert into private.yt_iou_lookup_limits(customer_id,window_start,attempts) values(auth.uid(),v_now,1)
  on conflict(customer_id) do update set window_start=case when yt_iou_lookup_limits.window_start<v_now-interval '1 minute' then v_now else yt_iou_lookup_limits.window_start end,
   attempts=case when yt_iou_lookup_limits.window_start<v_now-interval '1 minute' then 1 else yt_iou_lookup_limits.attempts+1 end
  returning attempts into v_qty;
  if v_qty>12 then return jsonb_build_object('limited',true);end if;
  if p_action='lookup' then
   v_phone:=coalesce(p_data->>'phone','');
   if v_phone !~ '^\+(60[0-9]{9,11}|65[89][0-9]{7})$' then return jsonb_build_object('found',false);end if;
   select a.auth_user_id into uid from public.pin_accounts a where a.phone=v_phone
    and not exists(select 1 from public.work_accounts w where w.auth_user_id=a.auth_user_id) limit 1;
  else
   v_id:=private.yt_iou_id(p_data->>'token');
   select t.customer_id into uid from public.yt_play_member_tokens t where t.token_hash=private.yt_play_hash(v_id) and t.expires_at>v_now;
   if uid is null then raise exception 'iou_code_expired';end if;
  end if;
  if uid is null or uid=auth.uid() or not exists(select 1 from public.pin_accounts a where a.auth_user_id=uid)
    or exists(select 1 from public.work_accounts w where w.auth_user_id=uid) then return jsonb_build_object('found',false);end if;
  if sid is not null then
   select m.id into member_id from public.yt_freeflow_members m where m.session_id=sid and m.customer_id=uid and m.status='active';
   if not found then return jsonb_build_object('found',false);end if;
   return jsonb_build_object('found',true,'member_id',member_id,'name',private.yt_iou_name('m:'||uid::text));
  end if;
  return jsonb_build_object('found',true,'id',uid,'name',private.yt_iou_name('m:'||uid::text));
 end if;
 if p_action='list' then
  return coalesce((select jsonb_agg(to_jsonb(x)-'photo'-'debtor_signature'-'creditor_signature' order by x.created_at desc) from (
   select * from private.yt_iou_certificates c where (c.debtor=actor or c.creditor=actor)
    and (c.expires_at is null or (sid is not null and c.session_id=sid))
   order by c.created_at desc,c.id limit 50 offset greatest(0,least(coalesce((p_data->>'offset')::int,0),100000))
  ) x),'[]'::jsonb);
 end if;
 if p_action='create' then
  if sid is not null then
   member_id:=private.yt_iou_id(p_data->>'target_member');
   select case when m.customer_id is not null then 'm:'||m.customer_id::text when m.guest_id is not null then 'g:'||m.guest_id::text end
   into target from public.yt_freeflow_members m where m.id=member_id and m.session_id=sid and m.status='active';
   if target is null then raise exception 'iou_not_in_group';end if;
  else
   if gid is not null then raise exception 'iou_login_required';end if;
   uid:=private.yt_iou_id(p_data->>'target_user');
   if not exists(select 1 from public.pin_accounts a where a.auth_user_id=uid) or exists(select 1 from public.work_accounts w where w.auth_user_id=uid) then raise exception 'iou_member_missing';end if;
   target:='m:'||uid::text;
  end if;
  if actor=target then raise exception 'iou_self';end if;
  v_qty:=coalesce((p_data->>'quantity')::int,0);v_reason:=btrim(coalesce(p_data->>'reason',''));sig:=p_data->>'signature';
  if v_qty not between 1 and 99 or char_length(v_reason) not between 1 and 160 or not private.yt_iou_signature(sig) then raise exception 'iou_invalid_form';end if;
  insert into private.yt_iou_certificates(debtor,creditor,debtor_name,creditor_name,session_id,expires_at,quantity,remaining,reason,debtor_signature,debtor_share,photo_allowed)
   values(actor,target,case when gid is not null then '访客 '||upper(right(actor_member::text,4)) else private.yt_iou_name(actor) end,case when left(target,2)='g:' then '访客 '||upper(right(member_id::text,4)) else private.yt_iou_name(target) end,
    sid,case when left(actor,2)='g:' or left(target,2)='g:' then sess.ends_at end,v_qty,v_qty,v_reason,sig,
    coalesce((p_data->>'share')::boolean,false),coalesce((p_data->>'photo_allowed')::boolean,false))
   returning * into rec;
  return to_jsonb(rec);
 end if;
 v_id:=private.yt_iou_id(p_data->>'id');
 select * into rec from private.yt_iou_certificates c where c.id=v_id for update;
 if not found or (rec.debtor<>actor and rec.creditor<>actor) or (rec.expires_at is not null and rec.session_id is distinct from sid) then raise exception 'iou_not_found';end if;
 if p_action='get' then return to_jsonb(rec);end if;
 if p_action='accept' then
  if rec.creditor<>actor or rec.status<>'pending' then raise exception 'iou_not_allowed';end if;
  sig:=p_data->>'signature';img:=nullif(p_data->>'photo','');
  if not private.yt_iou_signature(sig) then raise exception 'iou_invalid_signature';end if;
  if img is not null and (not rec.photo_allowed or char_length(img)>800000 or img !~ '^data:image/(jpeg|png);base64,[A-Za-z0-9+/]+={0,2}$') then raise exception 'iou_invalid_photo';end if;
  update private.yt_iou_certificates set creditor_signature=sig,creditor_share=coalesce((p_data->>'share')::boolean,false),
   photo=img,status='active',confirmed_at=v_now,updated_at=v_now where id=v_id returning * into rec;
 elsif p_action='reject' then
  if rec.creditor<>actor or rec.status<>'pending' then raise exception 'iou_not_allowed';end if;
  update private.yt_iou_certificates set status='rejected',updated_at=v_now where id=v_id returning * into rec;
 elsif p_action='cancel' then
  if rec.debtor<>actor or rec.status<>'pending' then raise exception 'iou_not_allowed';end if;
  update private.yt_iou_certificates set status='cancelled',updated_at=v_now where id=v_id returning * into rec;
 elsif p_action='settle' then
  v_qty:=coalesce((p_data->>'quantity')::int,0);
  if rec.debtor<>actor or rec.status<>'active' or rec.settlement_requested is not null or v_qty not between 1 and rec.remaining then raise exception 'iou_not_allowed';end if;
  update private.yt_iou_certificates set settlement_requested=v_qty,updated_at=v_now where id=v_id returning * into rec;
 elsif p_action='settle_decide' then
  if rec.creditor<>actor or rec.status<>'active' or rec.settlement_requested is null then raise exception 'iou_not_allowed';end if;
  v_qty:=case when coalesce((p_data->>'accept')::boolean,false) then rec.settlement_requested else 0 end;
  update private.yt_iou_certificates set remaining=remaining-v_qty,settlement_requested=null,
   status=case when remaining-v_qty=0 then 'settled' else 'active' end,updated_at=v_now where id=v_id returning * into rec;
 else raise exception 'iou_invalid_action';end if;
 return to_jsonb(rec);
end $$;
revoke all on function private.yt_iou_id(text),private.yt_iou_name(text),private.yt_iou_signature(text) from public,anon,authenticated;
revoke all on function public.yt_member_iou(text,jsonb,uuid) from public,anon,authenticated;
grant execute on function public.yt_member_iou(text,jsonb,uuid) to anon,authenticated;
