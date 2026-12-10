-- Exclude explicitly removed FreeFlow bindings from order revision capacity checks.
CREATE OR REPLACE FUNCTION private.yt_pos_revision_lines(p_order uuid, p_items jsonb, p_cancel boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare j jsonb;old_line public.yt_member_order_items%rowtype;p public.yt_shop_products%rowtype;
 item uuid;product uuid;qty integer;price numeric;gross numeric:=0;discount numeric:=0;line_discount numeric;units integer:=0;paid_drinks integer:=0;lines jsonb:='[]';seen uuid[]:='{}';
 sale public.yt_ambassador_pos_sales%rowtype;kind text;name text;amba_seen text[]:='{}';pax integer:=0;cap integer;session uuid;ff_group record;new_capacity integer;
begin
 if p_cancel then return jsonb_build_object('lines','[]'::jsonb,'gross',0,'discount',0,'net',0);end if;
 if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 30 then raise exception 'invalid_order_revision';end if;
 select * into sale from public.yt_ambassador_pos_sales where order_id=p_order;
 for j in select value from jsonb_array_elements(p_items) loop
  kind:=nullif(j->>'amba_kind','');
  if kind is null and nullif(j->>'product_id','') is null and nullif(j->>'item_id','') is not null then
   select case item_name when 'Freeflow Male' then 'male' when 'Freeflow Female' then 'female' end into kind from public.yt_member_order_items where id=(j->>'item_id')::uuid and order_id=p_order and product_id is null;
  end if;
  if kind is not null then
   if sale.order_id is null or kind not in ('male','female') or kind=any(amba_seen) or nullif(j->>'product_id','') is not null then raise exception 'invalid_amba_line';end if;
   if coalesce(j->>'quantity','') !~ '^[0-9]{1,3}$' then raise exception 'invalid_quantity';end if;
   qty:=(j->>'quantity')::integer;
   if qty not between 1 and 500 then raise exception 'invalid_quantity';end if;
   name:=case kind when 'male' then 'Freeflow Male' else 'Freeflow Female' end;
   item:=null;old_line:=null;
   if nullif(j->>'item_id','') is not null then
    item:=(j->>'item_id')::uuid;select * into old_line from public.yt_member_order_items where id=item and order_id=p_order;
    if not found or item=any(seen) then raise exception 'invalid_order_line';end if;seen:=array_append(seen,item);
    if old_line.product_id is not null or old_line.item_name<>name then item:=null;end if;
   end if;
   price:=case kind when 'male' then sale.male_price else sale.female_price end;
   if j ? 'unit_price_rm' then
    if coalesce(j->>'unit_price_rm','') !~ '^[0-9]{1,4}(\.[0-9]{1,2})?$' then raise exception 'invalid_revision_price';end if;
    price:=(j->>'unit_price_rm')::numeric;
   end if;
   if price not between 0 and 5000 then raise exception 'invalid_revision_price';end if;
   amba_seen:=array_append(amba_seen,kind);pax:=pax+qty;gross:=gross+qty*price;
   if gross>100000 or pax>500 then raise exception 'order_too_large';end if;
   lines:=lines||jsonb_build_array(jsonb_build_object('item_id',item,'product_id',null,'amba_kind',kind,'name',name,'quantity',qty,'unit_price_rm',price,'discount_rm',0,'is_drink',false,'series_id',null));
   continue;
  end if;
  if coalesce(j->>'product_id','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or coalesce(j->>'quantity','') !~ '^[0-9]{1,3}$' then raise exception 'invalid_order_line';end if;
  product:=(j->>'product_id')::uuid;qty:=(j->>'quantity')::integer;
  if qty<1 or qty>(case when exists(select 1 from public.yt_freeflow_packages where product_id=product) or exists(select 1 from private.yt_foodcourt_history_orders where order_id=p_order) then 500 else 20 end) then raise exception 'invalid_quantity';end if;
  item:=null;old_line:=null;
  if nullif(j->>'item_id','') is not null then
   item:=(j->>'item_id')::uuid;
   select * into old_line from public.yt_member_order_items where id=item and order_id=p_order;
   if not found or item=any(seen) then raise exception 'invalid_order_line';end if;seen:=array_append(seen,item);
  end if;
  if item is not null and product is distinct from old_line.product_id and exists(select 1 from public.yt_freeflow_sale_lines where order_item_id=item) then raise exception 'freeflow_package_locked';end if;
  select * into p from public.yt_shop_products where id=product for share;
  if not found or (not p.active and product is distinct from old_line.product_id) then raise exception 'product_unavailable';end if;
  -- A different product is a new line. Retire the original line in apply, retaining its immutable snapshot and benefit history.
  if old_line.id is not null and product is distinct from old_line.product_id then item:=null;end if;
  price:=case when product=old_line.product_id then old_line.unit_price_rm else p.price_rm end;
  if j ? 'unit_price_rm' then
   if coalesce(j->>'unit_price_rm','') !~ '^[0-9]{1,4}(\.[0-9]{1,2})?$' then raise exception 'invalid_revision_price';end if;
   price:=(j->>'unit_price_rm')::numeric;
  end if;
  if price not between 0 and 5000 then raise exception 'invalid_revision_price';end if;
  select coalesce(sum(least(u.reward_discount_rm,price)),0),count(*) filter(where price>u.reward_discount_rm)
  into line_discount,paid_drinks from public.yt_pos_item_units u where u.order_item_id=item and u.unit_number<=qty;
  gross:=gross+qty*price;discount:=discount+line_discount;units:=units+case when exists(select 1 from public.yt_freeflow_packages where product_id=product) then 0 else qty end;
  if gross>100000 or units>(case when exists(select 1 from private.yt_foodcourt_history_orders where order_id=p_order) then 15000 else 80 end) then raise exception 'order_too_large';end if;
  lines:=lines||jsonb_build_array(jsonb_build_object('item_id',item,'product_id',product,'name',case when product=old_line.product_id then old_line.item_name else p.title end,
   'quantity',qty,'unit_price_rm',price,'discount_rm',line_discount,'is_drink',case when product=old_line.product_id then old_line.is_drink_at_order else p.is_drink end,'series_id',case when product=old_line.product_id then old_line.series_id_at_order else p.series_id end));
 end loop;
 if sale.order_id is not null then
  if pax<1 then raise exception 'amba_person_required';end if;
  select id into session from public.yt_freeflow_sessions where order_id=p_order for update;
  if session is not null then
   select greatest((select count(*) from public.yt_freeflow_members where session_id=session and status<>'removed'),(select count(*) from public.yt_freeflow_requests r where r.session_id=session and r.status='pending')) into cap;
   if pax<cap then raise exception 'amba_capacity_in_use';end if;
  end if;
 end if;
 for ff_group in select id,capacity from public.yt_freeflow_sessions where order_id=p_order and anchor_item_id is not null loop
  select coalesce(sum((l->>'quantity')::integer*x.pax_per_unit),0) into new_capacity from jsonb_array_elements(lines) l join public.yt_freeflow_sale_lines x on x.order_item_id=nullif(l->>'item_id','')::uuid where x.session_id=ff_group.id;
  if new_capacity>500 or (new_capacity<ff_group.capacity and new_capacity<greatest((select count(*) from public.yt_freeflow_members where session_id=ff_group.id and status<>'removed'),(select count(*) from public.yt_freeflow_requests where session_id=ff_group.id and status='pending'))) then raise exception 'amba_capacity_in_use';end if;
 end loop;
 if discount>0 and not exists(select 1 from jsonb_array_elements(lines) l where (l->>'is_drink')::boolean and (l->>'quantity')::integer*(l->>'unit_price_rm')::numeric>(l->>'discount_rm')::numeric) then raise exception 'minimum_one_paid_drink';end if;
 return jsonb_build_object('lines',lines,'gross',gross,'discount',discount,'net',greatest(0,gross-discount));
end $function$
;
