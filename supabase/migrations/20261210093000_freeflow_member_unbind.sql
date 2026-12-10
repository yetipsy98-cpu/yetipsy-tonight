-- Remove a FreeFlow binding without erasing customer cup/review history.
alter table public.yt_freeflow_members
 drop constraint if exists yt_freeflow_members_status_check;
alter table public.yt_freeflow_members
 add constraint yt_freeflow_members_status_check
 check (status = any (array['active'::text,'paused'::text,'closed'::text,'removed'::text]));

create or replace function private.yt_freeflow_bind_actor(p_session uuid,p_customer uuid,p_guest boolean) returns jsonb
language plpgsql set search_path='' as $$
declare s public.yt_freeflow_sessions%rowtype;o public.yt_member_orders%rowtype;b uuid;existing_status text;
begin
 if p_guest then
  if not exists(select 1 from public.yt_freeflow_guests where id=p_customer) then raise exception 'guest_token_invalid';end if;
 elsif auth.uid() is null or not exists(select 1 from public.pin_accounts where auth_user_id=p_customer)
  or exists(select 1 from public.work_accounts where auth_user_id=p_customer) then raise exception 'customer_only';end if;
 perform pg_advisory_xact_lock(hashtextextended('freeflow-member:'||p_customer::text,0));
 select * into s from public.yt_freeflow_sessions where id=p_session for update;
 if not found then raise exception 'freeflow_session_missing';end if;
 select * into o from public.yt_member_orders where id=s.order_id for share;
 if o.status in('cancelled','pending','refunded') or o.payment_status='refunded' or o.cancel_after_refund then raise exception 'freeflow_order_invalid';end if;
 if s.status<>'active' or clock_timestamp()>=s.ends_at then raise exception 'freeflow_unavailable';end if;
 select id,status into b,existing_status from public.yt_freeflow_members
 where session_id=s.id and coalesce(customer_id,guest_id)=p_customer and status<>'removed';
 if b is not null then return jsonb_build_object('member_id',b,'already_bound',true);end if;
 select id into b from public.yt_freeflow_members
 where session_id=s.id and coalesce(customer_id,guest_id)=p_customer and status='removed' for update;
 if b is not null then
  update public.yt_freeflow_members set status='active' where id=b;
  return jsonb_build_object('member_id',b,'rebound',true);
 end if;
 if exists(select 1 from public.yt_freeflow_members m join public.yt_freeflow_sessions x on x.id=m.session_id
 where coalesce(m.customer_id,m.guest_id)=p_customer and m.status not in('closed','removed') and x.status<>'closed' and x.ends_at>clock_timestamp()) then raise exception 'freeflow_already_bound';end if;
 if (select count(*) from public.yt_freeflow_members where session_id=s.id and status<>'removed')>=s.capacity then raise exception 'freeflow_full';end if;
 insert into public.yt_freeflow_members(session_id,customer_id,guest_id)
 values(s.id,case when not p_guest then p_customer end,case when p_guest then p_customer end) returning id into b;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(case when not p_guest then auth.uid() end,'freeflow.bind','freeflow_member',b,
 jsonb_build_object('session_id',s.id,'customer_id',case when not p_guest then p_customer end,'guest_id',case when p_guest then p_customer end));
 return jsonb_build_object('member_id',b);
end$$;
revoke all on function private.yt_freeflow_bind_actor(uuid,uuid,boolean) from public,anon,authenticated;

create or replace function private.yt_ff_sync_order(p_order uuid) returns void
language plpgsql set search_path='' as $$
declare s public.yt_freeflow_sessions%rowtype;o public.yt_member_orders%rowtype;n integer;bound integer;waiting integer;
begin
 select * into o from public.yt_member_orders where id=p_order;
 for s in select * from public.yt_freeflow_sessions where order_id=p_order and anchor_item_id is not null order by id for update loop
  select coalesce(sum(i.quantity*l.pax_per_unit),0) into n
  from public.yt_freeflow_sale_lines l
  join public.yt_member_order_items i on i.id=l.order_item_id
  where l.session_id=s.id;
  if n=0 and o.status not in('cancelled','refunded') and o.payment_status<>'refunded' and not o.cancel_after_refund
   and (exists(select 1 from public.yt_freeflow_members where session_id=s.id and status<>'removed')
    or exists(select 1 from public.yt_freeflow_requests where session_id=s.id and status='pending')) then
   raise exception 'amba_capacity_in_use';
  end if;
  if o.status in('cancelled','refunded') or o.payment_status='refunded' or o.cancel_after_refund or n=0 then
   update public.yt_freeflow_sessions set status='closed',bind_token=null,token_expires_at=null where id=s.id;
  else
   select count(*) into bound from public.yt_freeflow_members where session_id=s.id and status<>'removed';
   select count(*) into waiting from public.yt_freeflow_requests where session_id=s.id and status='pending';
   if n>500 or (n<s.capacity and n<greatest(bound,waiting)) then raise exception 'amba_capacity_in_use';end if;
   update public.yt_freeflow_sessions set capacity=n,business_day=coalesce(o.pos_business_day,s.business_day) where id=s.id;
  end if;
 end loop;
end$$;
revoke all on function private.yt_ff_sync_order(uuid) from public,anon,authenticated;

create or replace function public.yt_freeflow_member_remove(p_member uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare m public.yt_freeflow_members%rowtype;s public.yt_freeflow_sessions%rowtype;
begin
 if auth.uid() is null or not (private.yt_work_owner() or private.yt_pos_work_cashier()) then raise exception 'cashier_only';end if;
 select * into m from public.yt_freeflow_members where id=p_member;
 if not found then raise exception 'freeflow_member_missing';end if;
 perform pg_advisory_xact_lock(hashtextextended('freeflow-member:'||coalesce(m.customer_id,m.guest_id)::text,0));
 select * into s from public.yt_freeflow_sessions where id=m.session_id for update;
 if not found then raise exception 'freeflow_session_missing';end if;
 select * into m from public.yt_freeflow_members where id=p_member for update;
 if m.status='removed' then return jsonb_build_object('id',m.id,'session_id',m.session_id,'removed',true,'idempotent',true);end if;
 update public.yt_freeflow_members set status='removed' where id=m.id;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'freeflow.member_removed','freeflow_member',m.id,jsonb_build_object('session_id',m.session_id,'order_id',s.order_id,'previous_status',m.status));
 return jsonb_build_object('id',m.id,'session_id',m.session_id,'removed',true);
end$$;
revoke all on function public.yt_freeflow_member_remove(uuid) from public,anon;
grant execute on function public.yt_freeflow_member_remove(uuid) to authenticated;

CREATE OR REPLACE FUNCTION private.yt_freeflow_core(p_actor uuid, p_guest boolean, p_action text, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare result jsonb;sessions jsonb;
begin
 result:=private.yt_freeflow_core_before_feedback(p_actor,p_guest,p_action,p_data);
 if p_action='mine' then
  select coalesce(jsonb_agg(e.value order by e.ord),'[]'::jsonb) into result
  from jsonb_array_elements(coalesce(result,'[]'::jsonb)) with ordinality e(value,ord)
  join public.yt_freeflow_members m on m.id=nullif(e.value->>'member_id','')::uuid
  where m.status<>'removed';
 elsif p_action='manage' then
  select coalesce(jsonb_agg(s.value||jsonb_build_object(
   'members',coalesce((
    select jsonb_agg(m.value||jsonb_build_object(
     'browser_info',coalesce(b.browser_info,'{}'::jsonb),
     'browser_info_at',b.browser_info_at,
     'participation_count',case
      when b.guest_id is not null and exists(select 1 from public.yt_freeflow_guests g where g.id=b.guest_id and g.expires_at<=clock_timestamp()) then null
      else (select count(distinct hs.id)
       from public.yt_freeflow_members hm
       join public.yt_freeflow_sessions hs on hs.id=hm.session_id
       join public.yt_member_orders ho on ho.id=hs.order_id
       where ((b.guest_id is not null and hm.guest_id=b.guest_id) or (b.guest_id is null and b.customer_id is not null and hm.customer_id=b.customer_id))
        and hs.starts_at<=clock_timestamp()
        and ho.status not in('cancelled','refunded') and ho.payment_status<>'refunded' and not ho.cancel_after_refund) end
    ) order by m.ord)
    from jsonb_array_elements(coalesce(s.value->'members','[]'::jsonb)) with ordinality m(value,ord)
    left join public.yt_freeflow_members b on b.id=(m.value->>'id')::uuid
    where b.status is distinct from 'removed'
   ),'[]'::jsonb),
   'reviews',case when private.yt_work_owner() then coalesce((
    select jsonb_agg(jsonb_build_object(
     'reviewer',coalesce(nullif(btrim(p.display_name),''),case when m.guest_id is not null then '访客 '||upper(right(m.id::text,4)) else '会员' end),
     'rating',r.rating,'tags',to_jsonb(r.tags),'comment',r.comment,
     'phone',case when r.contact_consent then r.phone end,'contact_consent',r.contact_consent,
     'submitted_at',r.submitted_at,'updated_at',r.updated_at,'edit_until',r.edit_until
    ) order by r.submitted_at desc)
    from public.yt_freeflow_session_reviews r
    join public.yt_freeflow_members m on m.id=r.member_id
    left join public.profiles p on p.id=m.customer_id
    where r.session_id=(s.value->>'id')::uuid
   ),'[]'::jsonb ) else null end
  ) order by s.ord),'[]'::jsonb) into sessions
  from jsonb_array_elements(coalesce(result->'sessions','[]'::jsonb)) with ordinality s(value,ord);
  result:=jsonb_set(result,'{sessions}',sessions,true);
 end if;
 return result;
end $function$;

create or replace function private.yt_freeflow_binding_status(p_session uuid,p_token uuid default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare s public.yt_freeflow_sessions%rowtype;
begin
 if auth.uid() is null or not coalesce(private.yt_pos_work_staff(),false) then raise exception 'staff_only';end if;
 select * into s from public.yt_freeflow_sessions where id=p_session;
 if not found then raise exception 'freeflow_unavailable';end if;
 return jsonb_build_object('id',s.id,'capacity',s.capacity,'status',s.status,
  'token_valid',p_token is not null and s.bind_token=p_token and s.token_expires_at>clock_timestamp()
   and s.status='active' and s.ends_at>clock_timestamp() and exists(
    select 1 from public.yt_member_orders o where o.id=s.order_id and o.status not in ('cancelled','refunded')
     and o.payment_status<>'refunded' and not o.cancel_after_refund),
  'members',coalesce((select jsonb_agg(jsonb_build_object('id',m.id,'guest',m.guest_id is not null,
   'name',coalesce(nullif(p.display_name,''),case when m.guest_id is not null then '访客 '||upper(right(m.id::text,4)) else '会员' end),
   'status',m.status,'bound_at',m.bound_at) order by m.bound_at,m.id)
   from public.yt_freeflow_members m left join public.profiles p on p.id=m.customer_id where m.session_id=s.id and m.status<>'removed'),'[]'::jsonb));
end $$;
revoke all on function private.yt_freeflow_binding_status(uuid,uuid) from public,anon,authenticated;
