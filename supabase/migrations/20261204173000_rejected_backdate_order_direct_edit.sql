-- Directly edit rejected temporary backdate orders without creating a normal revision request.
CREATE OR REPLACE FUNCTION private.yt_pos_backdate_rejected_edit(
 p_order uuid,
 p_items jsonb,
 p_reason text,
 p_table text,
 p_note text,
 p_expected_updated timestamptz,
 p_business_day date,
 p_request uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
 v public.yt_member_orders%rowtype;
 q public.yt_pos_order_backdate_requests%rowtype;
 r jsonb;
 j jsonb;
 clean_items jsonb;
 item uuid;
 idx integer;
 keep uuid[]:='{}';
 before_state jsonb;
 after_state jsonb;
 payload jsonb;
 done public.yt_pos_order_revisions%rowtype;
 v_is_owner boolean:=private.yt_work_owner();
 v_is_cashier boolean:=private.yt_pos_work_cashier();
begin
 if not (v_is_owner or v_is_cashier) then raise exception 'cashier_only';end if;
 if p_order is null or p_request is null or p_expected_updated is null
  or length(btrim(coalesce(p_reason,''))) not between 3 and 300
  or length(coalesce(p_table,''))>32 or length(coalesce(p_note,''))>600
  or p_business_day is null
  or p_business_day<date '2020-01-01'
  or p_business_day>private.yt_business_day(clock_timestamp())
  or p_items is null or jsonb_typeof(p_items)<>'array' then
  raise exception 'invalid_order_revision';
 end if;

 payload:=jsonb_build_object('order',p_order,'items',p_items,'reason',btrim(p_reason),
  'table',nullif(btrim(coalesce(p_table,'')),''),'note',nullif(btrim(coalesce(p_note,'')),''),
  'expected',p_expected_updated,'business_day',p_business_day);
 perform pg_advisory_xact_lock(781943081);
 perform 1 from public.yt_freeflow_sessions where order_id=p_order for update;
 select * into v from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 select * into done from public.yt_pos_order_revisions where request_id=p_request;
 if found then
  if done.order_id<>p_order or (done.request_payload->>'actor_id') is distinct from auth.uid()::text
   or (done.request_payload-'actor_id') is distinct from payload then raise exception 'request_conflict';end if;
  return done.after_state||jsonb_build_object('ok',true,'retried',true);
 end if;
 if v.order_no not like 'TMP-%' or v.backdate_approval_status<>'rejected'
  or v.payment_status<>'unpaid' or v.backdate_collected_at is null
  or v.status not in ('pending','confirmed') then raise exception 'order_not_editable';end if;
 if v.updated_at<>p_expected_updated then raise exception 'order_changed_reload';end if;
 select * into q from public.yt_pos_order_backdate_requests where order_id=p_order for update;
 if not found or q.status<>'rejected' then raise exception 'order_not_editable';end if;
 if exists(select 1 from public.yt_pos_reward_holds h where h.order_id=p_order and h.state in ('ready','reserved')) then
  raise exception 'release_coupon_before_edit';
 end if;
 if not v_is_owner then
  select coalesce(jsonb_agg(value-'unit_price_rm' order by ordinality),'[]'::jsonb)
   into clean_items from jsonb_array_elements(p_items) with ordinality as x(value,ordinality);
 else
  clean_items:=p_items;
 end if;
 r:=private.yt_pos_revision_lines(p_order,clean_items,false);
 before_state:=to_jsonb(v)||jsonb_build_object(
  'items',(select coalesce(jsonb_agg(to_jsonb(i) order by i.id),'[]'::jsonb) from public.yt_member_order_items i where i.order_id=p_order and i.quantity>0),
  'backdate_collected_amount',v.backdate_collected_amount,
  'requested_business_day',v.requested_business_day);

 for j in select value from jsonb_array_elements(r->'lines') loop
  item:=nullif(j->>'item_id','')::uuid;
  if item is null then
   insert into public.yt_member_order_items(order_id,product_id,item_name,quantity,unit_price_rm,is_drink_at_order,series_id_at_order)
   values(p_order,nullif(j->>'product_id','')::uuid,j->>'name',(j->>'quantity')::integer,
    (j->>'unit_price_rm')::numeric,(j->>'is_drink')::boolean,nullif(j->>'series_id','')::uuid)
   returning id into item;
  else
   update public.yt_member_order_items set product_id=nullif(j->>'product_id','')::uuid,
    item_name=j->>'name',quantity=(j->>'quantity')::integer,
    unit_price_rm=(j->>'unit_price_rm')::numeric,
    is_drink_at_order=(j->>'is_drink')::boolean,
    series_id_at_order=nullif(j->>'series_id','')::uuid where id=item and order_id=p_order;
  end if;
  keep:=array_append(keep,item);
  update public.yt_pos_item_units set retired=unit_number>(j->>'quantity')::integer,
   reward_discount_rm=case when unit_number<=(j->>'quantity')::integer
    then least(reward_discount_rm,(j->>'unit_price_rm')::numeric) else reward_discount_rm end
   where order_item_id=item;
  for idx in 1..(j->>'quantity')::integer loop
   insert into public.yt_pos_item_units(order_item_id,unit_number) values(item,idx) on conflict do nothing;
  end loop;
 end loop;
 update public.yt_member_order_items set quantity=0 where order_id=p_order and not(id=any(keep));
 update public.yt_pos_item_units u set retired=true
  from public.yt_member_order_items i where i.id=u.order_item_id and i.order_id=p_order and i.quantity=0;
 update public.yt_member_orders set amount_rm=(r->>'net')::numeric,
  table_label=nullif(btrim(coalesce(p_table,'')),''),
  notes=nullif(btrim(coalesce(p_note,'')),''),
  requested_business_day=p_business_day,
  revision=revision+1,updated_at=clock_timestamp()
  where id=p_order returning * into v;
 after_state:=to_jsonb(v)||jsonb_build_object('items',r->'lines',
  'backdate_collected_amount',v.backdate_collected_amount,
  'requested_business_day',v.requested_business_day,
  'current_payable_rm',(r->>'net')::numeric);
 payload:=payload||jsonb_build_object('actor_id',auth.uid());
 insert into public.yt_pos_order_revisions(order_id,revision,request_id,request_payload,reason,actor_id,before_state,after_state,revoke_benefits)
 values(p_order,v.revision,p_request,payload,btrim(p_reason),auth.uid(),before_state,after_state,false);
 insert into public.yt_pos_order_events(order_id,actor_id,event_type,source,note)
 values(p_order,auth.uid(),'edited',case when v_is_cashier then 'cashier' else 'staff' end,btrim(p_reason));
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'pos.backdate_rejected_order_edited','pos_order',p_order,
  jsonb_build_object('reason',btrim(p_reason),'old_total',before_state->'amount_rm',
   'new_total',v.amount_rm,'collected_amount',v.backdate_collected_amount,
   'old_business_day',before_state->'requested_business_day',
   'new_business_day',v.requested_business_day,
   'before_items',before_state->'items','after_items',r->'lines'));
 return jsonb_build_object('ok',true,'order_id',p_order,'order_no',v.order_no,
  'status',v.status,'backdate_approval_status',v.backdate_approval_status,
  'amount_rm',v.amount_rm,'collected_amount',v.backdate_collected_amount,
  'requested_business_day',v.requested_business_day,'updated_at',v.updated_at);
end;
$function$;

CREATE OR REPLACE FUNCTION public.yt_pos_backdate_rejected_edit(
 p_order uuid,p_items jsonb,p_reason text,p_table text,p_note text,
 p_expected_updated timestamptz,p_business_day date,p_request uuid
)
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
 select private.yt_pos_backdate_rejected_edit($1,$2,$3,$4,$5,$6,$7,$8)
$function$;
GRANT EXECUTE ON FUNCTION public.yt_pos_backdate_rejected_edit(uuid,jsonb,text,text,text,timestamptz,date,uuid) TO authenticated;
