CREATE OR REPLACE FUNCTION private.yt_kds_sources()
 RETURNS TABLE(kind text, target uuid, parent text, order_id uuid, name text, table_label text, order_no text, note text, created_at timestamp with time zone, quantity integer, details jsonb)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select 'order',i.id,o.id::text,o.id,i.item_name,o.table_label,o.order_no,o.notes,o.created_at,
 case when rule.product_id is null then i.quantity else coalesce((select sum((s->>'quantity')::integer)::integer from jsonb_array_elements(prep.value->'selections') s),0) end,
 case when rule.product_id is null then jsonb_build_array(jsonb_build_object('name',i.item_name,'quantity',i.quantity)) else prep.value->'selections' end
 from public.yt_member_order_items i join public.yt_member_orders o on o.id=i.order_id
 left join public.yt_store_box_product_rules rule on rule.product_id=i.product_id and rule.active
 left join private.yt_store_box_prep_intents intent on intent.order_id=o.id
 left join lateral (select value from jsonb_array_elements(coalesce(intent.preps,'[]')) where value->>'item_id'=i.id::text limit 1) prep on true
 where o.source='future_pos' and o.status='confirmed' and o.payment_status in('unpaid','paid') and coalesce(o.backdate_approval_status,'none') not in('awaiting_payment','pending','rejected') and (o.backdate_approval_status<>'approved' or o.backdate_collected_at is not null) and not i.fulfilled and i.quantity>0
 and i.item_name not in('Freeflow Male','Freeflow Female') and not exists(select 1 from public.yt_freeflow_packages fp where fp.product_id=i.product_id)
 and (rule.product_id is null or jsonb_array_length(coalesce(prep.value->'selections','[]'))>0)
 union all
 select 'freeflow',r.id,coalesce(r.kitchen_batch_id::text,r.id::text),s.order_id,r.item_name,s.table_label,o.order_no,r.note,r.requested_at,1,jsonb_build_array(jsonb_build_object('name',r.item_name,'quantity',1))
 from public.yt_freeflow_requests r join public.yt_freeflow_sessions s on s.id=r.session_id join public.yt_member_orders o on o.id=s.order_id where r.status='pending'
 union all
 select 'storebox',r.id,r.id::text,b.source_order_id,b.name,r.table_label,o.order_no,'',r.requested_at,coalesce(r.kds_original_quantity,r.quantity),
 case when jsonb_array_length(coalesce(r.selections,'[]'))>0 then r.selections else jsonb_build_array(jsonb_build_object('key',r.component_key,'name',coalesce(r.component_name,b.name),'quantity',r.quantity)) end
 from public.yt_store_box_requests r join public.yt_store_boxes b on b.id=r.box_id left join public.yt_member_orders o on o.id=b.source_order_id
 where r.status in('pending','accepted','preparing') and (r.status<>'pending' or r.expires_at>clock_timestamp())
$function$
;