ALTER TABLE public.yt_member_orders
 ADD COLUMN IF NOT EXISTS backdate_collected_by uuid REFERENCES auth.users(id),
 ADD COLUMN IF NOT EXISTS backdate_collected_at timestamptz,
 ADD COLUMN IF NOT EXISTS backdate_collected_method text,
 ADD COLUMN IF NOT EXISTS backdate_collected_amount numeric(12,2);

CREATE OR REPLACE FUNCTION private.yt_pos_create_order_with_rewards_v4(p_request uuid, p_table text, p_note text, p_items jsonb, p_channel text, p_draft uuid, p_checkout_mode text, p_business_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 data jsonb;
 v_order uuid;
 v_day date := coalesce(p_business_day, private.yt_business_day(clock_timestamp()));
 v_today date := private.yt_business_day(clock_timestamp());
 v_owner boolean := private.yt_work_owner();
 v_building text := coalesce(current_setting('yt.ff.checkout_building', true), '');
 v_status text;
 v_requested date;
 v_effective date;
begin
 if not private.yt_pos_work_staff() then raise exception 'staff_only'; end if;
 if (
   (select count(*) from public.yt_pos_preorder_holds h where h.operator_id=auth.uid() and h.draft_id=p_draft and h.state in ('pending','chosen') and h.expires_at>clock_timestamp())
   + (select count(*) from public.yt_moon_preorder_holds h where h.operator_id=auth.uid() and h.draft_id=p_draft and h.state='held' and h.expires_at>clock_timestamp())
 ) > 1 then raise exception 'only_one_code_per_order'; end if;
 if v_day < date '2020-01-01' or v_day > v_today then raise exception 'invalid_business_day'; end if;
 if v_day < v_today and not (v_owner or private.yt_pos_work_cashier()) then raise exception 'cashier_only'; end if;
 if v_day < v_today and coalesce(p_checkout_mode, '') <> 'pay_now' then
   raise exception 'backdate_requires_pay_now';
 end if;

 -- Finish reward attachment before access-only orders can become fulfilled.
 perform set_config('yt.ff.checkout_building', 'on', true);
 data := private.yt_pos_create_order_with_rewards_v3(p_request,p_table,p_note,p_items,p_channel,p_draft,p_checkout_mode);
 perform set_config('yt.ff.checkout_building', v_building, true);
 v_order := (data->>'id')::uuid;
 if v_order is null then raise exception 'order_not_found'; end if;

 if not coalesce((data->>'idempotent')::boolean, false) then
   if v_day < v_today and v_owner then
     update public.yt_member_orders
       set pos_business_day=v_day, requested_business_day=v_day,
           backdate_approval_status='approved', updated_at=clock_timestamp()
       where id=v_order;
     insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
       values(auth.uid(),'pos.order_backdated','pos_order',v_order,
              jsonb_build_object('business_day',v_day,'approved_by_owner',true));
   elsif v_day < v_today then
     update public.yt_member_orders
       set requested_business_day=v_day, backdate_approval_status='awaiting_payment',
           order_no='TMP-'||upper(substr(replace(v_order::text,'-',''),1,10)),
           updated_at=clock_timestamp()
       where id=v_order;
   end if;
 end if;

 -- Finish preorder hooks before access-only orders are finalised.
 if exists(select 1 from public.yt_freeflow_sessions where order_id=v_order and anchor_item_id is not null) then
   update public.yt_member_orders set status=status where id=v_order;
   select data||jsonb_build_object('status',o.status) into data
     from public.yt_member_orders o where o.id=v_order;
 end if;

 select backdate_approval_status,requested_business_day,pos_business_day
   into v_status,v_requested,v_effective
   from public.yt_member_orders where id=v_order;
 select data||jsonb_build_object('order_no',o.order_no) into data from public.yt_member_orders o where o.id=v_order;
 return data||jsonb_build_object('backdate_approval_status',v_status,
   'requested_business_day',v_requested,'business_day',v_effective);
end;
$function$
;
CREATE OR REPLACE FUNCTION private.yt_pos_action(p_order uuid, p_action text, p_reason text DEFAULT NULL::text, p_method text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v public.yt_member_orders%rowtype;v_cashier boolean:=private.yt_pos_work_cashier();
 v_actor uuid:=auth.uid();v_reason text:=nullif(btrim(coalesce(p_reason,'')),'');v_store_box_only boolean;
 v_claims jsonb:='[]'::jsonb;v_issue jsonb;v_item record;v_result_status text;v_backdate_staged boolean:=false;
begin
 if p_action='fulfilled' and not coalesce(private.yt_pos_work_staff() and (private.yt_work_owner() or private.yt_pos_work_cashier()),false) then raise exception 'cashier_only';end if;
 if not private.yt_pos_work_staff() then raise exception 'staff_only';end if;
 if p_order is null or p_action not in ('accept','reject','fulfilled','paid','cancel') then raise exception 'invalid_action';end if;
 select * into v from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 v_store_box_only:=private.yt_store_box_order_only(p_order);
 if v.created_at<=clock_timestamp()-interval '72 hours' and private.yt_work_owner() and length(btrim(coalesce(p_reason,'')))<2 then raise exception 'reason_required';end if;
 if p_action='accept' then
  if not v_cashier then raise exception 'cashier_only';end if;
  if v.status<>'pending' or v.payment_status<>'unpaid' then raise exception 'order_not_pending';end if;
  update public.yt_member_orders set status='confirmed',accepted_by=v_actor,accepted_at=clock_timestamp(),updated_at=clock_timestamp() where id=p_order;
  if not v_store_box_only then
   insert into public.yt_pos_order_chits(order_id) values(p_order)
   on conflict(order_id) do update set status='queued',issued_at=clock_timestamp(),printed_at=null,printed_by=null;
  end if;
 elsif p_action='reject' then
  if not v_cashier then raise exception 'cashier_only';end if;
  if v.status<>'pending' or v.payment_status<>'unpaid' then raise exception 'order_not_pending';end if;
  if length(coalesce(v_reason,''))<2 or length(v_reason)>300 then raise exception 'reason_required';end if;
  update public.yt_member_orders set status='cancelled',rejected_by=v_actor,rejected_at=clock_timestamp(),reject_reason=v_reason,updated_at=clock_timestamp() where id=p_order;
 elsif p_action='fulfilled' then
  if v.status<>'confirmed' or v.payment_status not in ('unpaid','paid') then raise exception 'order_not_accepted';end if;
  update public.yt_member_orders set status='fulfilled',fulfilled_by=v_actor,fulfilled_at=clock_timestamp(),updated_at=clock_timestamp() where id=p_order;
  if v.payment_status='paid' then
   for v_item in
    select i.id from public.yt_member_order_items i
    join public.yt_store_box_product_rules r on r.product_id=i.product_id and r.active
    where i.order_id=p_order and i.quantity>0 and not exists(select 1 from public.yt_store_boxes b where b.source_order_item_id=i.id and b.cashier_managed) order by i.id
   loop
    v_issue:=private.yt_store_box_issue(v_item.id,gen_random_uuid(),gen_random_uuid(),2);
    v_claims:=v_claims||jsonb_build_array(v_issue);
   end loop;
  end if;
 elsif p_action='paid' then
  if v.backdate_approval_status='pending' then raise exception 'backdate_approval_pending';end if;
  if p_method='duitnow' and not v_cashier then raise exception 'cashier_only';end if;
  if v.payment_status<>'unpaid' or v.status not in ('confirmed','fulfilled') then raise exception 'order_not_served';end if;
  if p_method is null or btrim(p_method)='' then p_method:='foodcourt';end if;
  if p_method not in ('foodcourt','cash','duitnow','card','bank_transfer','other') then raise exception 'invalid_payment_method';end if;
  if v.backdate_approval_status='awaiting_payment' then
   update public.yt_member_orders set
    backdate_collected_by=v_actor,backdate_collected_at=clock_timestamp(),
    backdate_collected_method=p_method,
    backdate_collected_amount=coalesce((private.yt_pos_cart_summary(p_order)->>'payable_rm')::numeric,v.amount_rm),
    backdate_approval_status='pending',updated_at=clock_timestamp()
   where id=p_order;
   insert into public.yt_pos_order_backdate_requests(order_id,requested_business_day,requester_id)
    values(p_order,v.requested_business_day,v_actor) on conflict(order_id) do update
     set requested_business_day=excluded.requested_business_day,requester_id=excluded.requester_id,
         reviewer_id=null,status='pending',created_at=clock_timestamp(),reviewed_at=null,review_note=null;
   v_backdate_staged:=true;
  else
   v_result_status:=case when v.status='fulfilled' or v_store_box_only then 'fulfilled' else 'confirmed' end;
   update public.yt_member_orders set status=v_result_status,
    fulfilled_by=case when v_result_status='fulfilled' and v.status='confirmed' then v_actor else fulfilled_by end,
    fulfilled_at=case when v_result_status='fulfilled' and v.status='confirmed' then clock_timestamp() else fulfilled_at end,
    payment_status='paid',paid_by=v_actor,paid_at=clock_timestamp(),payment_method=p_method,updated_at=clock_timestamp()
   where id=p_order;
   if v_result_status='fulfilled' then
    for v_item in
     select i.id from public.yt_member_order_items i
     join public.yt_store_box_product_rules r on r.product_id=i.product_id and r.active
     where i.order_id=p_order and i.quantity>0 and not exists(select 1 from public.yt_store_boxes b where b.source_order_item_id=i.id and b.cashier_managed) order by i.id
    loop
     v_issue:=private.yt_store_box_issue(v_item.id,gen_random_uuid(),gen_random_uuid(),2);
     v_claims:=v_claims||jsonb_build_array(v_issue);
    end loop;
   end if;
  end if;
 elsif p_action='cancel' then
  if not v_cashier then raise exception 'cashier_only';end if;
  if v.status not in ('pending','confirmed') or v.payment_status<>'unpaid' then raise exception 'order_cannot_cancel';end if;
  if length(coalesce(v_reason,''))<2 or length(v_reason)>300 then raise exception 'reason_required';end if;
  update public.yt_member_orders set status='cancelled',rejected_by=v_actor,rejected_at=clock_timestamp(),reject_reason=v_reason,updated_at=clock_timestamp() where id=p_order;
  update public.yt_pos_order_chits set status='cancelled' where order_id=p_order;
 end if;
 insert into public.yt_pos_order_events(order_id,actor_id,event_type,source,note)
 values(p_order,v_actor,case when p_action='fulfilled' then 'fulfilled' when p_action='paid' and v_backdate_staged then 'backdate_payment_recorded' when p_action='paid' then 'paid' when p_action in ('reject','cancel') then case when p_action='reject' then 'rejected' else 'cancelled' end else 'accepted' end,
  case when v_cashier then 'cashier' else 'staff' end,case when p_action='paid' then p_method else v_reason end);
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(v_actor,'pos.'||p_action,'pos_order',p_order,jsonb_build_object('payment_method',p_method,'note',v_reason,'store_box_claims',jsonb_array_length(v_claims)));
 select * into v from public.yt_member_orders where id=p_order;
 return jsonb_build_object('ok',true,'order_id',p_order,'order_no',v.order_no,'action',p_action,'status',v.status,
  'payment_status',v.payment_status,'backdate_approval_pending',v_backdate_staged,'store_box_claims',v_claims);
end $function$
;
CREATE OR REPLACE FUNCTION private.yt_pos_owner_backdate_request_review(p_request uuid, p_approve boolean, p_note text DEFAULT ''::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare q public.yt_pos_order_backdate_requests%rowtype; o public.yt_member_orders%rowtype; note_text text:=nullif(btrim(coalesce(p_note,'')),'');
begin
 if not private.yt_work_owner() then raise exception 'owner_only';end if;
 if p_request is null or p_approve is null then raise exception 'invalid_backdate_request';end if;
 if not p_approve and length(coalesce(note_text,'')) not between 2 and 300 then raise exception 'reason_required';end if;
 select * into q from public.yt_pos_order_backdate_requests where id=p_request for update;
 if not found or q.status<>'pending' then raise exception 'backdate_request_not_pending';end if;
 select * into o from public.yt_member_orders where id=q.order_id and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 if p_approve then
  if o.payment_status<>'unpaid' or o.status in ('cancelled','rejected','refunded')
   or o.backdate_collected_at is null or o.backdate_collected_by is null
   or o.backdate_collected_method is null then raise exception 'backdate_payment_not_recorded';end if;
  if abs(coalesce((private.yt_pos_cart_summary(o.id)->>'payable_rm')::numeric,0)-coalesce(o.backdate_collected_amount,0))>=0.01 then
   raise exception 'backdate_reapply_amount_mismatch';
  end if;
  update public.yt_member_orders set pos_business_day=q.requested_business_day,
   order_no='YT'||to_char(clock_timestamp() at time zone 'Asia/Kuala_Lumpur','YYMMDD')||'-'||lpad(nextval('public.yt_pos_order_serial'::regclass)::text,6,'0'),
   backdate_approval_status='approved',payment_status='paid',payment_method=o.backdate_collected_method,
   paid_by=o.backdate_collected_by,paid_at=o.backdate_collected_at,updated_at=clock_timestamp()
   where id=o.id;
  update public.yt_pos_order_backdate_requests set status='approved',reviewer_id=auth.uid(),
   reviewed_at=clock_timestamp(),review_note=note_text where id=q.id;
 else
  update public.yt_member_orders set backdate_approval_status='rejected',updated_at=clock_timestamp() where id=o.id;
  update public.yt_pos_order_backdate_requests set status='rejected',reviewer_id=auth.uid(),
   reviewed_at=clock_timestamp(),review_note=note_text where id=q.id;
 end if;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),case when p_approve then 'pos.order_backdate_approved' else 'pos.order_backdate_rejected' end,
  'pos_order',o.id,jsonb_build_object('business_day',q.requested_business_day,'note',note_text));
 return jsonb_build_object('ok',true,'order_id',o.id,'status',case when p_approve then 'approved' else 'rejected' end,
  'business_day',case when p_approve then q.requested_business_day else null end);
end;$function$
;
CREATE OR REPLACE FUNCTION private.yt_pos_owner_backdate_requests_list()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare rows jsonb;
begin
 if not private.yt_work_owner() then raise exception 'owner_only';end if;
 select coalesce(jsonb_agg(jsonb_build_object(
  'id',q.id,'order_id',q.order_id,'order_no',o.order_no,'table_label',o.table_label,
  'requested_business_day',q.requested_business_day,'status',q.status,'created_at',q.created_at,
  'order_created_at',o.created_at,'notes',o.notes,'amount_rm',o.amount_rm,'payment_status',case when o.backdate_collected_at is not null and o.payment_status='unpaid' then 'collected_pending_approval' else o.payment_status end,
  'collected_amount',o.backdate_collected_amount,'collected_method',o.backdate_collected_method,
  'reviewed_at',q.reviewed_at,'review_note',q.review_note,
  'requester_name',coalesce(w.username,'Cashier'),'created_by_name',coalesce(cw.username,'Cashier'),
  'reviewer_name',coalesce(r.username,'Owner'),
  'items',coalesce((select jsonb_agg(jsonb_build_object(
   'id',i.id,'product_id',i.product_id,'name',i.item_name,'quantity',i.quantity,
   'unit_price_rm',i.unit_price_rm,'line_total_rm',i.quantity*i.unit_price_rm
  ) order by i.item_name) from public.yt_member_order_items i
   where i.order_id=o.id and i.quantity>0),'[]'::jsonb)
 ) order by (q.status='pending') desc,q.created_at desc),'[]'::jsonb)
 into rows from (
  select * from public.yt_pos_order_backdate_requests order by created_at desc limit 100
 ) q join public.yt_member_orders o on o.id=q.order_id
 left join public.work_accounts w on w.auth_user_id=q.requester_id
 left join public.work_accounts cw on cw.auth_user_id=o.created_by
 left join public.work_accounts r on r.auth_user_id=q.reviewer_id;
 return rows;
end;$function$
;
CREATE OR REPLACE FUNCTION private.yt_pos_backdate_request_reapply(p_order uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
declare o public.yt_member_orders%rowtype; q public.yt_pos_order_backdate_requests%rowtype; payable numeric(12,2);
begin
 if not private.yt_pos_work_cashier() then raise exception 'cashier_only';end if;
 select * into o from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found or o.order_no not like 'TMP-%' or o.backdate_approval_status<>'rejected'
  or o.payment_status<>'unpaid' or o.backdate_collected_at is null then raise exception 'backdate_reapply_not_available';end if;
 if o.status in ('cancelled','rejected','refunded') then raise exception 'order_not_editable';end if;
 payable:=coalesce((private.yt_pos_cart_summary(o.id)->>'payable_rm')::numeric,0);
 if abs(payable-o.backdate_collected_amount)>=0.01 then raise exception 'backdate_reapply_amount_mismatch';end if;
 select * into q from public.yt_pos_order_backdate_requests where order_id=o.id for update;
 if not found or q.status<>'rejected' then raise exception 'backdate_reapply_not_available';end if;
 update public.yt_pos_order_backdate_requests set status='pending',
  requested_business_day=o.requested_business_day,requester_id=auth.uid(),
  reviewer_id=null,created_at=clock_timestamp(),reviewed_at=null,review_note=null where id=q.id;
 update public.yt_member_orders set backdate_approval_status='pending',updated_at=clock_timestamp() where id=o.id;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'pos.order_backdate_reapplied','pos_order',o.id,
  jsonb_build_object('business_day',o.requested_business_day,'collected_amount',o.backdate_collected_amount));
 return jsonb_build_object('ok',true,'order_id',o.id,'order_no',o.order_no,'status','pending');
end;$function$;
CREATE OR REPLACE FUNCTION public.yt_pos_backdate_request_reapply(p_order uuid)
RETURNS jsonb LANGUAGE sql SET search_path='' AS $function$
 select private.yt_pos_backdate_request_reapply(p_order);
$function$;
GRANT EXECUTE ON FUNCTION public.yt_pos_backdate_request_reapply(uuid) TO authenticated;
