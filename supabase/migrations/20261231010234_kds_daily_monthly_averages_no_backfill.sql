-- Exclude backfill approvals from the live KDS queue.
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
 where o.source='future_pos' and o.status='confirmed' and o.payment_status in('unpaid','paid') and coalesce(o.backdate_approval_status,'none') not in('awaiting_payment','pending','rejected','approved') and not i.fulfilled and i.quantity>0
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

-- Physical service time, one observation per served cup. Backdated sales are not production.
create function private.yt_kds_production_averages(p_day date,p_source text default 'all')
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare month_start date; month_end date; result jsonb;
begin
 if auth.uid() is null or not coalesce(private.yt_pos_work_staff(),false) then raise exception 'staff_only';end if;
 if p_day is null or p_source is null or p_source not in ('all','order','freeflow','storebox') then raise exception 'invalid_filter';end if;
 month_start:=date_trunc('month',p_day)::date;
 month_end:=(month_start+interval '1 month')::date;
 with valid as (
  select e.business_day,extract(epoch from (e.completed_at-e.ordered_at)) seconds
  from private.yt_kds_production_events e
  where e.business_day>=month_start and e.business_day<month_end and e.status='served'
   and (p_source='all' or e.kind=p_source)
   and e.ordered_at is not null and e.completed_at>=e.ordered_at
   and not (e.kind='order' and exists (
    select 1 from public.yt_member_orders o where o.id=e.order_id
     and (o.backdate_approval_status in ('approved','pending','awaiting_payment','rejected') or o.requested_business_day is not null)
   ))
 )
 select jsonb_build_object(
  'day',jsonb_build_object('cups',count(*) filter(where business_day=p_day),'seconds',round(avg(seconds) filter(where business_day=p_day))),
  'month',jsonb_build_object('cups',count(*),'seconds',round(avg(seconds))),
  'month_start',month_start
 ) into result from valid;
 return result;
end $$;
create function public.yt_kds_production_averages(p_day date,p_source text default 'all')
returns jsonb language sql stable security invoker set search_path='' as $$
 select private.yt_kds_production_averages(p_day,p_source)
$$;
revoke all on function private.yt_kds_production_averages(date,text),public.yt_kds_production_averages(date,text) from public,anon,authenticated;
grant execute on function private.yt_kds_production_averages(date,text),public.yt_kds_production_averages(date,text) to authenticated;
