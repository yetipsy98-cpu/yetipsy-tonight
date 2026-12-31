-- Restrict per-cup work to the selected target. Keep the source projection
-- identical to the full KDS source function.
create extension if not exists pg_cron with schema pg_catalog;

create table private.yt_kds_signal_outbox (
 transaction_id bigint not null, scope text not null check(scope in ('orders','freeflow','bell')),
 primary key(transaction_id,scope)
);
alter table private.yt_kds_signal_outbox enable row level security;
revoke all on private.yt_kds_signal_outbox from public,anon,authenticated;

create function private.yt_kds_flush_signals() returns void
language plpgsql security definer set search_path='' as $fn$
declare s text; ids bigint[];
begin
 if not pg_try_advisory_xact_lock(hashtextextended('yt-kds-signal-flush',0)) then return;end if;
 for s in select distinct scope from private.yt_kds_signal_outbox loop
  select array_agg(transaction_id) into ids from (
   select transaction_id from private.yt_kds_signal_outbox where scope=s
   order by transaction_id limit 5000
  ) q;
  if ids is null then continue;end if;
  perform realtime.send(jsonb_build_object('scope',s),'changed','yt-work-'||s,true);
  delete from private.yt_kds_signal_outbox where scope=s and transaction_id=any(ids);
 end loop;
end $fn$;
revoke all on function private.yt_kds_flush_signals() from public,anon,authenticated;

do $migration$
declare d text; old text; core text;
begin
 select pg_get_functiondef('private.yt_kds_sources()'::regprocedure) into d;
 if position('where o.source=''future_pos''' in d)=0
 or position('where r.status=''pending''' in d)=0
 or position('where r.status in(''pending'',''accepted'',''preparing'')' in d)=0 then
  raise exception 'kds_sources_changed';
 end if;
 d:=replace(d,'FUNCTION private.yt_kds_sources()','FUNCTION private.yt_kds_source(p_kind text, p_target uuid)');
 d:=replace(d,'where o.source=''future_pos''','where p_kind=''order'' and i.id=p_target and o.source=''future_pos''');
 d:=replace(d,'where r.status=''pending''','where p_kind=''freeflow'' and r.id=p_target and r.status=''pending''');
 d:=replace(d,'where r.status in(''pending'',''accepted'',''preparing'')','where p_kind=''storebox'' and r.id=p_target and r.status in(''pending'',''accepted'',''preparing'')');
 execute d;
 select pg_get_functiondef('private.yt_kds_seed(text,uuid)'::regprocedure) into d;
 old:='private.yt_kds_sources()';
 if position(old in d)=0 then raise exception 'kds_seed_changed';end if;
 execute replace(d,old,'private.yt_kds_source(p_kind,p_target)');

 select pg_get_functiondef('private.yt_kds_snapshot()'::regprocedure) into d;
 old:='select jsonb_build_object(''overdue_threshold_minutes''';
 if position(old in d)=0 then raise exception 'kds_snapshot_changed';end if;
 d:=replace(d,'private.yt_kds_sources()','sources');
 d:=replace(d,old,'with sources as materialized (select * from private.yt_kds_sources()) '||old);
 execute d;

 select pg_get_functiondef('private.yt_kds_multi(text,jsonb)'::regprocedure) into d;
 old:='from private.yt_kds_sources() s where s.kind=k and s.target=v_target';
 if position(old in d)=0 then raise exception 'kds_multi_changed';end if;
 d:=replace(d,old,'from private.yt_kds_source(k,v_target) s');
 -- Keep the public entry point and its permissions stable.
 core:=replace(d,'FUNCTION private.yt_kds_multi(p_action text, p_data jsonb)',
                  'FUNCTION private.yt_kds_multi_core(p_action text, p_data jsonb)');
 if core=d then raise exception 'kds_multi_signature_changed';end if;
 execute core;
 execute $wrapper$
 create or replace function private.yt_kds_multi(p_action text,p_data jsonb)
 returns jsonb language plpgsql security definer set search_path='' as $body$
 declare previous text:=coalesce(current_setting('yt.kds.defer_signals',true),''); result jsonb;
 begin
  if p_action in ('claim','release','serve','cancel','mode') then
   perform set_config('yt.kds.defer_signals','on',true);
  end if;
  result:=private.yt_kds_multi_core(p_action,p_data);
  perform set_config('yt.kds.defer_signals',previous,true);
  return result;
 end $body$
 $wrapper$;

 select pg_get_functiondef('private.yt_work_refresh_signal()'::regprocedure) into d;
 old:='perform realtime.send(';
 if position(old in d)=0 then raise exception 'work_signal_changed';end if;
 d:=replace(d,old,$replacement$
 if current_setting('yt.kds.defer_signals',true)='on' then
  insert into private.yt_kds_signal_outbox(transaction_id,scope)
   values(txid_current(),scope) on conflict do nothing;
  return null;
 end if;
 perform realtime.send($replacement$);
 execute d;
end $migration$;
revoke all on function private.yt_kds_source(text,uuid) from public,anon,authenticated;
revoke all on function private.yt_kds_multi_core(text,jsonb) from public,anon,authenticated;

-- Broadcasts are delivered after the business transaction commits. A failed
-- broadcast remains queued for the next run. Existing polling remains a fallback.
select cron.schedule('yt-kds-flush-signals','5 seconds','select private.yt_kds_flush_signals()');
