-- Run inside a transaction with the migration applied first. No real orders are created.
do $test$
declare
  token uuid := gen_random_uuid();
  actor uuid;
  sample uuid;
  full_data jsonb;
  live_data jsonb;
  row_data jsonb;
  expected jsonb;
  locks_before bigint;
  locks_after bigint;
begin
  insert into public.yt_freeflow_guests(token_hash)
  values(private.yt_play_hash(token)) returning id into actor;
  select count(*) into locks_before from pg_locks where pid=pg_backend_pid() and locktype='advisory';
  live_data:=freeflow_api.guest('mine',token,'{"live_only":true}'::jsonb);
  select count(*) into locks_after from pg_locks where pid=pg_backend_pid() and locktype='advisory';
  if locks_after<>locks_before or live_data<>'[]'::jsonb then raise exception 'Pure guest read acquired a lock or returned unexpected data'; end if;

  select m.guest_id into sample from public.yt_freeflow_members m
   join public.yt_freeflow_sessions s on s.id=m.session_id
   join public.yt_freeflow_guests g on g.id=m.guest_id
   where g.imported_customer_id is null and g.expires_at>clock_timestamp()
   order by s.ends_at desc limit 1;
  if sample is not null then
    full_data:=private.yt_freeflow_core(sample,true,'mine','{}'::jsonb);
    live_data:=private.yt_freeflow_core(sample,true,'mine','{"live_only":true}'::jsonb);
    if jsonb_typeof(full_data)<>'array' or jsonb_typeof(live_data)<>'array' then raise exception 'Invalid response shape'; end if;
    for row_data in select value from jsonb_array_elements(live_data) loop
      select value into expected from jsonb_array_elements(full_data) where value->>'member_id'=row_data->>'member_id';
      if expected is null or (expected-'group_best') is distinct from (row_data-'group_best') then
        raise exception 'Live session fields differ from full response';
      end if;
    end loop;
    if exists(select 1 from jsonb_array_elements(full_data) f where (f.value->>'ends_at')::timestamptz>clock_timestamp()-interval '30 minutes'
      and not exists(select 1 from jsonb_array_elements(live_data) l where l.value->>'member_id'=f.value->>'member_id')) then
      raise exception 'Live session omitted';
    end if;
  end if;
end
$test$;
