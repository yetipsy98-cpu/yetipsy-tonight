create or replace function private.yt_ff_create_package_session(p_item uuid)
returns uuid
language plpgsql
security definer
set search_path=''
as $$
declare
 i public.yt_member_order_items%rowtype;
 o public.yt_member_orders%rowtype;
 rule public.yt_freeflow_packages%rowtype;
 m public.yt_freeflow_menus%rowtype;
 sid uuid;
 d date;
 session_day date;
begin
 select * into i from public.yt_member_order_items where id=p_item;
 if not found or i.product_id is null then return null;end if;
 select * into o from public.yt_member_orders where id=i.order_id;
 if not found or o.source<>'future_pos' then return null;end if;
 if upper(coalesce(o.order_no,'')) like 'TMP-%'
    or coalesce(o.backdate_approval_status,'') in ('awaiting_payment','rejected')
    or o.status in ('cancelled','refunded')
    or o.payment_status='refunded'
    or coalesce(o.cancel_after_refund,false) then return null;end if;
 if exists(select 1 from private.yt_foodcourt_history_orders where order_id=o.id) then return null;end if;

 select session_id into sid from public.yt_freeflow_sale_lines where order_item_id=i.id;
 if found then return sid;end if;

 perform pg_advisory_xact_lock(hashtextextended('freeflow-package:'||o.id::text,0));
 select session_id into sid from public.yt_freeflow_sale_lines where order_item_id=i.id;
 if found then return sid;end if;

 select * into rule from public.yt_freeflow_packages where product_id=i.product_id;
 if not found then return null;end if;
 if not rule.active then raise exception 'freeflow_package_unavailable';end if;
 select * into m from public.yt_freeflow_menus where id=rule.menu_id and active;
 if not found or not exists(
  select 1 from public.yt_freeflow_menu_items mi
  join public.yt_shop_products p on p.id=mi.product_id
  where mi.menu_id=rule.menu_id and p.active and p.is_drink
 ) then raise exception 'freeflow_menu_empty';end if;
 if i.quantity*rule.pax_per_unit not between 1 and 500 then raise exception 'invalid_guest_count';end if;

 d:=coalesce(o.requested_business_day,o.pos_business_day,private.yt_business_day(o.created_at));
 session_day:=private.yt_business_day(clock_timestamp());
 insert into public.yt_freeflow_sessions(
  order_id,menu_id,capacity,table_label,business_day,starts_at,ends_at,created_by,
  package_product_id,package_name,person_price,anchor_item_id
 )
 values(
  o.id,m.id,i.quantity*rule.pax_per_unit,coalesce(o.table_label,''),d,
  (session_day+m.start_time) at time zone 'Asia/Kuala_Lumpur',
  ((session_day+case when m.end_time<=m.start_time then 1 else 0 end)+m.end_time) at time zone 'Asia/Kuala_Lumpur',
  o.created_by,i.product_id,i.item_name,round(i.unit_price_rm/rule.pax_per_unit,2),i.id
 ) returning id into sid;
 insert into public.yt_freeflow_sale_lines(order_item_id,session_id,pax_per_unit)
 values(i.id,sid,rule.pax_per_unit);
 return sid;
end
$$;
revoke all on function private.yt_ff_create_package_session(uuid) from public,anon,authenticated;

