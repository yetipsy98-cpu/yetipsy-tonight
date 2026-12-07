-- FreeFlow shortages follow the POS-wide business-day cutoff.
create or replace function private.yt_ff_stock_until(p_time timestamptz)
returns timestamptz language sql stable set search_path='' as $$
 select private.yt_business_start(private.yt_business_day(p_time)+1)
$$;
revoke all on function private.yt_ff_stock_until(timestamptz) from public,anon,authenticated;