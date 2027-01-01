-- Read-only reconciliation for a customer's original FreeFlow request ID.
-- A missing row is inconclusive while the original transaction is still running.
create or replace function public.yt_freeflow_request_status(p_request_id uuid, p_credential uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $function$
declare
  actor uuid;
  guest_mode boolean := p_credential is not null;
  found_request boolean;
begin
  if p_request_id is null then raise exception 'invalid_freeflow_request'; end if;
  if guest_mode then
    select id into actor from public.yt_freeflow_guests
      where token_hash=private.yt_play_hash(p_credential)
        and imported_customer_id is null and expires_at>clock_timestamp();
    if actor is null then raise exception 'guest_token_invalid'; end if;
  else
    actor:=auth.uid();
    if actor is null then raise exception 'not_authenticated'; end if;
  end if;
  select exists(
    select 1 from public.yt_freeflow_requests r
    join public.yt_freeflow_members m on m.id=coalesce(r.member_id,r.submitted_member_id)
    where r.request_id in (p_request_id,md5(p_request_id::text||':1')::uuid)
      and ((guest_mode and m.guest_id=actor) or (not guest_mode and m.customer_id=actor))
  ) into found_request;
  return jsonb_build_object('found',found_request);
end
$function$;
revoke all on function public.yt_freeflow_request_status(uuid,uuid) from public,anon,authenticated;
grant execute on function public.yt_freeflow_request_status(uuid,uuid) to anon,authenticated;
