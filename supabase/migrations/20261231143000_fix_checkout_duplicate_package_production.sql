-- Avoid re-queuing prepayment KDS production when settling a package.
CREATE OR REPLACE FUNCTION private.yt_pos_checkout_with_prep(p_order uuid, p_method text, p_preps jsonb DEFAULT '[]'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o public.yt_member_orders%rowtype;quote jsonb;line jsonb;rows jsonb;plan jsonb:='[]'::jsonb; v_item record;
 sel jsonb;v_total int;v_capacity int;prepared jsonb:='[]'::jsonb;result jsonb;box public.yt_store_boxes%rowtype;
 saved_preps jsonb;prior jsonb;credit jsonb;remaining jsonb;credit_total integer;line_key text;
begin
 if not private.yt_pos_work_cashier() then raise exception 'cashier_only';end if;
 if p_order is null or p_preps is null or jsonb_typeof(p_preps)<>'array' or jsonb_array_length(p_preps)>50 then raise exception 'invalid_store_box_selection';end if;
 perform pg_advisory_xact_lock(781943084);
 select * into o from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found or o.payment_status<>'unpaid' then raise exception 'order_not_ready_for_checkout';end if;
 quote:=private.yt_store_box_checkout_prep_quote(p_order);
 if not (quote->>'can_prepare')::boolean then raise exception 'order_not_served';end if;
 rows:=quote->'items';
 select preps into saved_preps from private.yt_store_box_prep_intents where order_id=p_order;
 if exists(select 1 from jsonb_array_elements(p_preps) z
   where not exists(select 1 from jsonb_array_elements(rows) x where x->>'item_id'=z->>'item_id'))
 then raise exception 'store_box_item_not_in_order';end if;
 if exists(select 1 from jsonb_array_elements(p_preps) z
    group by z->>'item_id' having count(*)>1) then raise exception 'duplicate_store_box_item';end if;
 for v_item in select value item from jsonb_array_elements(rows) loop
  select value into line from jsonb_array_elements(p_preps) where value->>'item_id'=v_item.item->>'item_id';
  if line is null then
   -- Challenge must always get exactly one first cup, even if a stale frontend omits this item.
   sel:=case when v_item.item->>'mode'='challenge'
     then jsonb_build_array(jsonb_build_object('key',v_item.item->'available'->0->>'key','quantity',1))
     else '[]'::jsonb end;
  else
   sel:=coalesce(line->'selections','[]'::jsonb);
  end if;
  if jsonb_typeof(sel)<>'array' or jsonb_array_length(sel)>20 then raise exception 'invalid_store_box_selection';end if;
  select coalesce(sum((x->>'quantity')::integer),0) into v_total from jsonb_array_elements(sel) x;
  if v_item.item->>'mode'='challenge' and v_total<>1 then raise exception 'challenge_one_cup_only';end if;
  if v_total<0 or v_total>99 or v_total>(v_item.item->>'capacity')::int then raise exception 'store_box_quantity_unavailable';end if;
  -- Prepayment KDS production belongs to this same package. Credit it once.
  select coalesce(x->'selections','[]'::jsonb) into prior
   from jsonb_array_elements(coalesce(saved_preps,'[]'::jsonb)) x
   where x->>'item_id'=v_item.item->>'item_id' limit 1;
  prior:=coalesce(prior,'[]'::jsonb);
  if jsonb_array_length(prior)>0 and not coalesce((
    select fulfilled from public.yt_member_order_items where id=(v_item.item->>'item_id')::uuid
  ),false) then
   raise exception 'package_prep_in_progress';
  end if;
  if v_item.item->>'selection_mode'='levels' then
   select coalesce(jsonb_agg(x||jsonb_build_object('key',split_part(x->>'key','-u',1))),'[]'::jsonb)
    into credit from jsonb_array_elements(prior) x;
  else credit:=prior; end if;
  select coalesce(sum((x->>'quantity')::integer),0) into credit_total from jsonb_array_elements(credit) x;
  if credit_total>(v_item.item->>'capacity')::integer then raise exception 'store_box_quantity_unavailable';end if;
  if v_item.item->>'selection_mode'='levels' then
   if credit_total>0 then remaining:='[]'::jsonb;
   else
    select coalesce(jsonb_agg(x||jsonb_build_object('key',split_part(x->>'key','-u',1))),'[]'::jsonb)
     into remaining from jsonb_array_elements(sel) x;
   end if;
  else
   select coalesce(jsonb_agg(x||jsonb_build_object('quantity',left_qty)) filter(where left_qty>0),'[]'::jsonb)
    into remaining from (
     select x, greatest(0,(x->>'quantity')::integer-coalesce((
      select sum((c->>'quantity')::integer) from jsonb_array_elements(credit) c where c->>'key'=x->>'key'
     ),0))::integer left_qty from jsonb_array_elements(sel) x
    ) q;
  end if;
  select coalesce(sum((x->>'quantity')::integer),0) into v_total from jsonb_array_elements(remaining) x;
  plan:=plan||jsonb_build_array(jsonb_build_object('item_id',v_item.item->>'item_id','quantity',v_total,'selections',remaining,'credit',credit,'credit_total',credit_total));
 end loop;
 -- Original payment and existing reward/Moon redemption triggers remain authoritative.
 result:=private.yt_pos_action(p_order,'paid',null,p_method);
 for v_item in select value item from jsonb_array_elements(plan) loop
  select * into box from public.yt_store_boxes where source_order_item_id=(v_item.item->>'item_id')::uuid for update;
  if not found then
   -- Mixed orders remain KDS-confirmed for ordinary drinks. Create a cashier
   -- managed package balance with no initial guest QR.
   insert into public.yt_store_boxes(source_order_id,source_order_item_id,product_id,customer_id,
    name,mode,unit_label,total_units,request_limit,expiry_days,selection_mode,components,
    completion_reward_id,game_pass_enabled,table_label,created_by,cashier_managed)
   select i.order_id,i.id,i.product_id,o.customer_id,i.item_name,r.mode,r.unit_label,
    i.quantity*r.total_units,r.request_limit,r.expiry_days,r.selection_mode,
    case when jsonb_array_length(r.components)>0 then
      (select jsonb_agg(jsonb_build_object('key',c->>'key','name',c->>'name',
       'total_units',(c->>'quantity')::integer*i.quantity,'served_units',0) order by n)
       from jsonb_array_elements(r.components) with ordinality component(c,n))
     else jsonb_build_array(jsonb_build_object('key','default','name',i.item_name,
       'total_units',i.quantity*r.total_units,'served_units',0)) end,
    null,false,o.table_label,auth.uid(),true
   from public.yt_member_order_items i
   join public.yt_store_box_product_rules r on r.product_id=i.product_id and r.active
   where i.id=(v_item.item->>'item_id')::uuid and i.order_id=p_order
   on conflict(source_order_item_id) do nothing;
   select * into box from public.yt_store_boxes
     where source_order_item_id=(v_item.item->>'item_id')::uuid for update;
   if not found then raise exception 'store_box_not_created';end if;
  end if;
  if box.customer_id is not null or box.served_units>0 then raise exception 'store_box_already_claimed';end if;
  update public.yt_store_boxes set cashier_managed=true,
    storage_expires_at=coalesce(storage_expires_at,private.yt_business_start(private.yt_business_day(clock_timestamp())+expiry_days)),
    updated_at=clock_timestamp()
  where id=box.id;
  -- Cashier controls initial cups and remaining balance; no forced guest QR.
  update public.yt_store_box_claims set status='cancelled',claim_token=null,cancelled_by=auth.uid(),
   cancelled_at=clock_timestamp(),cancel_reason='Cashier-managed prep; customer QR not required'
  where box_id=box.id and status='issued';
  credit:=v_item.item->'credit';
  credit_total:=(v_item.item->>'credit_total')::integer;
  if credit_total>0 then
   if exists(select 1 from jsonb_array_elements(credit) c where not exists(
    select 1 from jsonb_array_elements(box.components) b where b->>'key'=c->>'key'
   )) or box.served_units+credit_total>box.total_units then raise exception 'store_box_component_unavailable';end if;
   if exists(select 1 from jsonb_array_elements(box.components) b where
    (b->>'served_units')::integer+coalesce((select sum((c->>'quantity')::integer)
     from jsonb_array_elements(credit) c where c->>'key'=b->>'key'),0)>(b->>'total_units')::integer
   ) then raise exception 'store_box_component_unavailable';end if;
   update public.yt_store_boxes b set
    components=(select jsonb_agg(jsonb_set(c,'{served_units}',to_jsonb((c->>'served_units')::integer+
     coalesce((select sum((z->>'quantity')::integer)::integer from jsonb_array_elements(credit) z where z->>'key'=c->>'key'),0)
    )) order by n) from jsonb_array_elements(b.components) with ordinality e(c,n)),
    served_units=b.served_units+credit_total,
    status=case when b.served_units+credit_total=b.total_units then 'exhausted' else 'active' end,
    updated_at=clock_timestamp()
   where b.id=box.id;
  end if;
  if (v_item.item->>'quantity')::int>0 then
   prepared:=prepared||jsonb_build_array(private.yt_store_box_cashier_request(
    box.id,v_item.item->'selections',gen_random_uuid(),true));
  end if;
 end loop;
 return result||jsonb_build_object('store_box_claims','[]'::jsonb,'cashier_prepared',prepared,
  'cashier_managed_packages',jsonb_array_length(plan));
end $function$
;
