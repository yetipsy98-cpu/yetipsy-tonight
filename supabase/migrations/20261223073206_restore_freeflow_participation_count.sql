-- Keep the owner's historical FreeFlow participation count alongside last-active details.
create or replace function private.yt_freeflow_core_before_feedback(p_actor uuid,p_guest boolean,p_action text,p_data jsonb)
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
    and (browser_info is distinct from client or browser_info_at is null or browser_info_at<clock_timestamp()-interval '30 seconds');
 elsif p_action='manage' then
  select coalesce(jsonb_agg(
   s.value||jsonb_build_object('members',coalesce((
    select jsonb_agg(m.value||jsonb_build_object(
     'browser_info',coalesce(b.browser_info,'{}'::jsonb),
     'browser_info_at',b.browser_info_at,
     'participation_count',case
      when b.guest_id is not null and exists(
       select 1 from public.yt_freeflow_guests g
       where g.id=b.guest_id and g.expires_at<=clock_timestamp()
      ) then null
      else (
       select count(distinct hs.id)
       from public.yt_freeflow_members hm
       join public.yt_freeflow_sessions hs on hs.id=hm.session_id
       join public.yt_member_orders ho on ho.id=hs.order_id
       where ((b.guest_id is not null and hm.guest_id=b.guest_id)
          or (b.guest_id is null and b.customer_id is not null and hm.customer_id=b.customer_id))
        and hs.starts_at<=clock_timestamp()
        and ho.status not in('cancelled','refunded')
        and ho.payment_status<>'refunded'
        and not ho.cancel_after_refund
      )
     end
    ) order by m.ord)
    from jsonb_array_elements(coalesce(s.value->'members','[]'::jsonb)) with ordinality m(value,ord)
    left join public.yt_freeflow_members b on b.id=(m.value->>'id')::uuid
   ),'[]'::jsonb)) order by s.ord
  ),'[]'::jsonb) into sessions
  from jsonb_array_elements(coalesce(result->'sessions','[]'::jsonb)) with ordinality s(value,ord);
  result:=jsonb_set(result,'{sessions}',sessions,true);
 end if;

 return result;
end $$;
