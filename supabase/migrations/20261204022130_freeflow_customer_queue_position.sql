create or replace function private.yt_kds_freeflow_queue_position(p_target uuid)
returns jsonb
language sql
stable
security definer
set search_path to ''
as $function$
with sources as materialized (
 select * from private.yt_kds_sources()
),
target as (
 select created_at,target,kind,parent
 from sources
 where kind='freeflow' and target=p_target
)
select jsonb_build_object(
 'ahead_cups',coalesce((
  select sum(q.quantity)::integer
  from sources q cross join target t
  where not (q.kind=t.kind and q.parent=t.parent)
   and (q.created_at,q.target::text)<(t.created_at,t.target::text)
 ),0),
 'ahead_orders',coalesce((
  select count(distinct (q.kind,q.parent))::integer
  from sources q cross join target t
  where not (q.kind=t.kind and q.parent=t.parent)
   and (q.created_at,q.target::text)<(t.created_at,t.target::text)
 ),0)
);
$function$;
revoke all on function private.yt_kds_freeflow_queue_position(uuid) from public,anon,authenticated;

create or replace function private.yt_kds_freeflow_ahead_rows(p_rows jsonb)
returns jsonb
language sql
stable
security definer
set search_path to ''
as $function$
 select coalesce(jsonb_agg(
  e.value||private.yt_kds_freeflow_queue_position((e.value->>'id')::uuid)
  order by e.ord
 ),'[]'::jsonb)
 from jsonb_array_elements(coalesce(p_rows,'[]'::jsonb)) with ordinality e(value,ord)
$function$;
revoke all on function private.yt_kds_freeflow_ahead_rows(jsonb) from public,anon,authenticated;

create or replace function private.yt_freeflow_core(p_actor uuid,p_guest boolean,p_action text,p_data jsonb)
returns jsonb
language plpgsql
set search_path to ''
as $function$
declare result jsonb;
begin
 if p_action in('complete','complete_group') and (p_guest or not coalesce(private.yt_pos_work_staff() and (private.yt_work_owner() or private.yt_pos_work_cashier()),false)) then raise exception 'cashier_only';end if;
 result:=private.yt_freeflow_core_before_stock(p_actor,p_guest,p_action,p_data);
 if p_action='mine' then
  select coalesce(jsonb_agg(j.value||jsonb_build_object(
   'products',private.yt_ff_stock_products(j.value->'products'),
   'pending_requests',private.yt_kds_freeflow_ahead_rows(j.value->'pending_requests'),
   'group_orders',private.yt_kds_freeflow_ahead_rows(j.value->'group_orders'),
   'pending',case when jsonb_typeof(j.value->'pending')='object'
    then j.value->'pending'||private.yt_kds_freeflow_queue_position((j.value->'pending'->>'id')::uuid)
    else j.value->'pending' end
  ) order by j.ord),'[]'::jsonb) into result
  from jsonb_array_elements(coalesce(result,'[]'::jsonb)) with ordinality j(value,ord);
 elsif p_action='work_menu' then
  result:=result||jsonb_build_object('products',private.yt_ff_stock_products(result->'products'));
 end if;
 return result;
end
$function$;