create table if not exists public.yt_pos_reservations (
 id uuid primary key default gen_random_uuid(),
 guest_name text not null,
 guest_phone text not null,
 reservation_at timestamptz not null,
 business_day date not null,
 party_size integer not null check(party_size between 1 and 40),
 status text not null default 'booked' check(status in ('booked','arrived','released','cancelled')),
 qr_token text not null unique default encode(gen_random_bytes(24),'hex'),
 offer_reward_id uuid references public.rewards(id),
 offer_name text,
 offer_discount_type text,
 offer_discount_value numeric(8,2),
 offer_mode text,
 offer_product_id uuid,
 offer_series_id uuid,
 offer_snapshot jsonb not null default '{}'::jsonb,
 order_id uuid references public.yt_member_orders(id),
 late_arrival boolean not null default false,
 note text,
 created_by uuid not null default auth.uid(),
 created_at timestamptz not null default clock_timestamp(),
 updated_at timestamptz not null default clock_timestamp()
);
create index if not exists yt_pos_reservations_day_idx on public.yt_pos_reservations(business_day,reservation_at desc);
create table if not exists public.yt_pos_reservation_offer_requests (
 id uuid primary key default gen_random_uuid(),
 reservation_id uuid not null references public.yt_pos_reservations(id),
 requested_reward_id uuid references public.rewards(id),
 requested_offer jsonb not null default '{}'::jsonb,
 reason text not null check(length(trim(reason))>=2),
 status text not null default 'pending' check(status in ('pending','approved','rejected')),
 requested_by uuid not null default auth.uid(),
 requested_at timestamptz not null default clock_timestamp(),
 reviewed_by uuid,
 reviewed_at timestamptz,
 review_note text
);
create unique index if not exists yt_pos_reservation_offer_one_pending on public.yt_pos_reservation_offer_requests(reservation_id) where status='pending';
alter table public.yt_pos_reservations enable row level security;
alter table public.yt_pos_reservation_offer_requests enable row level security;
revoke all on public.yt_pos_reservations,public.yt_pos_reservation_offer_requests from anon,authenticated;

create or replace function private.yt_pos_reservation_offer(p_reward uuid,p_day date,p_time time) returns jsonb
language plpgsql stable security definer set search_path to '' as $f$
declare r record; offer_at timestamptz; begin
 if p_reward is null then return '{}'::jsonb; end if;
 select w.reward_id,rw.name,rw.active,rw.redeem_start_at,rw.redeem_end_at,rw.daily_start_local,rw.daily_end_local,w.mode,w.product_id,w.series_id,w.discount_type,w.discount_value,w.min_paid_drinks,w.min_spend_rm
 into r from public.yt_pos_reward_rules w join public.rewards rw on rw.id=w.reward_id where w.reward_id=p_reward;
 if not found or not r.active or r.mode not in('product','series','any_drink') or r.discount_type not in('percent','fixed') or coalesce(r.discount_value,0)<=0 then raise exception 'reservation_offer_unavailable'; end if;
 offer_at:=((p_day+coalesce(p_time,time '00:00')) at time zone 'Asia/Kuala_Lumpur');
 if (r.redeem_start_at is not null and offer_at<r.redeem_start_at) or (r.redeem_end_at is not null and offer_at>r.redeem_end_at) then raise exception 'reservation_offer_unavailable'; end if;
 if r.daily_start_local is not null and r.daily_end_local is not null then if r.daily_start_local<=r.daily_end_local then if p_time<r.daily_start_local or p_time>=r.daily_end_local then raise exception 'reservation_offer_unavailable'; end if; elsif p_time<r.daily_start_local and p_time>=r.daily_end_local then raise exception 'reservation_offer_unavailable'; end if; end if;
 return jsonb_build_object('reward_id',r.reward_id,'name',r.name,'mode',r.mode,'product_id',r.product_id,'series_id',r.series_id,'discount_type',r.discount_type,'discount_value',r.discount_value,'min_paid_drinks',r.min_paid_drinks,'min_spend_rm',r.min_spend_rm,'redeem_start_at',r.redeem_start_at,'redeem_end_at',r.redeem_end_at,'daily_start_local',r.daily_start_local,'daily_end_local',r.daily_end_local);
end $f$;

create or replace function private.yt_pos_reservation_save(p_data jsonb) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare rid uuid; nm text; ph text; dt date; tm time; pax int; offer jsonb; rw uuid; at_time timestamptz; d date; r public.yt_pos_reservations%rowtype;
begin
 if not private.yt_pos_work_staff() then raise exception 'staff_only'; end if;
 nm:=trim(coalesce(p_data->>'guest_name','')); ph:=trim(coalesce(p_data->>'guest_phone','')); dt:=nullif(p_data->>'date','')::date; tm:=nullif(p_data->>'time','')::time; pax:=nullif(p_data->>'party_size','')::int; rid:=nullif(p_data->>'id','')::uuid;
 if length(nm)<2 or length(ph)<5 or dt is null or tm is null or pax is null or pax<1 or pax>40 then raise exception 'reservation_fields_invalid'; end if;
 at_time:=((dt+tm) at time zone 'Asia/Kuala_Lumpur'); d:=private.yt_business_day(at_time);
 if d<private.yt_business_day(clock_timestamp()) or d>private.yt_business_day(clock_timestamp())+90 then raise exception 'reservation_date_invalid'; end if;
 rw:=nullif(p_data->>'offer_reward_id','')::uuid;
 if rw is not null and not private.yt_work_owner() then raise exception 'owner_only'; end if;
 offer:=private.yt_pos_reservation_offer(rw,d,tm);
 if rid is null then
  insert into public.yt_pos_reservations(guest_name,guest_phone,reservation_at,business_day,party_size,offer_reward_id,offer_name,offer_discount_type,offer_discount_value,offer_mode,offer_product_id,offer_series_id,offer_snapshot,note)
  values(nm,ph,at_time,d,pax,rw,offer->>'name',offer->>'discount_type',nullif(offer->>'discount_value','')::numeric,offer->>'mode',nullif(offer->>'product_id','')::uuid,nullif(offer->>'series_id','')::uuid,offer,left(coalesce(p_data->>'note',''),500)) returning * into r;
 else
  select * into r from public.yt_pos_reservations where id=rid for update;
  if not found or r.status not in('booked','arrived') then raise exception 'reservation_not_editable'; end if;
  update public.yt_pos_reservations set guest_name=nm,guest_phone=ph,reservation_at=at_time,business_day=d,party_size=pax,note=left(coalesce(p_data->>'note',''),500),offer_reward_id=case when private.yt_work_owner() and p_data ? 'offer_reward_id' then rw else offer_reward_id end,offer_name=case when private.yt_work_owner() and p_data ? 'offer_reward_id' then offer->>'name' else offer_name end,offer_discount_type=case when private.yt_work_owner() and p_data ? 'offer_reward_id' then offer->>'discount_type' else offer_discount_type end,offer_discount_value=case when private.yt_work_owner() and p_data ? 'offer_reward_id' then nullif(offer->>'discount_value','')::numeric else offer_discount_value end,offer_mode=case when private.yt_work_owner() and p_data ? 'offer_reward_id' then offer->>'mode' else offer_mode end,offer_product_id=case when private.yt_work_owner() and p_data ? 'offer_reward_id' then nullif(offer->>'product_id','')::uuid else offer_product_id end,offer_series_id=case when private.yt_work_owner() and p_data ? 'offer_reward_id' then nullif(offer->>'series_id','')::uuid else offer_series_id end,offer_snapshot=case when private.yt_work_owner() and p_data ? 'offer_reward_id' then offer else offer_snapshot end,updated_at=clock_timestamp() where id=rid returning * into r;
 end if;
 return to_jsonb(r);
end $f$;

create or replace function private.yt_pos_reservation_list(p_day date default null) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare d date:=coalesce(p_day,private.yt_business_day(clock_timestamp())); rows jsonb;
begin
 if not private.yt_pos_work_staff() then raise exception 'staff_only'; end if;
 update public.yt_pos_reservations set status='released',updated_at=clock_timestamp() where business_day<private.yt_business_day(clock_timestamp()) and status='booked' and order_id is null;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.reservation_at),'[]'::jsonb) into rows from (select r.*,w.username as created_by_name from public.yt_pos_reservations r left join public.work_accounts w on w.auth_user_id=r.created_by where r.business_day=d) x;
 return rows;
end $f$;

create or replace function private.yt_pos_reservation_lookup(p_token text) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare r public.yt_pos_reservations%rowtype; begin
 if not private.yt_pos_work_staff() then raise exception 'staff_only'; end if;
 select * into r from public.yt_pos_reservations where (qr_token=trim(p_token) or id::text=trim(p_token) or guest_phone=trim(p_token)) and business_day=private.yt_business_day(clock_timestamp()) and status not in('released','cancelled') order by created_at desc limit 1;
 if not found or r.status in('released','cancelled') then raise exception 'reservation_not_found'; end if;
 if private.yt_business_day(clock_timestamp())<>r.business_day then raise exception 'reservation_not_valid_today'; end if;
 update public.yt_pos_reservations set late_arrival=(clock_timestamp()>reservation_at),updated_at=clock_timestamp() where id=r.id returning * into r;
 return to_jsonb(r)||jsonb_build_object('is_late',clock_timestamp()>r.reservation_at);
end $f$;

create or replace function private.yt_pos_reservation_open(p_id uuid,p_enter_order boolean default false) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare r public.yt_pos_reservations%rowtype; o public.yt_member_orders%rowtype; tmp text;
begin
 if not private.yt_pos_work_staff() then raise exception 'staff_only'; end if;
 select * into r from public.yt_pos_reservations where id=p_id for update;
 if not found or r.status in('released','cancelled') or private.yt_business_day(clock_timestamp())<>r.business_day then raise exception 'reservation_not_valid_today'; end if;
 if r.order_id is not null then select * into o from public.yt_member_orders where id=r.order_id; if o.id is not null then return jsonb_build_object('reservation',to_jsonb(r),'order_id',o.id,'order_no',o.order_no,'enter_order',p_enter_order); end if; end if;
 tmp:='TMP-RS-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,10));
 insert into public.yt_member_orders(source,status,amount_rm,order_no,table_label,notes,payment_status,created_by,checkout_mode,pos_business_day,requested_business_day,backdate_approval_status)
 values('future_pos','confirmed',0,tmp,left('预约 · '||r.guest_name,32),'预约开桌 · '||r.guest_name||' · '||r.party_size||'人','unpaid',auth.uid(),'pay_later',r.business_day,r.business_day,'not_required') returning * into o;
 update public.yt_pos_reservations set status='arrived',order_id=o.id,late_arrival=(clock_timestamp()>reservation_at),updated_at=clock_timestamp() where id=r.id returning * into r;
 return jsonb_build_object('reservation',to_jsonb(r),'order_id',o.id,'order_no',o.order_no,'enter_order',p_enter_order);
end $f$;

create or replace function private.yt_pos_reservation_cancel(p_id uuid,p_reason text) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare r public.yt_pos_reservations%rowtype; begin
 if not private.yt_pos_work_staff() or length(trim(coalesce(p_reason,'')))<2 then raise exception 'reason_required'; end if;
 update public.yt_pos_reservations set status='cancelled',note=concat_ws(E'\n',note,'取消：'||trim(p_reason)),updated_at=clock_timestamp() where id=p_id and status='booked' returning * into r;
 if not found then raise exception 'reservation_not_editable'; end if; return to_jsonb(r);
end $f$;

create or replace function private.yt_pos_reservation_offer_request(p_id uuid,p_reward uuid,p_reason text) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare r public.yt_pos_reservations%rowtype; offer jsonb; q public.yt_pos_reservation_offer_requests%rowtype;
begin
 if not private.yt_pos_work_staff() or private.yt_work_owner() then raise exception 'staff_only'; end if;
 if p_reward is not null then raise exception 'owner_only'; end if;
 if length(trim(coalesce(p_reason,'')))<2 then raise exception 'reason_required'; end if;
 select * into r from public.yt_pos_reservations where id=p_id for update; if not found or r.status not in('booked','arrived') then raise exception 'reservation_not_editable'; end if;
 offer:=private.yt_pos_reservation_offer(p_reward,r.business_day,(r.reservation_at at time zone 'Asia/Kuala_Lumpur')::time);
 insert into public.yt_pos_reservation_offer_requests(reservation_id,requested_reward_id,requested_offer,reason) values(p_id,p_reward,offer,trim(p_reason)) returning * into q;
 return to_jsonb(q);
end $f$;

create or replace function private.yt_pos_reservation_offer_requests_list() returns jsonb
language plpgsql stable security definer set search_path to '' as $f$
declare rows jsonb; begin if not private.yt_work_owner() then raise exception 'owner_only'; end if;
 select coalesce(jsonb_agg(to_jsonb(q)||jsonb_build_object('reservation',to_jsonb(r),'requester_name',w.username) order by q.requested_at),'[]'::jsonb) into rows from public.yt_pos_reservation_offer_requests q join public.yt_pos_reservations r on r.id=q.reservation_id left join public.work_accounts w on w.auth_user_id=q.requested_by where q.status='pending'; return rows; end $f$;

create or replace function private.yt_pos_reservation_offer_review(p_id uuid,p_approve boolean,p_reward uuid,p_note text) returns jsonb
language plpgsql security definer set search_path to '' as $f$
declare q public.yt_pos_reservation_offer_requests%rowtype; r public.yt_pos_reservations%rowtype; offer jsonb; begin
 if not private.yt_work_owner() then raise exception 'owner_only'; end if;
 select * into q from public.yt_pos_reservation_offer_requests where id=p_id and status='pending' for update; if not found then raise exception 'reservation_offer_request_not_pending'; end if;
 if p_approve then
  select * into r from public.yt_pos_reservations where id=q.reservation_id for update;
  offer:=private.yt_pos_reservation_offer(p_reward,r.business_day,(r.reservation_at at time zone 'Asia/Kuala_Lumpur')::time);
  update public.yt_pos_reservations set offer_reward_id=p_reward,offer_name=offer->>'name',offer_discount_type=offer->>'discount_type',offer_discount_value=nullif(offer->>'discount_value','')::numeric,offer_mode=offer->>'mode',offer_product_id=nullif(offer->>'product_id','')::uuid,offer_series_id=nullif(offer->>'series_id','')::uuid,offer_snapshot=offer,updated_at=clock_timestamp() where id=q.reservation_id returning * into r;
 end if;
 update public.yt_pos_reservation_offer_requests set status=case when p_approve then 'approved' else 'rejected' end,reviewed_by=auth.uid(),reviewed_at=clock_timestamp(),review_note=left(trim(coalesce(p_note,'')),500) where id=p_id returning * into q;
 return jsonb_build_object('request',to_jsonb(q),'reservation',to_jsonb(r));
end $f$;

create or replace function private.yt_pos_reservation_offer_list(p_day date) returns jsonb
language plpgsql stable security definer set search_path to '' as $f$
declare rows jsonb; begin
 if not private.yt_work_owner() then raise exception 'owner_only'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('reward_id',rw.id,'name',rw.name,'discount_type',w.discount_type,'discount_value',w.discount_value,'mode',w.mode,'product_id',w.product_id,'series_id',w.series_id) order by rw.name),'[]'::jsonb) into rows
 from public.yt_pos_reward_rules w join public.rewards rw on rw.id=w.reward_id where rw.active and w.mode in('product','series','any_drink') and w.discount_type in('percent','fixed') and w.discount_value>0 and (rw.redeem_start_at is null or p_day>=(rw.redeem_start_at at time zone 'Asia/Kuala_Lumpur')::date) and (rw.redeem_end_at is null or p_day<=(rw.redeem_end_at at time zone 'Asia/Kuala_Lumpur')::date);
 return rows;
end $f$;

-- Staff may append only to an order that was opened through reservation verification.
do $f$
declare d text;
begin
 select pg_get_functiondef('private.yt_pos_append(text,jsonb)'::regprocedure) into d;
 d:=replace(d,$q$if actor is null or not (private.yt_work_owner() or private.yt_pos_work_cashier()) then raise exception 'cashier_only';end if;$q$,
 $q$if actor is null or not (private.yt_work_owner() or private.yt_pos_work_cashier() or (private.yt_pos_work_staff() and exists(select 1 from public.yt_pos_reservations where order_id=(p_data->>'order_id')::uuid and status='arrived'))) then raise exception 'cashier_only';end if;$q$);
 d:=replace(d,$q$lines:=lines||jsonb_build_array(jsonb_build_object('product_id',p.id,'name',p.title,'quantity',qty,'price',p.price_rm,'is_drink',p.is_drink));$q$,
 $q$lines:=lines||jsonb_build_array(jsonb_build_object('product_id',p.id,'name',p.title,'quantity',qty,'price',p.price_rm,'is_drink',p.is_drink,'series_id',p.series_id));$q$);
 d:=replace(d,$q$insert into public.yt_member_order_items(order_id,product_id,item_name,quantity,unit_price_rm,is_drink_at_order)
   values(o.id,(line->>'product_id')::uuid,line->>'name',(line->>'quantity')::integer,(line->>'price')::numeric,(line->>'is_drink')::boolean) returning id into new_item_id;$q$,
 $q$insert into public.yt_member_order_items(order_id,product_id,item_name,quantity,unit_price_rm,is_drink_at_order,series_id_at_order)
   values(o.id,(line->>'product_id')::uuid,line->>'name',(line->>'quantity')::integer,(line->>'price')::numeric,(line->>'is_drink')::boolean,nullif(line->>'series_id','')::uuid) returning id into new_item_id;$q$);
 if position($q$private.yt_work_owner() or private.yt_pos_work_cashier() or (private.yt_pos_work_staff() and exists$q$ in d)=0 then raise exception 'reservation_append_permission_patch_failed'; end if;
 if position($q$'series_id',p.series_id$q$ in d)=0 or position($q$series_id_at_order$q$ in d)=0 then raise exception 'reservation_append_series_snapshot_patch_failed'; end if;
 execute d;
end $f$;

alter table public.yt_pos_reservations add column if not exists offer_discount_redeemed_rm numeric(12,2) not null default 0;
alter table public.yt_pos_reservations add column if not exists offer_redeemed_at timestamptz;
create unique index if not exists yt_pos_reservations_order_unique on public.yt_pos_reservations(order_id) where order_id is not null;

create or replace function private.yt_pos_reservation_discount(p_order uuid) returns numeric
language plpgsql stable security definer set search_path to '' as $f$
declare r public.yt_pos_reservations%rowtype; gross numeric:=0; drinks int:=0; matched numeric:=0; result numeric:=0;
begin
 select * into r from public.yt_pos_reservations where order_id=p_order;
 if not found or r.offer_reward_id is null or r.offer_redeemed_at is not null then return 0; end if;
 select coalesce(sum(i.quantity*i.unit_price_rm),0),coalesce(sum(i.quantity) filter(where i.is_drink_at_order),0),
 coalesce(sum(i.quantity*i.unit_price_rm) filter(where i.is_drink_at_order and (r.offer_mode='any_drink' or r.offer_mode='product' and i.product_id=r.offer_product_id or r.offer_mode='series' and i.series_id_at_order=r.offer_series_id)),0)
 into gross,drinks,matched from public.yt_member_order_items i where i.order_id=p_order;
 if drinks<coalesce((r.offer_snapshot->>'min_paid_drinks')::int,0) or gross<coalesce((r.offer_snapshot->>'min_spend_rm')::numeric,0) or matched<=0 then return 0; end if;
 if r.offer_discount_type='percent' then result:=matched*least(100,greatest(0,r.offer_discount_value))/100; else result:=least(matched,greatest(0,r.offer_discount_value)); end if;
 return round(result,2);
end $f$;

-- Preserve existing Wallet and Moon checkout logic, then deduct the booked POS offer at final payment.
create or replace function private.yt_pos_checkout_reservation_offer() returns trigger
language plpgsql security definer set search_path to '' as $f$
declare rid uuid; disc numeric;
begin
 if old.payment_status='unpaid' and new.payment_status='paid' and old.source='future_pos' then
  select id into rid from public.yt_pos_reservations where order_id=new.id and offer_reward_id is not null;
  if rid is not null then
   disc:=private.yt_pos_reservation_discount(new.id);
   if disc<=0 then raise exception 'reservation_offer_not_applicable'; end if;
   if disc>=new.amount_rm then raise exception 'reservation_offer_minimum_payable'; end if;
   new.amount_rm:=new.amount_rm-disc;
   update public.yt_pos_reservations set offer_discount_redeemed_rm=disc,offer_redeemed_at=clock_timestamp(),updated_at=clock_timestamp() where id=rid;
  end if;
 end if;
 return new;
end $f$;
drop trigger if exists zzz_yt_pos_checkout_reservation_offer on public.yt_member_orders;
create trigger zzz_yt_pos_checkout_reservation_offer before update of payment_status on public.yt_member_orders for each row execute function private.yt_pos_checkout_reservation_offer();
revoke all on function private.yt_pos_reservation_offer(uuid,date,time),private.yt_pos_reservation_discount(uuid),private.yt_pos_checkout_reservation_offer() from public,anon,authenticated;

do $f$
declare d text;
begin
 select pg_get_functiondef('private.yt_pos_cart_summary(uuid)'::regprocedure) into d;
 d:=replace(d,$q$'reserved_discount_rm',v_discount+v_moon,$q$,$q$'reserved_discount_rm',v_discount+v_moon+private.yt_pos_reservation_discount(p_order),$q$);
 d:=replace(d,$q$'payable_rm',greatest(0,v.amount_rm-v_discount-v_moon),$q$,$q$'payable_rm',greatest(0,v.amount_rm-v_discount-v_moon-private.yt_pos_reservation_discount(p_order)),$q$);
 d:=replace(d,$q$'holds',v_holds,$q$,$q$'holds',case when private.yt_pos_reservation_discount(p_order)>0 then jsonb_build_array(jsonb_build_object('reservation_offer',true,'reward_name',(select offer_name from public.yt_pos_reservations where order_id=p_order),'discount_rm',private.yt_pos_reservation_discount(p_order),'state','ready','can_checkout',true))||v_holds else v_holds end,$q$);
 d:=replace(d,$q$v_discount+v_moon<=v.amount_rm$q$,$q$v_discount+v_moon+private.yt_pos_reservation_discount(p_order)<=v.amount_rm$q$);
 if position($q$'reserved_discount_rm',v_discount+v_moon+private.yt_pos_reservation_discount(p_order),$q$ in d)=0 then raise exception 'reservation_checkout_quote_patch_failed'; end if;
 execute d;
end $f$;

do $f$
declare d text;
begin
 select pg_get_functiondef('private.yt_pos_receipt(uuid)'::regprocedure) into d;
 d:=replace(d,$q$'amount_rm',v.amount_rm,$q$,$q$'amount_rm',v.amount_rm,'discounts',case when coalesce((select offer_discount_redeemed_rm from public.yt_pos_reservations where order_id=v.id),0)>0 then jsonb_build_array(jsonb_build_object('reward_name',(select offer_name from public.yt_pos_reservations where order_id=v.id),'discount_rm',(select offer_discount_redeemed_rm from public.yt_pos_reservations where order_id=v.id))) else '[]'::jsonb end,$q$);
 d:=replace(d,$q$+5*(select count(*) from public.yt_moon_guest_codes c where c.kind='R0' and c.redeemed_order_id=v.id and c.status='redeemed'),$q$,$q$+5*(select count(*) from public.yt_moon_guest_codes c where c.kind='R0' and c.redeemed_order_id=v.id and c.status='redeemed')+coalesce((select offer_discount_redeemed_rm from public.yt_pos_reservations where order_id=v.id),0),$q$);
 execute d;
end $f$;

create or replace function public.yt_pos_reservation_save(p_data jsonb) returns jsonb language sql security definer set search_path to '' as $f$ select private.yt_pos_reservation_save(p_data); $f$;
create or replace function public.yt_pos_reservation_list(p_day date default null) returns jsonb language sql security definer set search_path to '' as $f$ select private.yt_pos_reservation_list(p_day); $f$;
create or replace function public.yt_pos_reservation_lookup(p_token text) returns jsonb language sql security definer set search_path to '' as $f$ select private.yt_pos_reservation_lookup(p_token); $f$;
create or replace function public.yt_pos_reservation_open(p_id uuid,p_enter_order boolean default false) returns jsonb language sql security definer set search_path to '' as $f$ select private.yt_pos_reservation_open(p_id,p_enter_order); $f$;
create or replace function public.yt_pos_reservation_cancel(p_id uuid,p_reason text) returns jsonb language sql security definer set search_path to '' as $f$ select private.yt_pos_reservation_cancel(p_id,p_reason); $f$;
create or replace function public.yt_pos_reservation_offer_request(p_id uuid,p_reward uuid,p_reason text) returns jsonb language sql security definer set search_path to '' as $f$ select private.yt_pos_reservation_offer_request(p_id,p_reward,p_reason); $f$;
create or replace function public.yt_pos_reservation_offer_requests_list() returns jsonb language sql security definer set search_path to '' as $f$ select private.yt_pos_reservation_offer_requests_list(); $f$;
create or replace function public.yt_pos_reservation_offer_review(p_id uuid,p_approve boolean,p_reward uuid,p_note text) returns jsonb language sql security definer set search_path to '' as $f$ select private.yt_pos_reservation_offer_review(p_id,p_approve,p_reward,p_note); $f$;
create or replace function public.yt_pos_reservation_offer_list(p_day date) returns jsonb language sql security definer set search_path to '' as $f$ select private.yt_pos_reservation_offer_list(p_day); $f$;
revoke all on function public.yt_pos_reservation_save(jsonb),public.yt_pos_reservation_list(date),public.yt_pos_reservation_lookup(text),public.yt_pos_reservation_open(uuid,boolean),public.yt_pos_reservation_cancel(uuid,text),public.yt_pos_reservation_offer_request(uuid,uuid,text),public.yt_pos_reservation_offer_requests_list(),public.yt_pos_reservation_offer_review(uuid,boolean,uuid,text),public.yt_pos_reservation_offer_list(date) from public,anon;
grant execute on function public.yt_pos_reservation_save(jsonb),public.yt_pos_reservation_list(date),public.yt_pos_reservation_lookup(text),public.yt_pos_reservation_open(uuid,boolean),public.yt_pos_reservation_cancel(uuid,text),public.yt_pos_reservation_offer_request(uuid,uuid,text),public.yt_pos_reservation_offer_requests_list(),public.yt_pos_reservation_offer_review(uuid,boolean,uuid,text),public.yt_pos_reservation_offer_list(date) to authenticated,service_role;

notify pgrst, 'reload schema';
