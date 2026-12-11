-- Do not create a FreeFlow group while its POS order still has a temporary TMP number.
-- If Owner approves the backdate request and assigns its normal order number,
-- create the saved package group at that point instead.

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

 d:=coalesce(o.pos_business_day,private.yt_business_day(o.created_at));
 insert into public.yt_freeflow_sessions(
  order_id,menu_id,capacity,table_label,business_day,starts_at,ends_at,created_by,
  package_product_id,package_name,person_price,anchor_item_id
 )
 values(
  o.id,m.id,i.quantity*rule.pax_per_unit,coalesce(o.table_label,''),d,
  (d+m.start_time) at time zone 'Asia/Kuala_Lumpur',
  ((d+case when m.end_time<=m.start_time then 1 else 0 end)+m.end_time) at time zone 'Asia/Kuala_Lumpur',
  o.created_by,i.product_id,i.item_name,round(i.unit_price_rm/rule.pax_per_unit,2),i.id
 ) returning id into sid;
 insert into public.yt_freeflow_sale_lines(order_item_id,session_id,pax_per_unit)
 values(i.id,sid,rule.pax_per_unit);
 return sid;
end
$$;
revoke all on function private.yt_ff_create_package_session(uuid) from public,anon,authenticated;

create or replace function private.yt_ff_package_item()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
declare
 rule public.yt_freeflow_packages%rowtype;
 m public.yt_freeflow_menus%rowtype;
 o public.yt_member_orders%rowtype;
 parent uuid;
begin
 if exists(select 1 from private.yt_foodcourt_history_orders where order_id=new.order_id) then return new;end if;
 select * into rule from public.yt_freeflow_packages where product_id=new.product_id;
 if not found then return new;end if;
 parent:=nullif(current_setting('yt.ff.add_to_session',true),'')::uuid;
 if parent is not null then
  if not exists(select 1 from public.yt_freeflow_sessions where id=parent and order_id=new.order_id and package_product_id=new.product_id) then raise exception 'freeflow_package_mismatch';end if;
  insert into public.yt_freeflow_sale_lines values(new.id,parent,1);return new;
 end if;
 if exists(select 1 from public.yt_ambassador_pos_sales where order_id=new.order_id) then raise exception 'freeflow_separate_amba_order';end if;
 if not rule.active then raise exception 'freeflow_package_unavailable';end if;
 select * into m from public.yt_freeflow_menus where id=rule.menu_id and active;
 if not found or not exists(select 1 from public.yt_freeflow_menu_items mi join public.yt_shop_products p on p.id=mi.product_id where mi.menu_id=rule.menu_id and p.active and p.is_drink) then raise exception 'freeflow_menu_empty';end if;
 if new.quantity*rule.pax_per_unit not between 1 and 500 then raise exception 'invalid_guest_count';end if;
 select * into o from public.yt_member_orders where id=new.order_id;
 if o.source<>'future_pos' then raise exception 'invalid_order';end if;
 if upper(coalesce(o.order_no,'')) like 'TMP-%'
    or coalesce(o.backdate_approval_status,'') in ('awaiting_payment','rejected') then return new;end if;
 perform private.yt_ff_create_package_session(new.id);
 return new;
end
$$;
revoke all on function private.yt_ff_package_item() from public,anon,authenticated;

create or replace function private.yt_ff_order_after()
returns trigger
language plpgsql
security definer
set search_path=''
as $$
declare
 item_id uuid;
 promoted boolean;
begin
 if exists(select 1 from private.yt_foodcourt_history_orders where order_id=new.id) then return new;end if;
 promoted:=upper(coalesce(old.order_no,'')) like 'TMP-%'
  and upper(coalesce(new.order_no,'')) not like 'TMP-%'
  and new.backdate_approval_status='approved'
  and new.status not in ('cancelled','refunded')
  and new.payment_status='paid'
  and not coalesce(new.cancel_after_refund,false);

 if promoted then
  -- Owner approval is the explicit authorization to complete the already-paid
  -- temporary order, including when this table already has another group.
  perform set_config('yt.ff.allow_duplicate_table','on',true);
  for item_id in
   select i.id from public.yt_member_order_items i
   join public.yt_freeflow_packages p on p.product_id=i.product_id
   where i.order_id=new.id
    and not exists(select 1 from public.yt_freeflow_sale_lines l where l.order_item_id=i.id)
   order by i.id
  loop
   perform private.yt_ff_create_package_session(item_id);
  end loop;
  perform set_config('yt.ff.allow_duplicate_table','',true);
 end if;

 if exists(select 1 from public.yt_freeflow_sessions where order_id=new.id and anchor_item_id is not null) then
  perform private.yt_ff_sync_order(new.id);
  if new.table_label is distinct from old.table_label then
   update public.yt_freeflow_sessions set table_label=coalesce(new.table_label,'')
   where order_id=new.id and anchor_item_id is not null;
  end if;
 end if;
 return new;
end
$$;
revoke all on function private.yt_ff_order_after() from public,anon,authenticated;

drop trigger if exists yt_ff_order_after on public.yt_member_orders;
create trigger yt_ff_order_after
after update of status,payment_status,pos_business_day,table_label,order_no,backdate_approval_status
on public.yt_member_orders
for each row execute function private.yt_ff_order_after();
