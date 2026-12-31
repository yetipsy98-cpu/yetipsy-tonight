create or replace function private.yt_kds_production_averages(p_day date,p_source text default 'all')
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare month_start date; month_end date; result jsonb;
begin
 if auth.uid() is null or not coalesce(private.yt_work_owner(),false) then raise exception 'owner_only';end if;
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

-- Holiday dates are selected by the Owner for the venue's business calendar.
-- Existing sessions retain their original limits when settings change.
create table private.yt_freeflow_holiday_settings(
 id boolean primary key default true check(id),
 enabled boolean not null default false,
 first_day date,last_day date,
 duration_minutes integer not null default 120 check(duration_minutes between 1 and 1440),
 updated_at timestamptz,updated_by uuid,
 check(not enabled or (first_day is not null and last_day is not null and last_day>=first_day))
);
insert into private.yt_freeflow_holiday_settings(id) values(true);
alter table private.yt_freeflow_holiday_settings enable row level security;
revoke all on private.yt_freeflow_holiday_settings from public,anon,authenticated;
alter table public.yt_freeflow_sessions add column holiday_limit_at timestamptz;

create function private.yt_freeflow_holiday_settings(p_action text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare settings private.yt_freeflow_holiday_settings%rowtype;
 v_enabled boolean; v_first date; v_last date; v_minutes integer;
begin
 if auth.uid() is null or not coalesce(private.yt_work_owner(),false) then raise exception 'owner_only';end if;
 if p_action='save' then
  v_enabled:=(p_data->>'enabled')::boolean;
  v_first:=nullif(p_data->>'first_day','')::date;
  v_last:=nullif(p_data->>'last_day','')::date;
  v_minutes:=(p_data->>'duration_minutes')::integer;
  if v_enabled is null or v_minutes is null or v_minutes not between 1 and 1440
   or (v_enabled and (v_first is null or v_last is null or v_last<v_first))
   or (v_first is not null and v_last is not null and v_last<v_first) then raise exception 'invalid_holiday_settings';end if;
  update private.yt_freeflow_holiday_settings set enabled=v_enabled,first_day=v_first,last_day=v_last,
   duration_minutes=v_minutes,updated_at=clock_timestamp(),updated_by=auth.uid() where id;
 elsif p_action is distinct from 'get' then raise exception 'invalid_action';end if;
 select * into strict settings from private.yt_freeflow_holiday_settings where id;
 return jsonb_build_object('enabled',settings.enabled,'first_day',settings.first_day,'last_day',settings.last_day,
  'duration_minutes',settings.duration_minutes,'updated_at',settings.updated_at);
end $$;
create function public.yt_freeflow_holiday_settings(p_action text default 'get',p_data jsonb default '{}')
returns jsonb language sql security invoker set search_path='' as $$
 select private.yt_freeflow_holiday_settings(p_action,p_data)
$$;
revoke all on function private.yt_freeflow_holiday_settings(text,jsonb),public.yt_freeflow_holiday_settings(text,jsonb) from public,anon,authenticated;
grant execute on function private.yt_freeflow_holiday_settings(text,jsonb),public.yt_freeflow_holiday_settings(text,jsonb) to authenticated;

create function private.yt_freeflow_apply_holiday_limit()
returns trigger language plpgsql security definer set search_path='' as $$
declare settings private.yt_freeflow_holiday_settings%rowtype;
begin
 if tg_op='INSERT' then
  new.holiday_limit_at:=null;
  select * into settings from private.yt_freeflow_holiday_settings where id;
  if settings.enabled and new.business_day between settings.first_day and settings.last_day
   and new.business_day>=private.yt_business_day(clock_timestamp()) then
   new.holiday_limit_at:=greatest(new.starts_at,clock_timestamp())+make_interval(mins=>settings.duration_minutes);
   new.ends_at:=least(new.ends_at,new.holiday_limit_at);
  end if;
 else
  if new.holiday_limit_at is distinct from old.holiday_limit_at then raise exception 'freeflow_holiday_limit_locked';end if;
  if old.holiday_limit_at is not null and (new.ends_at>old.holiday_limit_at or new.starts_at>=old.holiday_limit_at) then
   raise exception 'freeflow_holiday_limit_exceeded';
  end if;
 end if;
 return new;
end $$;
revoke all on function private.yt_freeflow_apply_holiday_limit() from public,anon,authenticated;
create trigger yt_freeflow_holiday_insert before insert on public.yt_freeflow_sessions
 for each row execute function private.yt_freeflow_apply_holiday_limit();
create trigger yt_freeflow_holiday_update before update of starts_at,ends_at,holiday_limit_at on public.yt_freeflow_sessions
 for each row execute function private.yt_freeflow_apply_holiday_limit();
