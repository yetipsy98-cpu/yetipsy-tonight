alter table private.yt_kds_overdue_settings
 add column threshold_minutes integer not null default 5 check(threshold_minutes between 1 and 1440),
 add column kds_voice_enabled boolean not null default true,
 add column bell_voice_enabled boolean not null default true;

create function private.yt_pos_alert_settings(p_settings jsonb default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare t integer; r integer; k boolean; b boolean; result jsonb;
begin
 if auth.uid() is null or not coalesce(private.yt_work_owner(),false) then raise exception 'owner_only';end if;
 if p_settings is not null then
  t:=(p_settings->>'threshold_minutes')::integer;
  r:=(p_settings->>'repeat_seconds')::integer;
  k:=(p_settings->>'kds_voice_enabled')::boolean;
  b:=(p_settings->>'bell_voice_enabled')::boolean;
  if t is null or t not between 1 and 1440 or r is null or r not between 30 and 3600 or k is null or b is null then raise exception 'invalid_alert_settings';end if;
  update private.yt_kds_overdue_settings set threshold_minutes=t,repeat_seconds=r,kds_voice_enabled=k,bell_voice_enabled=b,
   updated_at=clock_timestamp(),updated_by=auth.uid() where id;
 end if;
 select jsonb_build_object('threshold_minutes',threshold_minutes,'repeat_seconds',repeat_seconds,
  'kds_voice_enabled',kds_voice_enabled,'bell_voice_enabled',bell_voice_enabled) into strict result
 from private.yt_kds_overdue_settings where id;
 return result;
end $$;
create function public.yt_pos_alert_settings(p_settings jsonb default null)
returns jsonb language sql security invoker set search_path='' as $$select private.yt_pos_alert_settings(p_settings)$$;
revoke all on function private.yt_pos_alert_settings(jsonb),public.yt_pos_alert_settings(jsonb) from public,anon,authenticated;
grant execute on function private.yt_pos_alert_settings(jsonb),public.yt_pos_alert_settings(jsonb) to authenticated;

do $patch$
declare definition text; needle text:='select jsonb_build_object(''overdue_repeat_seconds''';
begin
 select pg_get_functiondef('private.yt_kds_snapshot()'::regprocedure) into definition;
 if strpos(definition,needle)=0 then raise exception 'kds_alert_snapshot_patch_missing';end if;
 definition:=replace(definition,needle,'select jsonb_build_object(''overdue_threshold_minutes'', (select threshold_minutes from private.yt_kds_overdue_settings where id), ''overdue_voice_enabled'', (select kds_voice_enabled from private.yt_kds_overdue_settings where id), ''overdue_repeat_seconds''');
 execute definition;
end $patch$;

create or replace function private.yt_play_bell_staff_config()
returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('bell_remind_seconds',bell_remind_seconds,'bell_complete_seconds',bell_complete_seconds,
  'bell_voice_enabled',(select bell_voice_enabled from private.yt_kds_overdue_settings where id))
 from public.yt_play_upgrade_settings where id=true and private.yt_pos_work_cashier()
$$;
