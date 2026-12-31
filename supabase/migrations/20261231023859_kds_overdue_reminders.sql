create table private.yt_kds_overdue_settings (
 id boolean primary key default true check(id),
 repeat_seconds integer not null default 60 check(repeat_seconds between 30 and 3600),
 updated_at timestamptz, updated_by uuid
);
insert into private.yt_kds_overdue_settings(id) values(true);
alter table private.yt_kds_overdue_settings enable row level security;
revoke all on private.yt_kds_overdue_settings from public,anon,authenticated;

create function private.yt_kds_overdue_settings(p_repeat_seconds integer default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare seconds integer;
begin
 if auth.uid() is null or not coalesce(private.yt_work_owner(),false) then raise exception 'owner_only';end if;
 if p_repeat_seconds is not null then
  if p_repeat_seconds not between 30 and 3600 then raise exception 'invalid_reminder_interval';end if;
  update private.yt_kds_overdue_settings set repeat_seconds=p_repeat_seconds,updated_at=clock_timestamp(),updated_by=auth.uid() where id;
 end if;
 select repeat_seconds into strict seconds from private.yt_kds_overdue_settings where id;
 return jsonb_build_object('repeat_seconds',seconds);
end $$;
create function public.yt_kds_overdue_settings(p_repeat_seconds integer default null)
returns jsonb language sql security invoker set search_path='' as $$
 select private.yt_kds_overdue_settings(p_repeat_seconds)
$$;
revoke all on function private.yt_kds_overdue_settings(integer),public.yt_kds_overdue_settings(integer) from public,anon,authenticated;
grant execute on function private.yt_kds_overdue_settings(integer),public.yt_kds_overdue_settings(integer) to authenticated;

-- Include the setting in the existing KDS snapshot without another polling request.
do $patch$
declare definition text; needle text:='select jsonb_build_object(''enabled'',m.enabled';
begin
 select pg_get_functiondef('private.yt_kds_snapshot()'::regprocedure) into definition;
 if strpos(definition,needle)=0 then raise exception 'kds_snapshot_patch_missing';end if;
 definition:=replace(definition,needle,'select jsonb_build_object(''overdue_repeat_seconds'', (select repeat_seconds from private.yt_kds_overdue_settings where id), ''enabled'',m.enabled');
 execute definition;
end $patch$;
