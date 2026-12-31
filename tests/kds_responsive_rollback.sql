-- All fixtures and mode changes are rolled back, including queued notifications.
do $test$
declare actor uuid; product uuid; ord uuid; item uuid; v bigint; op jsonb; r jsonb; menu uuid; session_id uuid; ff uuid; box uuid; box_request uuid;
begin
 begin
  select auth_user_id into actor from public.work_accounts where role='owner' and active and not must_change_password limit 1;
  if actor is null then raise exception 'fixture_owner_missing';end if;
  perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','sub',actor)::text,true);
  perform set_config('request.jwt.claim.sub',actor::text,true);
  perform set_config('lock_timeout','1s',true);
  perform set_config('yt.kds.defer_signals','on',true);
  insert into public.yt_shop_products(title,price_rm,active,is_drink)
   values('Rollback KDS responsive',18,true,true) returning id into product;
  insert into public.yt_member_orders(source,status,amount_rm,payment_status,checkout_mode,created_by,accepted_by,accepted_at,order_no)
   values('future_pos','confirmed',36,'unpaid','pay_later',actor,actor,clock_timestamp(),'KDS-TEST-'||gen_random_uuid()) returning id into ord;
  insert into public.yt_member_order_items(order_id,product_id,item_name,quantity,unit_price_rm)
   values(ord,product,'Rollback KDS responsive',2,18) returning id into item;
  insert into public.yt_freeflow_menus(name) values('Rollback KDS menu') returning id into menu;
  insert into public.yt_freeflow_menu_items(menu_id,product_id) values(menu,product);
  insert into public.yt_freeflow_sessions(order_id,menu_id,capacity,table_label,business_day,starts_at,ends_at,created_by)
   values(ord,menu,2,'KDS TEST',private.yt_business_day(clock_timestamp()),clock_timestamp()-interval '1 hour',clock_timestamp()+interval '1 hour',actor) returning id into session_id;
  insert into public.yt_freeflow_requests(session_id,product_id,item_name,table_label,request_id,kitchen_batch_id,kitchen_started_at,is_group_order)
   values(session_id,product,'Rollback KDS responsive','KDS TEST',gen_random_uuid(),gen_random_uuid(),clock_timestamp(),true) returning id into ff;
  insert into public.yt_store_boxes(source_order_id,source_order_item_id,product_id,name,mode,unit_label,total_units,request_limit,expiry_days,components,status,storage_expires_at)
   values(ord,item,product,'Rollback KDS box','package','杯',2,2,30,'[{"key":"a","name":"Test","total_units":2,"served_units":0}]','active',clock_timestamp()+interval '1 day') returning id into box;
  insert into public.yt_store_box_requests(box_id,quantity,client_request_id,table_label,selections)
   values(box,2,gen_random_uuid(),'KDS TEST','[{"key":"a","name":"Test","quantity":2}]') returning id into box_request;
  if exists(select 1 from (values ('order',item),('freeflow',ff),('storebox',box_request)) k(kind,target)
   where not exists(select 1 from private.yt_kds_source(k.kind,k.target))) then raise exception 'targeted_source_missing';end if;
  if exists((select * from private.yt_kds_sources() where target in(item,ff,box_request))
    except all (select x.* from (values ('order',item),('freeflow',ff),('storebox',box_request)) k(kind,target)
      cross join lateral private.yt_kds_source(k.kind,k.target) x)) then raise exception 'targeted_source_mismatch';end if;
  if exists((select * from private.yt_kds_sources() where kind='order' and target=item)
   except all (select * from private.yt_kds_source('order',item))) then raise exception 'source_mismatch';end if;
  if not exists(select 1 from private.yt_kds_source('order',item)) then raise exception 'source_missing';end if;
  select version into v from private.yt_kds_mode where id;
  if not(select enabled from private.yt_kds_mode where id) then
   perform public.yt_kds_multi('mode',jsonb_build_object('request_id',gen_random_uuid(),'enabled',true,'expected_version',v));
  end if;
  op:=jsonb_build_object('request_id',gen_random_uuid(),'items',jsonb_build_array(jsonb_build_object('kind','order','target',item,'cups',jsonb_build_array(1))));
  r:=public.yt_kds_multi('claim',op);
  if not coalesce((r->>'ok')::boolean,false) then raise exception 'claim_failed';end if;
  perform public.yt_kds_multi('claim',op);
  if (select count(*) from private.yt_kds_units where kind='order' and target=item and state='claimed')<>1 then raise exception 'claim_duplicate';end if;
  if not exists(select 1 from private.yt_kds_signal_outbox where scope='orders') then raise exception 'signal_missing';end if;
  op:=jsonb_build_object('request_id',gen_random_uuid(),'items',jsonb_build_array(jsonb_build_object('kind','order','target',item,'cups',jsonb_build_array(1))));
  perform public.yt_kds_multi('serve',op);
  perform public.yt_kds_multi('serve',op);
  if (select count(*) from private.yt_kds_units where kind='order' and target=item and state='served')<>1 then raise exception 'serve_duplicate';end if;
  if not exists(select 1 from jsonb_array_elements(private.yt_kds_snapshot()->'targets') x where x->>'target'=item::text) then
   raise exception 'snapshot_missing';
  end if;
  op:=jsonb_build_object('request_id',gen_random_uuid(),'items',jsonb_build_array(jsonb_build_object('kind','freeflow','target',ff,'cups',jsonb_build_array(1))));
  perform public.yt_kds_multi('claim',op);
  begin
   perform public.yt_kds_multi('claim',op||jsonb_build_object('request_id',gen_random_uuid()));
   raise exception 'conflicting_claim_accepted';
  exception when raise_exception then if sqlerrm<>'kds_claim_changed' then raise;end if;end;
  op:=op||jsonb_build_object('request_id',gen_random_uuid());
  perform public.yt_kds_multi('serve',op);
  if (select status from public.yt_freeflow_requests where id=ff)<>'served' then raise exception 'freeflow_not_served';end if;
  op:=jsonb_build_object('request_id',gen_random_uuid(),'items',jsonb_build_array(jsonb_build_object('kind','storebox','target',box_request,'cups',jsonb_build_array(1))));
  perform public.yt_kds_multi('claim',op);
  op:=op||jsonb_build_object('request_id',gen_random_uuid());
  perform public.yt_kds_multi('serve',op);
  perform public.yt_kds_multi('serve',op);
  if (select served_units from public.yt_store_boxes where id=box)<>1 then raise exception 'storebox_duplicate_or_missing';end if;
  raise exception using errcode='P1234',message='rollback_test_complete';
 exception when sqlstate 'P1234' then null;
 end;
end $test$;
