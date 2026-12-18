create table if not exists public.yt_pos_aged_order_requests (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references public.yt_member_orders(id) on delete cascade,
 requester_id uuid references auth.users(id) on delete set null,
 request_action text not null check (request_action in ('complete','cancel')),
 status text not null default 'pending' check (status in ('pending','approved','rejected')),
 reason text not null check (length(btrim(reason)) between 2 and 300),
 payment_method text,
 payable_rm numeric(12,2),
 cash_tendered_rm numeric(12,2),
 cash_change_rm numeric(12,2),
 order_amount_rm numeric(12,2) not null,
 order_updated_at timestamptz not null,
 reviewer_id uuid references auth.users(id) on delete set null,
 review_note text,
 reviewed_at timestamptz,
 created_at timestamptz not null default clock_timestamp(),
 result jsonb not null default '{}'::jsonb,
 constraint yt_pos_aged_order_requests_payment_fields check (
  (request_action='cancel' and payment_method is null and payable_rm is null and cash_tendered_rm is null and cash_change_rm is null)
  or (request_action='complete' and payment_method in ('foodcourt','cash','duitnow','card','bank_transfer','other')
   and payable_rm is not null and payable_rm>=0
   and ((payment_method='cash' and cash_tendered_rm is not null and cash_change_rm is not null)
    or (payment_method<>'cash' and cash_tendered_rm is null and cash_change_rm is null)))
 )
);
create unique index if not exists yt_pos_aged_order_requests_one_pending
 on public.yt_pos_aged_order_requests(order_id) where status='pending';
create index if not exists yt_pos_aged_order_requests_history
 on public.yt_pos_aged_order_requests(created_at desc);
alter table public.yt_pos_aged_order_requests enable row level security;
revoke all on public.yt_pos_aged_order_requests from public,anon,authenticated;

create or replace function private.yt_pos_aged_order_submit(
 p_order uuid,p_action text,p_reason text,p_method text default null,p_cash_tendered_rm numeric default null
) returns jsonb language plpgsql security definer set search_path='' as $$
declare o public.yt_member_orders%rowtype;q jsonb;due numeric(12,2);tender numeric(12,2);request_id uuid;reason_text text:=btrim(coalesce(p_reason,''));
begin
 if not private.yt_pos_work_staff() then raise exception 'staff_only';end if;
 if private.yt_work_owner() then raise exception 'owner_use_aged_order_execute';end if;
 if p_action not in ('complete','cancel') or length(reason_text) not between 2 and 300 then raise exception 'aged_request_invalid';end if;
 select * into o from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 if o.created_at>clock_timestamp()-interval '72 hours' then raise exception 'order_not_aged';end if;
 if o.payment_status<>'unpaid' or o.status not in ('confirmed','fulfilled') or private.yt_pos_received(o.id)<>0 then raise exception 'aged_order_not_unpaid';end if;
 if exists(select 1 from public.yt_pos_aged_order_requests where order_id=o.id and status='pending') then raise exception 'aged_request_pending';end if;
 if p_action='complete' then
  q:=private.yt_pos_cart_summary(o.id);
  if not coalesce((q->>'can_pay')::boolean,false) then raise exception 'coupon_hold_not_ready_or_expired';end if;
  due:=round((q->>'payable_rm')::numeric,2);
  if p_method not in ('foodcourt','cash','duitnow','card','bank_transfer','other') then raise exception 'invalid_payment_method';end if;
  if p_method='cash' then
   tender:=round(coalesce(p_cash_tendered_rm,-1),2);
   if tender<due or tender>100000 then raise exception 'cash_tender_insufficient';end if;
  elsif p_cash_tendered_rm is not null then raise exception 'invalid_cash_tender';
  end if;
  insert into public.yt_pos_aged_order_requests(order_id,requester_id,request_action,reason,payment_method,payable_rm,cash_tendered_rm,cash_change_rm,order_amount_rm,order_updated_at)
  values(o.id,auth.uid(),p_action,reason_text,p_method,due,tender,case when p_method='cash' then tender-due end,o.amount_rm,o.updated_at) returning id into request_id;
 else
  if p_method is not null or p_cash_tendered_rm is not null then raise exception 'invalid_aged_request';end if;
  insert into public.yt_pos_aged_order_requests(order_id,requester_id,request_action,reason,order_amount_rm,order_updated_at)
  values(o.id,auth.uid(),p_action,reason_text,o.amount_rm,o.updated_at) returning id into request_id;
 end if;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'pos.aged_order_requested','pos_order',o.id,jsonb_build_object('request_id',request_id,'action',p_action,'reason',reason_text,'payable_rm',due,'method',p_method));
 return jsonb_build_object('ok',true,'request_id',request_id,'order_id',o.id,'order_no',o.order_no,'action',p_action,'status','pending');
end $$;

create or replace function private.yt_pos_aged_order_requests_list() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare rows jsonb;
begin
 if not private.yt_work_owner() then raise exception 'owner_only';end if;
 select coalesce(jsonb_agg(jsonb_build_object(
  'id',r.id,'order_id',r.order_id,'order_no',o.order_no,'table_label',o.table_label,'order_created_at',o.created_at,
  'order_amount_rm',r.order_amount_rm,'amount_rm',o.amount_rm,'status',r.status,'request_action',r.request_action,
  'reason',r.reason,'payment_method',r.payment_method,'payable_rm',r.payable_rm,
  'cash_tendered_rm',r.cash_tendered_rm,'cash_change_rm',r.cash_change_rm,
  'requester_name',coalesce(w.username,'Cashier'),'reviewer_name',coalesce(rw.username,'Owner'),
  'review_note',r.review_note,'created_at',r.created_at,'reviewed_at',r.reviewed_at,'notes',o.notes,
  'items',coalesce((select jsonb_agg(jsonb_build_object('id',i.id,'name',i.item_name,'quantity',i.quantity,'unit_price_rm',i.unit_price_rm,'total',i.quantity*i.unit_price_rm) order by i.id)
   from public.yt_member_order_items i where i.order_id=o.id and i.quantity>0),'[]'::jsonb)
 ) order by (r.status='pending') desc,r.created_at desc),'[]'::jsonb)
 into rows from (select * from public.yt_pos_aged_order_requests order by created_at desc limit 200) r
 join public.yt_member_orders o on o.id=r.order_id
 left join public.work_accounts w on w.auth_user_id=r.requester_id
 left join public.work_accounts rw on rw.auth_user_id=r.reviewer_id;
 return rows;
end $$;

create or replace function private.yt_pos_aged_order_review(p_request uuid,p_approve boolean,p_note text default '') returns jsonb
language plpgsql security definer set search_path='' as $$
declare r public.yt_pos_aged_order_requests%rowtype;o public.yt_member_orders%rowtype;note_text text:=btrim(coalesce(p_note,''));v_result jsonb;q jsonb;due numeric(12,2);
begin
 if not private.yt_work_owner() then raise exception 'owner_only';end if;
 if p_request is null or p_approve is null or length(note_text) not between 2 and 300 then raise exception 'reason_required';end if;
 select * into r from public.yt_pos_aged_order_requests where id=p_request for update;
 if not found or r.status<>'pending' then raise exception 'aged_request_not_pending';end if;
 select * into o from public.yt_member_orders where id=r.order_id and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 if p_approve then
  if o.status not in ('confirmed','fulfilled') or o.payment_status<>'unpaid' or o.amount_rm<>r.order_amount_rm or o.updated_at<>r.order_updated_at
   or private.yt_pos_received(o.id)<>0 then raise exception 'aged_order_changed_reload';end if;
  if r.request_action='complete' then
   q:=private.yt_pos_cart_summary(o.id);
   if not coalesce((q->>'can_pay')::boolean,false) then raise exception 'coupon_hold_not_ready_or_expired';end if;
   due:=round((q->>'payable_rm')::numeric,2);
   if due<>r.payable_rm then raise exception 'aged_order_changed_reload';end if;
   if r.payment_method='cash' then
    if r.cash_tendered_rm<due then raise exception 'cash_tender_insufficient';end if;
    perform set_config('app.yt_cash_tendered_rm',r.cash_tendered_rm::text,true);
    perform set_config('app.yt_cash_change_rm',r.cash_change_rm::text,true);
   end if;
   v_result:=private.yt_pos_aged_resolve(o.id,'complete',r.reason,r.payment_method);
   update public.yt_member_orders set paid_by=r.requester_id where id=o.id;
   update public.yt_pos_payment_entries set actor_id=r.requester_id
    where order_id=o.id and kind='sale' and received_at=(select paid_at from public.yt_member_orders where id=o.id);
  else
   v_result:=private.yt_pos_aged_resolve(o.id,'cancel',r.reason,null);
  end if;
  update public.yt_pos_aged_order_requests set status='approved',reviewer_id=auth.uid(),review_note=note_text,reviewed_at=clock_timestamp(),result=v_result where id=r.id;
 else
  update public.yt_pos_aged_order_requests set status='rejected',reviewer_id=auth.uid(),review_note=note_text,reviewed_at=clock_timestamp(),result=jsonb_build_object('ok',true,'status','rejected') where id=r.id;
 end if;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),case when p_approve then 'pos.aged_order_approved' else 'pos.aged_order_rejected' end,'pos_order',o.id,
  jsonb_build_object('request_id',r.id,'request_action',r.request_action,'reason',r.reason,'review_note',note_text,'payment_method',r.payment_method,'payable_rm',r.payable_rm));
 return jsonb_build_object('ok',true,'request_id',r.id,'order_id',o.id,'status',case when p_approve then 'approved' else 'rejected' end,'result',v_result);
end $$;

create or replace function private.yt_pos_aged_order_execute(p_order uuid,p_action text,p_reason text,p_method text default null,p_cash_tendered_rm numeric default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare o public.yt_member_orders%rowtype;q jsonb;due numeric(12,2);tender numeric(12,2);reason_text text:=btrim(coalesce(p_reason,''));result jsonb;
begin
 if not private.yt_work_owner() then raise exception 'owner_only';end if;
 if p_action not in ('complete','cancel') or length(reason_text) not between 2 and 300 then raise exception 'reason_required';end if;
 select * into o from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 if o.created_at>clock_timestamp()-interval '72 hours' or o.payment_status<>'unpaid' or o.status not in ('confirmed','fulfilled') or private.yt_pos_received(o.id)<>0 then raise exception 'aged_order_not_unpaid';end if;
 if p_action='complete' then
  q:=private.yt_pos_cart_summary(o.id);if not coalesce((q->>'can_pay')::boolean,false) then raise exception 'coupon_hold_not_ready_or_expired';end if;
  due:=round((q->>'payable_rm')::numeric,2);
  if p_method not in ('foodcourt','cash','duitnow','card','bank_transfer','other') then raise exception 'invalid_payment_method';end if;
  if p_method='cash' then tender:=round(coalesce(p_cash_tendered_rm,-1),2);if tender<due or tender>100000 then raise exception 'cash_tender_insufficient';end if;
   perform set_config('app.yt_cash_tendered_rm',tender::text,true);perform set_config('app.yt_cash_change_rm',(tender-due)::text,true);
  elsif p_cash_tendered_rm is not null then raise exception 'invalid_cash_tender';end if;
  result:=private.yt_pos_aged_resolve(o.id,'complete',reason_text,p_method);
 else
  if p_method is not null or p_cash_tendered_rm is not null then raise exception 'invalid_aged_request';end if;
  result:=private.yt_pos_aged_resolve(o.id,'cancel',reason_text,null);
 end if;
 return result;
end $$;

create or replace function public.yt_pos_aged_order_submit(p_order uuid,p_action text,p_reason text,p_method text default null,p_cash_tendered_rm numeric default null) returns jsonb language sql security invoker set search_path='' as $$ select private.yt_pos_aged_order_submit(p_order,p_action,p_reason,p_method,p_cash_tendered_rm) $$;
create or replace function public.yt_pos_aged_order_requests_list() returns jsonb language sql security invoker set search_path='' as $$ select private.yt_pos_aged_order_requests_list() $$;
create or replace function public.yt_pos_aged_order_review(p_request uuid,p_approve boolean,p_note text default '') returns jsonb language sql security invoker set search_path='' as $$ select private.yt_pos_aged_order_review(p_request,p_approve,p_note) $$;
create or replace function public.yt_pos_aged_order_execute(p_order uuid,p_action text,p_reason text,p_method text default null,p_cash_tendered_rm numeric default null) returns jsonb language sql security invoker set search_path='' as $$ select private.yt_pos_aged_order_execute(p_order,p_action,p_reason,p_method,p_cash_tendered_rm) $$;
revoke all on function private.yt_pos_aged_order_submit(uuid,text,text,text,numeric),private.yt_pos_aged_order_requests_list(),private.yt_pos_aged_order_review(uuid,boolean,text),private.yt_pos_aged_order_execute(uuid,text,text,text,numeric) from public,anon,authenticated;
revoke all on function public.yt_pos_aged_order_submit(uuid,text,text,text,numeric),public.yt_pos_aged_order_requests_list(),public.yt_pos_aged_order_review(uuid,boolean,text),public.yt_pos_aged_order_execute(uuid,text,text,text,numeric) from public,anon;
grant execute on function private.yt_pos_aged_order_submit(uuid,text,text,text,numeric),private.yt_pos_aged_order_requests_list(),private.yt_pos_aged_order_review(uuid,boolean,text),private.yt_pos_aged_order_execute(uuid,text,text,text,numeric) to authenticated;
grant execute on function public.yt_pos_aged_order_submit(uuid,text,text,text,numeric),public.yt_pos_aged_order_requests_list(),public.yt_pos_aged_order_review(uuid,boolean,text),public.yt_pos_aged_order_execute(uuid,text,text,text,numeric) to authenticated;
