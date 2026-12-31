-- Keep valid guest identities for 30 days after each qualifying FreeFlow visit.
alter table public.yt_freeflow_guests alter column expires_at
  set default (clock_timestamp()+interval '30 days');

-- Existing valid identities get at least 30 days from rollout. Expired identities stay expired.
update public.yt_freeflow_guests
set expires_at=greatest(expires_at,clock_timestamp()+interval '30 days')
where imported_customer_id is null and expires_at>clock_timestamp();

create or replace function private.yt_ff_guest_visit_after_insert() returns trigger
language plpgsql security definer set search_path='' as $$
declare had_prior boolean; inserted_rows integer;
begin
 if new.guest_id is null then return new;end if;
 perform pg_advisory_xact_lock(hashtextextended('freeflow-guest-expiry:'||new.guest_id::text,0));
 select exists(
  select 1 from public.yt_freeflow_members m
  join public.yt_freeflow_sessions s on s.id=m.session_id
  join public.yt_member_orders o on o.id=s.order_id
  where m.guest_id=new.guest_id and m.id<>new.id and s.starts_at<=clock_timestamp()
   and o.status not in('cancelled','refunded') and o.payment_status<>'refunded' and not o.cancel_after_refund
 ) into had_prior;
 insert into private.yt_freeflow_guest_visits(guest_id,session_id)
 values(new.guest_id,new.session_id) on conflict do nothing;
 get diagnostics inserted_rows=row_count;
 if inserted_rows>0 and had_prior then
  update public.yt_freeflow_guests
   set expires_at=greatest(expires_at,clock_timestamp()+interval '30 days')
   where id=new.guest_id and expires_at>clock_timestamp();
 end if;
 return new;
end $$;
revoke all on function private.yt_ff_guest_visit_after_insert() from public,anon,authenticated;

-- Restore codes retain their existing validity; successful restoration lasts 30 days.
do $$
declare body text; old_text text:='expires_at=clock_timestamp()+interval ''10 days''';
begin
 select pg_get_functiondef('freeflow_api.guest(text,uuid,jsonb)'::regprocedure) into body;
 if position(old_text in body)=0 then raise exception 'guest_restore_expiry_definition_changed';end if;
 execute replace(body,old_text,'expires_at=clock_timestamp()+interval ''30 days''');
end $$;

-- Separate on-demand report: the regular dashboard does not scan visit history.
create function private.yt_freeflow_return_report(p_start date,p_end date,p_page integer default 1)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb; today date:=private.yt_business_day(now());
begin
 if auth.uid() is null or not coalesce(((private.yt_has_role('owner') and private.yt_pos_work_staff()) or private.yt_owner_limited()),false)
 then raise exception 'owner_only';end if;
 if p_start is null or p_end is null or p_start>p_end or p_end-p_start>365 or p_page is null or p_page<1
 then raise exception 'invalid_report_range';end if;
 with sessions as materialized (
  select s.id,s.business_day,coalesce(nullif(s.package_name,''),'未标配套') package
  from public.yt_freeflow_sessions s join public.yt_member_orders o on o.id=s.order_id
  where s.starts_at<=now() and s.business_day<=today
   and o.status in ('confirmed','fulfilled') and o.payment_status='paid'
   and not coalesce(o.cancel_after_refund,false)
 ), members as materialized (
  select m.id,m.session_id,s.business_day,s.package,
   coalesce(m.customer_id,g.imported_customer_id) customer_id,
   case when coalesce(m.customer_id,g.imported_customer_id) is null then m.guest_id end guest_id
  from public.yt_freeflow_members m join sessions s on s.id=m.session_id
  left join public.yt_freeflow_guests g on g.id=m.guest_id
 ), visits as materialized (
  select coalesce('m:'||customer_id::text,'g:'||guest_id::text) person,customer_id,guest_id,
   session_id,business_day,package,id
  from members where customer_id is not null or guest_id is not null
 ), days as (
  select distinct person,business_day from visits
 ), day_history as (
  select person,business_day,lag(business_day) over(partition by person order by business_day) prior_day from days
 ), people as materialized (
  select person,min(business_day) first_day,max(business_day) last_day
  from days group by person
 ), period as materialized (
  select v.person,min(v.business_day) first_in,max(v.business_day) last_in,
   count(distinct v.session_id) sessions,count(distinct v.business_day) days
  from visits v where v.business_day between p_start and p_end group by v.person
 ), classified as materialized (
  select p.*,h.first_day,h.last_day,(h.first_day<p.last_in) as is_returning
  from period p join people h using(person)
 ), detail as (
  select c.*,v.customer_id,v.guest_id,coalesce(nullif(btrim(pr.display_name),''),case when v.customer_id is not null
    then '会员 '||upper(right(v.customer_id::text,4)) else '访客 '||upper(right(v.guest_id::text,4)) end) name,
   (select count(*) from visits x where x.person=c.person and x.business_day<=p_end) lifetime_sessions,
   (select count(*) from public.yt_freeflow_requests r join visits x on x.id=r.member_id
    where x.person=c.person and x.business_day<=p_end and r.status='served' and not r.is_group_order) cups,
   (select coalesce(jsonb_agg(jsonb_build_object('day',h.business_day,'package',h.package) order by h.business_day desc),'[]')
    from (select distinct x.business_day,x.package from visits x where x.person=c.person and x.business_day<=p_end
      order by x.business_day desc limit 30) h) history
  from classified c join (select distinct person,customer_id,guest_id from visits) v using(person)
  left join public.profiles pr on pr.id=v.customer_id
 ), page_rows as (
  select * from detail order by is_returning desc,last_in desc,name,person
  limit 40 offset (p_page-1)*40
 ), monthly as (
  select date_trunc('month',d.business_day)::date as month_day,count(distinct d.person) people,
   count(distinct d.person) filter(where h.first_day<d.business_day) as is_returning
  from days d join people h using(person) where d.business_day between p_start and p_end group by 1
 ), packages as (
  select v.package,count(distinct v.person) people,
   count(distinct v.person) filter(where h.first_day<v.business_day) as is_returning
  from visits v join people h using(person) where v.business_day between p_start and p_end group by v.package
 ), cohort as (
  select h.person,h.first_day,exists(select 1 from days d where d.person=h.person
   and d.business_day>h.first_day and d.business_day<=h.first_day+30) returned
  from people h where h.first_day between p_start and p_end and h.first_day<=today-30
 ), unbound as (
  select s.id,greatest(0,coalesce(f.capacity,0)-count(m.id)) seats
  from sessions s join public.yt_freeflow_sessions f on f.id=s.id
  left join members m on m.session_id=s.id
  where s.business_day between p_start and p_end group by s.id,f.capacity
 )
 select jsonb_build_object(
  'people',(select count(*) from classified),
  'returning',(select count(*) from classified where is_returning),
  'first',(select count(*) from classified where first_day between p_start and p_end),
  'members',(select count(*) from classified c where c.person like 'm:%'),
  'guests',(select count(*) from classified c where c.person like 'g:%'),
  'member_returning',(select count(*) from classified c where c.person like 'm:%' and is_returning),
  'guest_returning',(select count(*) from classified c where c.person like 'g:%' and is_returning),
  'sessions',(select count(*) from sessions where business_day between p_start and p_end),
  'unbound_seats',(select coalesce(sum(seats),0) from unbound),
  'unassigned_cups',(select count(*) from public.yt_freeflow_requests r join sessions s on s.id=r.session_id
    where s.business_day between p_start and p_end and r.status='served' and r.is_group_order),
  'avg_sessions',(select coalesce(round(avg(sessions),2),0) from classified),
  'avg_gap',(select round(avg(business_day-prior_day),1) from day_history where business_day between p_start and p_end and prior_day is not null),
  'cohort_mature',(select count(*) from cohort),'cohort_returned',(select count(*) from cohort where returned),
  'cohort_observing',(select count(*) from people where first_day between p_start and p_end and first_day>today-30),
  'monthly',coalesce((select jsonb_agg(to_jsonb(x) order by month_day) from monthly x),'[]'),
  'packages',coalesce((select jsonb_agg(to_jsonb(x) order by people desc,package) from packages x),'[]'),
  'details',coalesce((select jsonb_agg(jsonb_build_object('name',name,'type',case when customer_id is not null then '会员' else '访客' end,
    'first',first_day,'last',last_day,'sessions',sessions,'lifetime_sessions',lifetime_sessions,'cups',cups,
    'returning',is_returning,'history',history) order by is_returning desc,last_in desc,name,person) from page_rows),'[]')
 ) into result;
 return result;
end $$;
revoke all on function private.yt_freeflow_return_report(date,date,integer) from public,anon;
grant execute on function private.yt_freeflow_return_report(date,date,integer) to authenticated;
create function public.yt_freeflow_return_report(p_start date,p_end date,p_page integer default 1)
returns jsonb language sql stable security invoker set search_path='' as $$
 select private.yt_freeflow_return_report(p_start,p_end,p_page)
$$;
revoke all on function public.yt_freeflow_return_report(date,date,integer) from public,anon;
grant execute on function public.yt_freeflow_return_report(date,date,integer) to authenticated;
