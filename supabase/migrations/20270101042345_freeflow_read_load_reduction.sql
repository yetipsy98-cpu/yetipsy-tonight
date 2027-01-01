-- Reduce FreeFlow read load while retaining the legacy full-history response.
-- Writes and browser activity reports keep their existing locking and validation.
do $migration$
declare
  definition text;
  old_text text;
  new_text text;
begin
  perform set_config('lock_timeout','2s',true);
  select pg_get_functiondef('freeflow_api.guest(text,uuid,jsonb)'::regprocedure) into definition;
  old_text := $old$ perform pg_advisory_xact_lock(hashtextextended('freeflow-guest-token:'||v_hash,0));$old$;
  new_text := $new$ if p_action<>'mine' or jsonb_typeof(p_data->'client_info')='object' then
  perform pg_advisory_xact_lock(hashtextextended('freeflow-guest-token:'||v_hash,0));
 end if;$new$;
  if (length(definition)-length(replace(definition,old_text,'')))<>length(old_text) then
    raise exception 'FreeFlow guest lock definition changed';
  end if;
  definition := replace(definition,old_text,new_text);
  old_text := $old$ select * into g from public.yt_freeflow_guests where token_hash=v_hash for share;$old$;
  new_text := $new$ if p_action='mine' and jsonb_typeof(p_data->'client_info') is distinct from 'object' then
  select * into g from public.yt_freeflow_guests where token_hash=v_hash;
 else
  select * into g from public.yt_freeflow_guests where token_hash=v_hash for share;
 end if;$new$;
  if (length(definition)-length(replace(definition,old_text,'')))<>length(old_text) then
    raise exception 'FreeFlow guest read definition changed';
  end if;
  definition := replace(definition,old_text,new_text);
  execute definition;

  select pg_get_functiondef('private.yt_freeflow_core_before_stock(uuid,boolean,text,jsonb)'::regprocedure) into definition;
  old_text := $old$'group_best',coalesce((select max(x.cups) from(select count(*) cups from public.yt_freeflow_requests where status='served' group by session_id)x),0)$old$;
  new_text := $new$'group_best',case when p_data->>'live_only'='true' then null else coalesce((select max(x.cups) from(select count(*) cups from public.yt_freeflow_requests where status='served' group by session_id)x),0) end$new$;
  if (length(definition)-length(replace(definition,old_text,'')))<>length(old_text) then
    raise exception 'FreeFlow group statistics definition changed';
  end if;
  definition := replace(definition,old_text,new_text);
  old_text := $old$where coalesce(m.customer_id,m.guest_id)=actor),'[]');$old$;
  new_text := $new$where coalesce(m.customer_id,m.guest_id)=actor
    and (p_data->>'live_only' is distinct from 'true' or s.ends_at>clock_timestamp()-interval '30 minutes')),'[]');$new$;
  if (length(definition)-length(replace(definition,old_text,'')))<>length(old_text) then
    raise exception 'FreeFlow live session definition changed';
  end if;
  definition := replace(definition,old_text,new_text);
  execute definition;
end
$migration$;
