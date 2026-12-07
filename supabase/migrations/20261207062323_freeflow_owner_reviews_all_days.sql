create or replace function public.yt_freeflow_owner_reviews(
 p_business_day date default null,
 p_rating smallint default null
)
returns jsonb
language plpgsql
security definer
set search_path=''
as $$
begin
 if not private.yt_work_owner() then
  raise exception 'owner_only' using errcode='42501';
 end if;
 if p_rating is not null and p_rating not between 1 and 5 then
  raise exception 'invalid_rating';
 end if;

 return (
  select coalesce(jsonb_agg(jsonb_build_object(
   'reviewer',coalesce(nullif(btrim(p.display_name),''),case when m.guest_id is not null then '访客 '||upper(right(m.id::text,4)) else '会员' end),
   'rating',r.rating,'tags',to_jsonb(r.tags),'comment',r.comment,
   'phone',case when r.contact_consent then r.phone end,'contact_consent',r.contact_consent,
   'submitted_at',r.submitted_at,'updated_at',r.updated_at,
   'business_day',s.business_day,'session_id',s.id,'session_name',a.name,
   'order_no',o.order_no,'table_label',s.table_label,
   'starts_at',s.starts_at,'ends_at',s.ends_at,'session_status',s.status
  ) order by s.business_day desc,r.submitted_at desc),'[]'::jsonb)
  from public.yt_freeflow_session_reviews r
  join public.yt_freeflow_members m on m.id=r.member_id
  join public.yt_freeflow_sessions s on s.id=r.session_id
  join public.yt_freeflow_menus a on a.id=s.menu_id
  join public.yt_member_orders o on o.id=s.order_id
  left join public.profiles p on p.id=m.customer_id
  where (p_business_day is null or s.business_day=p_business_day)
   and (p_rating is null or r.rating=p_rating)
 );
end;
$$;

revoke all on function public.yt_freeflow_owner_reviews(date,smallint) from public,anon,authenticated;
grant execute on function public.yt_freeflow_owner_reviews(date,smallint) to authenticated;
