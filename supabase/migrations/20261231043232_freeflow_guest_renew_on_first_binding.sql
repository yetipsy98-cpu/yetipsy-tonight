-- Start the 30-day window at the first binding as well as at subsequent bindings.
create or replace function private.yt_ff_guest_visit_after_insert() returns trigger
language plpgsql security definer set search_path='' as $$
declare inserted_rows integer;
begin
 if new.guest_id is null then return new;end if;
 perform pg_advisory_xact_lock(hashtextextended('freeflow-guest-expiry:'||new.guest_id::text,0));
 insert into private.yt_freeflow_guest_visits(guest_id,session_id)
 values(new.guest_id,new.session_id) on conflict do nothing;
 get diagnostics inserted_rows=row_count;
 if inserted_rows>0 then
  update public.yt_freeflow_guests
   set expires_at=greatest(expires_at,clock_timestamp()+interval '30 days')
   where id=new.guest_id and expires_at>clock_timestamp();
 end if;
 return new;
end $$;
revoke all on function private.yt_ff_guest_visit_after_insert() from public,anon,authenticated;
