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
 ),0),
 'group_position',coalesce((
  select count(*)::integer
  from public.yt_freeflow_requests r cross join target t
  where coalesce(r.kitchen_batch_id::text,r.id::text)=t.parent
   and r.status<>'cancelled'
   and (r.requested_at,r.id::text)<=(t.created_at,t.target::text)
 ),1),
 'group_total',coalesce((
  select count(*)::integer
  from public.yt_freeflow_requests r cross join target t
  where coalesce(r.kitchen_batch_id::text,r.id::text)=t.parent
   and r.status<>'cancelled'
 ),1)
);
$function$;