-- Stage payment deltas and support direct Owner cancellation or Cashier cancellation requests for rejected backdate temp orders.
ALTER TABLE public.yt_member_orders
 ADD COLUMN IF NOT EXISTS backdate_collection_parts jsonb NOT NULL DEFAULT '[]'::jsonb;
ALTER TABLE public.yt_pos_order_backdate_requests
 ADD COLUMN IF NOT EXISTS request_action text NOT NULL DEFAULT 'backdate';
DO $$
BEGIN
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='yt_member_orders_backdate_collection_parts_array_check') THEN
  ALTER TABLE public.yt_member_orders ADD CONSTRAINT yt_member_orders_backdate_collection_parts_array_check
   CHECK (jsonb_typeof(backdate_collection_parts)='array');
 END IF;
 IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname='yt_pos_order_backdate_requests_request_action_check') THEN
  ALTER TABLE public.yt_pos_order_backdate_requests ADD CONSTRAINT yt_pos_order_backdate_requests_request_action_check
   CHECK (request_action IN ('backdate','cancel'));
 END IF;
END $$;

CREATE OR REPLACE FUNCTION private.yt_pos_action(p_order uuid, p_action text, p_reason text DEFAULT NULL::text, p_method text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v public.yt_member_orders%rowtype;v_cashier boolean:=private.yt_pos_work_cashier();
 v_actor uuid:=auth.uid();v_reason text:=nullif(btrim(coalesce(p_reason,'')),'');v_store_box_only boolean;
 v_claims jsonb:='[]'::jsonb;v_issue jsonb;v_item record;v_result_status text;v_backdate_staged boolean:=false;v_backdate_request uuid;v_backdate_amount numeric(12,2);v_backdate_at timestamptz;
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
  if v.backdate_approval_status='cancel_pending' then raise exception 'backdate_cancel_pending';end if;
  if p_method='duitnow' and not v_cashier then raise exception 'cashier_only';end if;
  if v.payment_status<>'unpaid' or v.status not in ('confirmed','fulfilled') then raise exception 'order_not_served';end if;
  if p_method is null or btrim(p_method)='' then p_method:='foodcourt';end if;
  if p_method not in ('foodcourt','cash','duitnow','card','bank_transfer','other') then raise exception 'invalid_payment_method';end if;
  if v.backdate_approval_status='awaiting_payment' then
   v_backdate_amount:=coalesce((private.yt_pos_cart_summary(p_order)->>'payable_rm')::numeric,v.amount_rm);
   v_backdate_at:=clock_timestamp();
   update public.yt_member_orders set
    backdate_collected_by=v_actor,backdate_collected_at=v_backdate_at,
    backdate_collected_method=p_method,
    backdate_collected_amount=v_backdate_amount,
    backdate_collection_parts=jsonb_build_array(jsonb_build_object('request_id',gen_random_uuid(),
     'kind','sale','amount_rm',v_backdate_amount,'method',p_method,'actor_id',v_actor,'received_at',v_backdate_at)),
    updated_at=clock_timestamp()
   where id=p_order;
   insert into public.yt_pos_order_backdate_requests(order_id,requested_business_day,requester_id)
    values(p_order,v.requested_business_day,v_actor) on conflict(order_id) do update
     set requested_business_day=excluded.requested_business_day,requester_id=excluded.requester_id,
         reviewer_id=null,status='pending',created_at=clock_timestamp(),reviewed_at=null,review_note=null
    returning id into v_backdate_request;
   if private.yt_work_owner() then
    perform private.yt_pos_owner_backdate_request_review(v_backdate_request,true,'');
   else
    update public.yt_member_orders set backdate_approval_status='pending',updated_at=clock_timestamp()
     where id=p_order;
    v_backdate_staged:=true;
   end if;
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
 values(p_order,v_actor,case when p_action='fulfilled' then 'fulfilled' when p_action='paid' then 'paid' when p_action in ('reject','cancel') then case when p_action='reject' then 'rejected' else 'cancelled' end else 'accepted' end,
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
 if q.request_action='cancel' then
  if p_approve then
   if o.backdate_approval_status<>'cancel_pending' or o.payment_status<>'unpaid'
    or o.order_no not like 'TMP-%' or coalesce(o.backdate_collected_amount,0)<=0
    or length(coalesce(note_text,''))<2 then raise exception 'backdate_cancel_not_available';end if;
   update public.yt_member_orders set status='refunded',payment_status='refunded',
    backdate_approval_status='rejected',updated_at=clock_timestamp() where id=o.id;
   insert into public.yt_pos_order_events(order_id,actor_id,event_type,source,note)
    values(o.id,auth.uid(),'cancelled',case when private.yt_pos_work_cashier() then 'cashier' else 'staff' end,'Owner 已确认退款并取消临时回填单 · '||note_text);
   update public.yt_pos_order_backdate_requests set status='approved',reviewer_id=auth.uid(),
    reviewed_at=clock_timestamp(),review_note=note_text where id=q.id;
  else
   update public.yt_member_orders set backdate_approval_status='rejected',updated_at=clock_timestamp() where id=o.id;
   update public.yt_pos_order_backdate_requests set status='rejected',reviewer_id=auth.uid(),
    reviewed_at=clock_timestamp(),review_note=note_text where id=q.id;
  end if;
 else
  if p_approve then
   if o.payment_status<>'unpaid' or o.status in ('cancelled','rejected','refunded')
    or o.backdate_collected_at is null or o.backdate_collected_by is null
    or o.backdate_collected_method is null then raise exception 'backdate_payment_not_recorded';end if;
   if abs(coalesce((private.yt_pos_cart_summary(o.id)->>'payable_rm')::numeric,0)-coalesce(o.backdate_collected_amount,0))>=0.01 then
    raise exception 'backdate_adjustment_required';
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
 end if;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),case when q.request_action='cancel' and p_approve then 'pos.backdate_cancel_approved' when q.request_action='cancel' and not p_approve then 'pos.backdate_cancel_rejected' when p_approve then 'pos.order_backdate_approved' else 'pos.order_backdate_rejected' end,
  'pos_order',o.id,jsonb_build_object('business_day',q.requested_business_day,'note',note_text));
 return jsonb_build_object('ok',true,'order_id',o.id,'status',case when p_approve then 'approved' else 'rejected' end,
  'business_day',case when p_approve then q.requested_business_day else null end);
end;$function$
;

CREATE OR REPLACE FUNCTION private.yt_pos_backdate_request_reapply(p_order uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $function$
declare o public.yt_member_orders%rowtype; q public.yt_pos_order_backdate_requests%rowtype; payable numeric(12,2);
begin
 if not (private.yt_pos_work_cashier() or private.yt_work_owner()) then raise exception 'cashier_only';end if;
 select * into o from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found or o.order_no not like 'TMP-%' or o.backdate_approval_status<>'rejected'
  or o.payment_status<>'unpaid' or o.backdate_collected_at is null then raise exception 'backdate_reapply_not_available';end if;
 if o.status in ('cancelled','rejected','refunded') then raise exception 'order_not_editable';end if;
 payable:=coalesce((private.yt_pos_cart_summary(o.id)->>'payable_rm')::numeric,0);
 if abs(payable-coalesce(o.backdate_collected_amount,0))>=0.01 then raise exception 'backdate_adjustment_required';end if;
 select * into q from public.yt_pos_order_backdate_requests where order_id=o.id for update;
 if not found or q.status<>'rejected' then raise exception 'backdate_reapply_not_available';end if;
 update public.yt_pos_order_backdate_requests set status='pending',request_action='backdate',
  requested_business_day=o.requested_business_day,requester_id=auth.uid(),
  reviewer_id=null,created_at=clock_timestamp(),reviewed_at=null,review_note=null where id=q.id;
 update public.yt_member_orders set backdate_approval_status='pending',updated_at=clock_timestamp() where id=o.id;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'pos.order_backdate_reapplied','pos_order',o.id,
  jsonb_build_object('business_day',o.requested_business_day,'collected_amount',o.backdate_collected_amount));
 return jsonb_build_object('ok',true,'order_id',o.id,'order_no',o.order_no,'status','pending');
end;$function$;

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
  'requested_business_day',q.requested_business_day,'status',q.status,'request_action',q.request_action,'created_at',q.created_at,
  'order_created_at',o.created_at,'notes',o.notes,'amount_rm',o.amount_rm,'payment_status',case when q.request_action='cancel' and o.backdate_approval_status='cancel_pending' then 'collected_pending_cancel' when o.backdate_collected_at is not null and o.payment_status='unpaid' then 'collected_pending_approval' else o.payment_status end,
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



CREATE OR REPLACE FUNCTION private.yt_pos_payment_capture()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare j jsonb;amount numeric(12,2);entry_kind text;entry_method text;entry_actor uuid;entry_time timestamptz;entry_request uuid;
begin
 if new.source='future_pos' and new.payment_status='paid' and old.payment_status<>'paid' then
  if jsonb_typeof(new.backdate_collection_parts)='array' and jsonb_array_length(new.backdate_collection_parts)>0 then
   for j in select value from jsonb_array_elements(new.backdate_collection_parts) loop
    amount:=abs(coalesce((j->>'amount_rm')::numeric,0));
    entry_kind:=case when j->>'kind'='refund' then 'refund' when j->>'kind'='adjustment' then 'adjustment' else 'sale' end;
    if entry_kind='refund' then amount:=-amount;end if;
    entry_method:=coalesce(nullif(j->>'method',''),new.payment_method);
    entry_actor:=nullif(j->>'actor_id','')::uuid;
    entry_time:=coalesce(nullif(j->>'received_at','')::timestamptz,new.paid_at);
    entry_request:=coalesce(nullif(j->>'request_id','')::uuid,gen_random_uuid());
    if amount<>0 then
     insert into public.yt_pos_payment_entries(order_id,request_id,method,amount_rm,kind,received_at,business_day,actor_id)
     values(new.id,entry_request,entry_method,amount,entry_kind,entry_time,
      coalesce(new.pos_business_day,private.yt_business_day(new.created_at)),entry_actor);
    end if;
   end loop;
  else
   amount:=case when new.backdate_collected_at is not null then coalesce(new.backdate_collected_amount,new.amount_rm) else new.amount_rm end;
   if amount<>0 then
    insert into public.yt_pos_payment_entries(order_id,request_id,method,amount_rm,kind,received_at,business_day,actor_id)
    values(new.id,gen_random_uuid(),new.payment_method,amount,'sale',new.paid_at,
     coalesce(new.pos_business_day,private.yt_business_day(new.created_at)),new.paid_by);
   end if;
  end if;
 end if;
 return new;
end;
$function$;


CREATE OR REPLACE FUNCTION private.yt_pos_backdate_collect_adjustment(p_order uuid,p_amount numeric,p_method text,p_request uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare o public.yt_member_orders%rowtype;q public.yt_pos_order_backdate_requests%rowtype;
 payable numeric(12,2);due numeric(12,2);parts jsonb;existing jsonb;now_at timestamptz:=clock_timestamp();
begin
 if not (private.yt_pos_work_cashier() or private.yt_work_owner()) then raise exception 'cashier_only';end if;
 if p_request is null or p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2)
  or p_method is null or p_method not in ('foodcourt','cash','duitnow','card','bank_transfer','other') then raise exception 'invalid_adjustment_payment';end if;
 select * into o from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 if coalesce(o.order_no,'') not like 'TMP-%' or o.backdate_approval_status<>'rejected'
  or o.payment_status<>'unpaid' or o.backdate_collected_at is null
  or o.status not in ('pending','confirmed') then raise exception 'backdate_adjustment_not_available';end if;
 select * into q from public.yt_pos_order_backdate_requests where order_id=p_order for update;
 if not found or q.status<>'rejected' or q.request_action<>'backdate' then raise exception 'backdate_adjustment_not_available';end if;
 select value into existing from jsonb_array_elements(coalesce(o.backdate_collection_parts,'[]'::jsonb))
  where value->>'request_id'=p_request::text limit 1;
 if existing is not null then
  if abs(coalesce((existing->>'amount_rm')::numeric,0)-p_amount)>=0.01 or existing->>'method'<>p_method then raise exception 'request_conflict';end if;
  return jsonb_build_object('ok',true,'order_id',o.id,'collected_amount',o.backdate_collected_amount,'retried',true);
 end if;
 payable:=coalesce((private.yt_pos_cart_summary(p_order)->>'payable_rm')::numeric,o.amount_rm);
 due:=round(payable-coalesce(o.backdate_collected_amount,0),2);
 if due<=0 or abs(due-p_amount)>=0.01 then raise exception 'backdate_adjustment_not_due';end if;
 parts:=coalesce(o.backdate_collection_parts,'[]'::jsonb);
 if jsonb_typeof(parts)<>'array' then parts:='[]'::jsonb;end if;
 if jsonb_array_length(parts)=0 and coalesce(o.backdate_collected_amount,0)>0 then
  parts:=parts||jsonb_build_array(jsonb_build_object('request_id',gen_random_uuid(),
   'kind','sale','amount_rm',o.backdate_collected_amount,'method',o.backdate_collected_method,
   'actor_id',o.backdate_collected_by,'received_at',o.backdate_collected_at));
 end if;
 parts:=parts||jsonb_build_array(jsonb_build_object('request_id',p_request,'kind','sale','amount_rm',p_amount,
  'method',p_method,'actor_id',auth.uid(),'received_at',now_at));
 update public.yt_member_orders set backdate_collected_amount=coalesce(backdate_collected_amount,0)+p_amount,
  backdate_collection_parts=parts,backdate_collected_by=auth.uid(),backdate_collected_at=now_at,
  backdate_collected_method=p_method,updated_at=now_at where id=p_order;
 insert into public.yt_pos_order_events(order_id,actor_id,event_type,source,note)
 values(p_order,auth.uid(),'paid',case when private.yt_pos_work_cashier() then 'cashier' else 'staff' end,'回填差额暂收 '||p_amount::text||' · '||p_method);
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'pos.backdate_adjustment_staged','pos_order',p_order,
  jsonb_build_object('amount_rm',p_amount,'method',p_method,'request_id',p_request,'new_collected_amount',coalesce(o.backdate_collected_amount,0)+p_amount));
 return jsonb_build_object('ok',true,'order_id',p_order,'order_no',o.order_no,
  'collected_amount',coalesce(o.backdate_collected_amount,0)+p_amount,'payable_amount',payable,'remaining_amount',round(payable-(coalesce(o.backdate_collected_amount,0)+p_amount),2));
end;$function$;
CREATE OR REPLACE FUNCTION public.yt_pos_backdate_collect_adjustment(p_order uuid,p_amount numeric,p_method text,p_request uuid)
RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $function$
 select private.yt_pos_backdate_collect_adjustment($1,$2,$3,$4)
$function$;
REVOKE ALL ON FUNCTION public.yt_pos_backdate_collect_adjustment(uuid,numeric,text,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.yt_pos_backdate_collect_adjustment(uuid,numeric,text,uuid) TO authenticated;


CREATE OR REPLACE FUNCTION private.yt_pos_backdate_refund_adjustment(p_order uuid,p_amount numeric,p_method text,p_note text,p_request uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare o public.yt_member_orders%rowtype;q public.yt_pos_order_backdate_requests%rowtype;
 payable numeric(12,2);overpaid numeric(12,2);parts jsonb;existing jsonb;now_at timestamptz:=clock_timestamp();
begin
 if not private.yt_work_owner() then raise exception 'owner_only';end if;
 if p_request is null or p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2)
  or p_method is null or p_method not in ('foodcourt','cash','duitnow','card','bank_transfer','other')
  or length(btrim(coalesce(p_note,'')))<2 or length(btrim(p_note))>300 then raise exception 'invalid_adjustment_payment';end if;
 select * into o from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 if coalesce(o.order_no,'') not like 'TMP-%' or o.backdate_approval_status<>'rejected'
  or o.payment_status<>'unpaid' or o.backdate_collected_at is null
  or o.status not in ('pending','confirmed') then raise exception 'backdate_adjustment_not_available';end if;
 select * into q from public.yt_pos_order_backdate_requests where order_id=p_order for update;
 if not found or q.status<>'rejected' or q.request_action<>'backdate' then raise exception 'backdate_adjustment_not_available';end if;
 select value into existing from jsonb_array_elements(coalesce(o.backdate_collection_parts,'[]'::jsonb))
  where value->>'request_id'=p_request::text limit 1;
 if existing is not null then
  if abs(coalesce((existing->>'amount_rm')::numeric,0)-p_amount)>=0.01 or existing->>'method'<>p_method then raise exception 'request_conflict';end if;
  return jsonb_build_object('ok',true,'order_id',o.id,'collected_amount',o.backdate_collected_amount,'retried',true);
 end if;
 payable:=coalesce((private.yt_pos_cart_summary(p_order)->>'payable_rm')::numeric,o.amount_rm);
 overpaid:=round(coalesce(o.backdate_collected_amount,0)-payable,2);
 if overpaid<=0 or abs(overpaid-p_amount)>=0.01 then raise exception 'backdate_refund_not_due';end if;
 parts:=coalesce(o.backdate_collection_parts,'[]'::jsonb);
 if jsonb_typeof(parts)<>'array' then parts:='[]'::jsonb;end if;
 if jsonb_array_length(parts)=0 and coalesce(o.backdate_collected_amount,0)>0 then
  parts:=parts||jsonb_build_array(jsonb_build_object('request_id',gen_random_uuid(),
   'kind','sale','amount_rm',o.backdate_collected_amount,'method',o.backdate_collected_method,
   'actor_id',o.backdate_collected_by,'received_at',o.backdate_collected_at));
 end if;
 parts:=parts||jsonb_build_array(jsonb_build_object('request_id',p_request,'kind','refund','amount_rm',p_amount,
  'method',p_method,'actor_id',auth.uid(),'received_at',now_at,'note',btrim(p_note)));
 update public.yt_member_orders set backdate_collected_amount=coalesce(backdate_collected_amount,0)-p_amount,
  backdate_collection_parts=parts,backdate_collected_by=auth.uid(),backdate_collected_at=now_at,
  backdate_collected_method=p_method,updated_at=now_at where id=p_order;
 insert into public.yt_pos_order_events(order_id,actor_id,event_type,source,note)
 values(p_order,auth.uid(),'payment_reversed',case when private.yt_pos_work_cashier() then 'cashier' else 'staff' end,'回填差额暂退款 '||p_amount::text||' · '||p_method||' · '||btrim(p_note));
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'pos.backdate_adjustment_refunded','pos_order',p_order,
  jsonb_build_object('amount_rm',p_amount,'method',p_method,'request_id',p_request,'new_collected_amount',coalesce(o.backdate_collected_amount,0)-p_amount,'note',btrim(p_note)));
 return jsonb_build_object('ok',true,'order_id',p_order,'order_no',o.order_no,
  'collected_amount',coalesce(o.backdate_collected_amount,0)-p_amount,'payable_amount',payable,'remaining_amount',round(payable-(coalesce(o.backdate_collected_amount,0)-p_amount),2));
end;$function$;
CREATE OR REPLACE FUNCTION public.yt_pos_backdate_refund_adjustment(p_order uuid,p_amount numeric,p_method text,p_note text,p_request uuid)
RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $function$
 select private.yt_pos_backdate_refund_adjustment($1,$2,$3,$4,$5)
$function$;
REVOKE ALL ON FUNCTION public.yt_pos_backdate_refund_adjustment(uuid,numeric,text,text,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.yt_pos_backdate_refund_adjustment(uuid,numeric,text,text,uuid) TO authenticated;


CREATE OR REPLACE FUNCTION private.yt_pos_backdate_cancel_request(p_order uuid,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare o public.yt_member_orders%rowtype;q public.yt_pos_order_backdate_requests%rowtype;reason_text text:=btrim(coalesce(p_reason,''));
begin
 if not private.yt_pos_work_cashier() or private.yt_work_owner() then raise exception 'cashier_only';end if;
 if length(reason_text) not between 3 and 300 then raise exception 'reason_required';end if;
 select * into o from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 if coalesce(o.order_no,'') not like 'TMP-%' or o.backdate_approval_status<>'rejected'
  or o.payment_status<>'unpaid' or coalesce(o.backdate_collected_amount,0)<=0 then raise exception 'backdate_cancel_not_available';end if;
 select * into q from public.yt_pos_order_backdate_requests where order_id=p_order for update;
 if not found or q.status<>'rejected' then raise exception 'backdate_cancel_not_available';end if;
 update public.yt_pos_order_backdate_requests set status='pending',request_action='cancel',
  requester_id=auth.uid(),reviewer_id=null,created_at=clock_timestamp(),reviewed_at=null,review_note=reason_text
  where id=q.id;
 update public.yt_member_orders set backdate_approval_status='cancel_pending',updated_at=clock_timestamp() where id=p_order;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'pos.backdate_cancel_requested','pos_order',p_order,
  jsonb_build_object('reason',reason_text,'refund_amount_rm',o.backdate_collected_amount));
 return jsonb_build_object('ok',true,'order_id',p_order,'order_no',o.order_no,'status','cancel_pending');
end;$function$;
CREATE OR REPLACE FUNCTION public.yt_pos_backdate_cancel_request(p_order uuid,p_reason text)
RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $function$
 select private.yt_pos_backdate_cancel_request($1,$2)
$function$;
REVOKE ALL ON FUNCTION public.yt_pos_backdate_cancel_request(uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.yt_pos_backdate_cancel_request(uuid,text) TO authenticated;


CREATE OR REPLACE FUNCTION private.yt_pos_backdate_cancel_direct(p_order uuid,p_reason text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare o public.yt_member_orders%rowtype;q public.yt_pos_order_backdate_requests%rowtype;reason_text text:=btrim(coalesce(p_reason,''));
begin
 if not private.yt_work_owner() then raise exception 'owner_only';end if;
 if length(reason_text) not between 3 and 300 then raise exception 'reason_required';end if;
 select * into o from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 if coalesce(o.order_no,'') not like 'TMP-%' or o.backdate_approval_status<>'rejected'
  or o.payment_status<>'unpaid' or coalesce(o.backdate_collected_amount,0)<=0 then raise exception 'backdate_cancel_not_available';end if;
 select * into q from public.yt_pos_order_backdate_requests where order_id=p_order for update;
 if not found or q.status<>'rejected' then raise exception 'backdate_cancel_not_available';end if;
 update public.yt_member_orders set status='refunded',payment_status='refunded',
  backdate_approval_status='rejected',updated_at=clock_timestamp() where id=p_order;
 update public.yt_pos_order_backdate_requests set status='approved',request_action='cancel',
  reviewer_id=auth.uid(),reviewed_at=clock_timestamp(),review_note=reason_text where id=q.id;
 insert into public.yt_pos_order_events(order_id,actor_id,event_type,source,note)
 values(p_order,auth.uid(),'cancelled',case when private.yt_pos_work_cashier() then 'cashier' else 'staff' end,
  'Owner 已确认退款并取消临时回填单 · '||reason_text);
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'pos.backdate_cancelled','pos_order',p_order,
  jsonb_build_object('reason',reason_text,'refund_amount_rm',o.backdate_collected_amount,'refund_confirmed_by_owner',true));
 return jsonb_build_object('ok',true,'order_id',p_order,'order_no',o.order_no,'status','refunded',
  'refund_amount_rm',o.backdate_collected_amount);
end;$function$;
CREATE OR REPLACE FUNCTION public.yt_pos_backdate_cancel_direct(p_order uuid,p_reason text)
RETURNS jsonb LANGUAGE sql SET search_path TO '' AS $function$
 select private.yt_pos_backdate_cancel_direct($1,$2)
$function$;
REVOKE ALL ON FUNCTION public.yt_pos_backdate_cancel_direct(uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.yt_pos_backdate_cancel_direct(uuid,text) TO authenticated;

