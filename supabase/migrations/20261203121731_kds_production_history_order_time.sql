alter table private.yt_kds_production_events add column if not exists ordered_at timestamptz;

create or replace function private.yt_kds_event_context(p_kind text, p_target uuid)
returns jsonb
language sql
stable
set search_path to ''
as $function$
 select case p_kind
 when 'order' then (select jsonb_build_object('order_id',o.id,'order_no',o.order_no,'ordered_at',o.created_at,'table_label',o.table_label,'name',i.item_name,'note',o.notes) from public.yt_member_order_items i join public.yt_member_orders o on o.id=i.order_id where i.id=p_target)
 when 'freeflow' then (select jsonb_build_object('order_id',o.id,'order_no',o.order_no,'ordered_at',r.requested_at,'table_label',s.table_label,'name',r.item_name,'note',r.note,'cancel_reason',r.cancel_reason) from public.yt_freeflow_requests r join public.yt_freeflow_sessions s on s.id=r.session_id join public.yt_member_orders o on o.id=s.order_id where r.id=p_target)
 when 'storebox' then (select jsonb_build_object('order_id',b.source_order_id,'order_no',o.order_no,'ordered_at',r.requested_at,'table_label',r.table_label,'name',coalesce(r.component_name,b.name),'note','','cancel_reason',r.cancel_reason) from public.yt_store_box_requests r join public.yt_store_boxes b on b.id=r.box_id left join public.yt_member_orders o on o.id=b.source_order_id where r.id=p_target) end
$function$;

create or replace function private.yt_kds_record_cup(p_kind text, p_target uuid, p_cup integer, p_status text, p_detail jsonb, p_context jsonb, p_actor uuid, p_at timestamp with time zone, p_batch text default null)
returns void
language plpgsql
set search_path to ''
as $function$
begin
 if p_context is null or p_cup<1 then return;end if;
 if p_status='cancelled' and exists(select 1 from private.yt_kds_production_events where kind=p_kind and target=p_target and cup=p_cup and status='served') then return;end if;
 insert into private.yt_kds_production_events(kind,target,cup,status,batch_id,order_id,order_no,ordered_at,table_label,name,note,reason,actor_id,actor_name,completed_at,business_day)
 values(p_kind,p_target,p_cup,p_status,coalesce(p_batch,'tx:'||txid_current()::text),(p_context->>'order_id')::uuid,p_context->>'order_no',nullif(p_context->>'ordered_at','')::timestamptz,p_context->>'table_label',coalesce(nullif(p_detail->>'option',''),nullif(p_detail->>'name',''),p_context->>'name','酒款'),p_context->>'note',case when p_status='cancelled' then coalesce(p_context->>'cancel_reason','取消未出品数量') end,p_actor,coalesce((select username from public.work_accounts where auth_user_id=p_actor),'未记录'),coalesce(p_at,clock_timestamp()),private.yt_business_day(coalesce(p_at,clock_timestamp())))
 on conflict(kind,target,cup,status) do nothing;
end
$function$;

update private.yt_kds_production_events e set ordered_at=o.created_at
from public.yt_member_order_items i join public.yt_member_orders o on o.id=i.order_id
where e.kind='order' and e.target=i.id and e.ordered_at is null;
update private.yt_kds_production_events e set ordered_at=r.requested_at
from public.yt_freeflow_requests r
where e.kind='freeflow' and e.target=r.id and e.ordered_at is null;
update private.yt_kds_production_events e set ordered_at=r.requested_at
from public.yt_store_box_requests r
where e.kind='storebox' and e.target=r.id and e.ordered_at is null;

create or replace function private.yt_kds_production_history(p_day date, p_status text default 'served', p_source text default 'all', p_search text default '', p_offset integer default 0, p_limit integer default 80)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare result jsonb;manager boolean:=coalesce(private.yt_pos_work_cashier() or private.yt_work_owner(),false);
begin
 if auth.uid() is null or not coalesce(private.yt_pos_work_staff(),false) then raise exception 'staff_only';end if;
 if p_status='cancelled' and not manager then raise exception 'cashier_only';end if;
 if p_day is null or p_status not in('served','cancelled') or p_source not in('all','order','freeflow','storebox') or p_offset<0 or p_limit not between 1 and 500 or length(coalesce(p_search,''))>120 then raise exception 'invalid_filter';end if;
 with grouped as (
  select max(id) id,max(completed_at) completed_at,kind,status,order_id,order_no,ordered_at,table_label,name,note,case when manager then reason end reason,case when manager then actor_id end actor_id,case when manager then actor_name end actor_name,count(*)::integer quantity
  from private.yt_kds_production_events where business_day=p_day and status=p_status and (p_source='all' or kind=p_source) and (coalesce(p_search,'')='' or concat_ws(' ',table_label,order_no,name,case when manager then actor_name end) ilike '%'||btrim(p_search)||'%')
  group by batch_id,kind,status,order_id,order_no,ordered_at,table_label,name,note,reason,actor_id,actor_name
 ),page as(select * from grouped order by completed_at desc,id desc offset p_offset limit p_limit)
 select jsonb_build_object('permissions',jsonb_build_object('can_view_cancelled',manager,'can_view_actor',manager,'can_view_audit',manager),'rows',coalesce((select jsonb_agg(to_jsonb(p) order by completed_at desc,id desc) from page p),'[]'),'total',(select count(*) from grouped),'offset',p_offset,'limit',p_limit) into result;
 return result;
end $function$;