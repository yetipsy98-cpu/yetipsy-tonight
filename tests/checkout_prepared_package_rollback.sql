-- All fixtures and payment entries are rolled back by the sentinel exception.
do $test$
declare actor uuid; product uuid; ord uuid; item uuid; result jsonb;
 box public.yt_store_boxes%rowtype; case_no integer; already integer; queued integer;
begin
 begin
  select auth_user_id into actor from public.work_accounts
   where role='owner' and active and not must_change_password limit 1;
  if actor is null then raise exception 'fixture_owner_missing';end if;
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',actor)::text,true);
  insert into public.yt_shop_products(title,price_rm,active)
   values('rollback checkout production test',99.90,true) returning id into product;
  perform public.yt_store_box_rule_save(product,'package',3,3,30,'杯',null,false,true);
  for case_no in 1..3 loop
   already:=case case_no when 1 then 3 when 2 then 1 else 0 end;
   insert into public.yt_member_orders(source,status,amount_rm,payment_status,created_by,accepted_by,accepted_at)
    values('future_pos',case when already>0 then 'fulfilled' else 'confirmed' end,99.90,'unpaid',actor,actor,now())
    returning id into ord;
   insert into public.yt_member_order_items(order_id,product_id,item_name,quantity,unit_price_rm,fulfilled)
    values(ord,product,'rollback checkout production test',1,99.90,already>0) returning id into item;
   if already>0 then
    insert into private.yt_store_box_prep_intents(order_id,actor_id,preps)
     values(ord,actor,jsonb_build_array(jsonb_build_object('item_id',item,'selections',
      jsonb_build_array(jsonb_build_object('key','default','quantity',already)))));
   end if;
   result:=private.yt_pos_checkout_with_prep(ord,'cash',
    jsonb_build_array(jsonb_build_object('item_id',item,'selections',
      jsonb_build_array(jsonb_build_object('key','default','quantity',3)))));
   select * into box from public.yt_store_boxes where source_order_item_id=item;
   if not found or box.served_units<>already then raise exception 'credit_mismatch case %',case_no;end if;
   select coalesce(sum(quantity),0) into queued from public.yt_store_box_requests where box_id=box.id;
   if queued<>3-already then raise exception 'duplicate_queue case %: %',case_no,queued;end if;
   if (select count(*) from public.yt_pos_payment_entries where order_id=ord and kind='sale')<>1 then
    raise exception 'payment_count_mismatch';
   end if;
  end loop;
  insert into public.yt_member_orders(source,status,amount_rm,payment_status,created_by,accepted_by,accepted_at)
   values('future_pos','confirmed',99.90,'unpaid',actor,actor,now()) returning id into ord;
  insert into public.yt_member_order_items(order_id,product_id,item_name,quantity,unit_price_rm)
   values(ord,product,'rollback pending production',1,99.90) returning id into item;
  insert into private.yt_store_box_prep_intents(order_id,actor_id,preps)
   values(ord,actor,jsonb_build_array(jsonb_build_object('item_id',item,'selections',
    jsonb_build_array(jsonb_build_object('key','default','quantity',3)))));
  begin
   perform private.yt_pos_checkout_with_prep(ord,'cash','[]');
   raise exception 'expected_pending_guard';
  exception when others then
   if sqlerrm<>'package_prep_in_progress' then raise;end if;
  end;
  raise exception using errcode='P1234',message='rollback_test_complete';
 exception when sqlstate 'P1234' then null;
 end;
end $test$;
