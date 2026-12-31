-- Record customer activity on successful orders without adding polling writes.
create or replace function private.yt_freeflow_core(p_actor uuid,p_guest boolean,p_action text,p_data jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; sessions jsonb;
begin
 if p_action in ('upgrade_options','upgrade_quote','upgrade') then
  return private.yt_ff_upgrade(p_actor,p_action,p_data);
 end if;
 result:=private.yt_freeflow_core_before_feedback(p_actor,p_guest,p_action,p_data);

 -- Both individual and whole-table customer orders use the order action.
 -- Staff orders use staff_order. Retries return idempotent=true.
 if p_action='order' and result is not null and not coalesce((result->>'idempotent')::boolean,false) then
  update public.yt_freeflow_members
   set browser_info_at=clock_timestamp()
   where id=nullif(p_data->>'member_id','')::uuid
    and coalesce(customer_id,guest_id)=p_actor
    and (browser_info_at is null or browser_info_at<clock_timestamp()-interval '30 seconds');
 end if;

 if p_action='mine' and jsonb_typeof(result)='array' then
  select coalesce(jsonb_agg(s.value||jsonb_build_object('products',coalesce((
   select jsonb_agg(p.value||jsonb_build_object('category',coalesce(nullif(btrim(sp.category),''),'未分类')) order by p.ordinality)
   from jsonb_array_elements(coalesce(s.value->'products','[]'::jsonb)) with ordinality p(value,ordinality)
   left join public.yt_shop_products sp on sp.id=nullif(p.value->>'id','')::uuid
  ),'[]'::jsonb)) order by s.ordinality),'[]'::jsonb)
  into sessions from jsonb_array_elements(result) with ordinality s(value,ordinality);
  result:=sessions;
 end if;
 return result;
end $$;
