-- Browser diagnostics for staff, a short read-only session grace period, and stock reset by FreeFlow operating hours.
alter table public.yt_freeflow_members
 add column if not exists browser_info jsonb not null default '{}'::jsonb,
 add column if not exists browser_info_at timestamptz;

-- A sold-out mark follows the scheduled operating window, not an individual guest session's custom end time.
create or replace function private.yt_ff_stock_until(p_time timestamptz)
returns timestamptz language sql stable set search_path='' as $$
 select max(en) from (
  select ((private.yt_business_day(p_time)+case when m.end_time<=m.start_time then 1 else 0 end)+m.end_time) at time zone 'Asia/Kuala_Lumpur' en
  from public.yt_freeflow_menus m
  where m.active
   and (m.valid_from is null or m.valid_from<=private.yt_business_day(p_time))
   and (m.valid_to is null or m.valid_to>=private.yt_business_day(p_time))
 ) t
$$;
revoke all on function private.yt_ff_stock_until(timestamptz) from public,anon,authenticated;

-- Keep existing guest authorization, history and stock enrichment intact, then add staff-only diagnostics.
alter function private.yt_freeflow_core(uuid,boolean,text,jsonb)
 rename to yt_freeflow_core_before_browser_diagnostics;

create function private.yt_freeflow_core(p_actor uuid,p_guest boolean,p_action text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 result jsonb;
 client jsonb;
 sessions jsonb;
begin
 result:=private.yt_freeflow_core_before_browser_diagnostics(p_actor,p_guest,p_action,p_data);

 if p_action='mine' and jsonb_typeof(p_data->'client_info')='object' then
  client:=jsonb_build_object(
   'browser',left(coalesce(nullif(p_data#>>'{client_info,browser}',''),'未知浏览器'),48),
   'os',left(coalesce(nullif(p_data#>>'{client_info,os}',''),'未知系统'),32),
   'in_app',coalesce((p_data#>>'{client_info,in_app}')::boolean,false)
  );
  update public.yt_freeflow_members
   set browser_info=client,browser_info_at=clock_timestamp()
   where ((p_guest and guest_id=p_actor) or (not p_guest and customer_id=p_actor))
    and (browser_info is distinct from client or browser_info_at is null or browser_info_at<clock_timestamp()-interval '10 minutes');
 elsif p_action='manage' then
  select coalesce(jsonb_agg(
   s.value||jsonb_build_object('members',coalesce((
    select jsonb_agg(m.value||jsonb_build_object('browser_info',coalesce(b.browser_info,'{}'::jsonb),'browser_info_at',b.browser_info_at) order by m.ord)
    from jsonb_array_elements(coalesce(s.value->'members','[]'::jsonb)) with ordinality m(value,ord)
    left join public.yt_freeflow_members b on b.id=(m.value->>'id')::uuid
   ),'[]'::jsonb)) order by s.ord
  ),'[]'::jsonb) into sessions
  from jsonb_array_elements(coalesce(result->'sessions','[]'::jsonb)) with ordinality s(value,ord);
  result:=jsonb_set(result,'{sessions}',sessions,true);
 end if;

 return result;
end $$;
revoke all on function private.yt_freeflow_core(uuid,boolean,text,jsonb) from public,anon,authenticated;
