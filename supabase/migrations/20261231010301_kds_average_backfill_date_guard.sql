create or replace function private.yt_kds_production_averages(p_day date,p_source text default 'all')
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
     and (o.backdate_approval_status in ('approved','pending','awaiting_payment','rejected') or o.requested_business_day < private.yt_business_day(o.created_at))
   ))
 )
 select jsonb_build_object(
  'day',jsonb_build_object('cups',count(*) filter(where business_day=p_day),'seconds',round(avg(seconds) filter(where business_day=p_day))),
  'month',jsonb_build_object('cups',count(*),'seconds',round(avg(seconds))),
  'month_start',month_start
 ) into result from valid;
 return result;
end $$;
