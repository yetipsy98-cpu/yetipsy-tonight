-- Permit authenticated work staff to quote and apply a package upgrade. Collection remains cashier-only.
CREATE OR REPLACE FUNCTION private.yt_ff_upgrade(p_actor uuid, p_action text, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
 result jsonb;
 s public.yt_freeflow_sessions%rowtype;
 o public.yt_member_orders%rowtype;
 pkg public.yt_freeflow_packages%rowtype;
 product public.yt_shop_products%rowtype;
 menu public.yt_freeflow_menus%rowtype;
 req uuid; prior jsonb; payload jsonb;
 delta numeric; discount numeric:=0; net numeric;
 matched_mode text; matched_series uuid; matched_product uuid;
 offer jsonb;
BEGIN
 IF p_actor IS NULL OR p_actor IS DISTINCT FROM auth.uid() OR NOT coalesce(private.yt_pos_work_staff(),false) THEN RAISE EXCEPTION 'cashier_only'; END IF;
 IF p_action NOT IN ('upgrade_options','upgrade_quote','upgrade') THEN RAISE EXCEPTION 'invalid_freeflow_action'; END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('freeflow-session:'||coalesce(p_data->>'order_id',''),0));
 SELECT * INTO s FROM public.yt_freeflow_sessions WHERE id=nullif(p_data->>'session_id','')::uuid AND order_id=(p_data->>'order_id')::uuid FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'freeflow_session_missing'; END IF;
 SELECT * INTO o FROM public.yt_member_orders WHERE id=s.order_id AND source='future_pos' FOR UPDATE;
 IF NOT FOUND OR s.anchor_item_id IS NULL OR s.status='closed' OR s.ends_at<=clock_timestamp()
   OR o.status IN ('pending','cancelled','refunded') OR o.payment_status='refunded' OR o.cancel_after_refund
   OR o.backdate_approval_status IN ('pending','awaiting_payment','rejected') THEN RAISE EXCEPTION 'freeflow_order_invalid'; END IF;
 IF p_action='upgrade_options' THEN
  RETURN coalesce((SELECT jsonb_agg(jsonb_build_object('product_id',p.id,'name',p.title,'price_per_person',p.price_rm)
    ORDER BY p.price_rm,p.title)
   FROM public.yt_freeflow_packages f
   JOIN public.yt_shop_products p ON p.id=f.product_id AND p.active
   JOIN public.yt_freeflow_menus m ON m.id=f.menu_id AND m.active
   WHERE f.active AND f.pax_per_unit=1 AND p.price_rm>s.person_price
    AND EXISTS(SELECT 1 FROM public.yt_freeflow_menu_items mi JOIN public.yt_shop_products d ON d.id=mi.product_id AND d.active AND d.is_drink WHERE mi.menu_id=f.menu_id)
  ),'[]'::jsonb);
 END IF;
 IF p_action='upgrade' THEN
  req:=nullif(p_data->>'request_id','')::uuid;
  IF req IS NULL THEN RAISE EXCEPTION 'request_required'; END IF;
  SELECT metadata INTO prior FROM public.audit_logs WHERE entity_id=s.id AND action='freeflow.package_upgraded' AND metadata->>'request_id'=req::text;
  IF FOUND THEN
   IF (prior->'payload'-'actor'-'session_id'-'net_delta_rm'-'discount_delta_rm') IS DISTINCT FROM p_data THEN RAISE EXCEPTION 'request_conflict'; END IF;
   RETURN prior->'result'||jsonb_build_object('idempotent',true);
  END IF;
 END IF;
 SELECT * INTO pkg FROM public.yt_freeflow_packages WHERE product_id=(p_data->>'target_product_id')::uuid AND active AND pax_per_unit=1;
 IF NOT FOUND THEN RAISE EXCEPTION 'freeflow_package_unavailable'; END IF;
 SELECT * INTO product FROM public.yt_shop_products WHERE id=pkg.product_id AND active FOR SHARE;
 SELECT * INTO menu FROM public.yt_freeflow_menus WHERE id=pkg.menu_id AND active;
 IF NOT FOUND OR product.price_rm<=s.person_price OR NOT EXISTS(
  SELECT 1 FROM public.yt_freeflow_menu_items mi JOIN public.yt_shop_products d ON d.id=mi.product_id AND d.active AND d.is_drink WHERE mi.menu_id=pkg.menu_id
 ) THEN RAISE EXCEPTION 'freeflow_package_unavailable'; END IF;
 IF p_action='upgrade' AND ((p_data->>'expected_capacity')::integer IS DISTINCT FROM s.capacity
  OR nullif(p_data->>'expected_old_product_id','')::uuid IS DISTINCT FROM s.package_product_id
  OR nullif(p_data->>'expected_price_per_person','')::numeric IS DISTINCT FROM s.person_price) THEN RAISE EXCEPTION 'freeflow_pax_changed'; END IF;
 delta:=round((product.price_rm-s.person_price)*s.capacity,2);
 -- Carry only an existing percent reward whose recorded scope covers the target package series.
 SELECT coalesce(sum(round(delta*greatest(0,least(100,hold_row.discount_value))/100,2)),0) INTO discount
 FROM public.yt_pos_reward_holds hold_row
 WHERE hold_row.order_id=o.id AND hold_row.state IN ('ready','settled')
  AND hold_row.discount_type='percent'
  AND (to_jsonb(hold_row)->>'discount_scope'='all_eligible' OR hold_row.state='settled')
  AND ((hold_row.rule_mode='series' AND nullif(to_jsonb(hold_row)->>'scope_series_id','')::uuid=(SELECT series_id FROM public.yt_shop_products WHERE id=product.id))
       OR (hold_row.rule_mode='product' AND nullif(to_jsonb(hold_row)->>'scope_product_id','')::uuid=product.id));
 IF to_regclass('public.yt_pos_reservations') IS NOT NULL THEN
  EXECUTE 'SELECT to_jsonb(r) FROM public.yt_pos_reservations r WHERE r.order_id=$1' INTO offer USING o.id;
  IF offer->>'offer_reward_id' IS NOT NULL AND offer->>'offer_redeemed_at' IS NOT NULL
   AND offer->>'offer_discount_type'='percent'
   AND ((offer->>'offer_mode'='series' AND nullif(offer->>'offer_series_id','')::uuid=(SELECT series_id FROM public.yt_shop_products WHERE id=product.id))
     OR (offer->>'offer_mode'='product' AND nullif(offer->>'offer_product_id','')::uuid=product.id)) THEN
   discount:=discount+round(delta*greatest(0,least(100,(offer->>'offer_discount_value')::numeric))/100,2);
  END IF;
 END IF;
 discount:=least(delta,discount);net:=delta-discount;
 IF p_action='upgrade_quote' THEN
  RETURN jsonb_build_object('order_id',o.id,'session_id',s.id,'old_product_id',s.package_product_id,
   'old_name',s.package_name,'old_price_per_person',s.person_price,'target_product_id',product.id,
   'target_name',product.title,'price_per_person',product.price_rm,'capacity',s.capacity,
   'gross_delta_rm',delta,'discount_delta_rm',discount,'net_delta_rm',net,'payment_status',o.payment_status);
 END IF;
 payload:=p_data||jsonb_build_object('actor',p_actor,'session_id',s.id,'net_delta_rm',net,'discount_delta_rm',discount);
 IF coalesce((p_data->>'expected_net_delta_rm')::numeric,-1) IS DISTINCT FROM net THEN RAISE EXCEPTION 'upgrade_quote_changed'; END IF;
 IF net<=0 OR o.amount_rm+net>100000 THEN RAISE EXCEPTION 'order_too_large'; END IF;
 PERFORM pg_advisory_xact_lock(781943080);
 INSERT INTO public.yt_member_order_items(order_id,product_id,item_name,quantity,unit_price_rm,fulfilled,is_drink_at_order)
 VALUES(o.id,NULL,'套餐升级：'||s.package_name||' → '||product.title||' · '||s.capacity||'人',1,net,true,false);
 UPDATE public.yt_member_orders SET amount_rm=amount_rm+net,
  settlement_due_since=CASE WHEN payment_status='paid' THEN coalesce(settlement_due_since,clock_timestamp()) ELSE settlement_due_since END,
  updated_at=clock_timestamp() WHERE id=o.id;
 UPDATE public.yt_freeflow_sessions SET menu_id=pkg.menu_id,package_product_id=product.id,package_name=product.title,
  person_price=product.price_rm WHERE id=s.id;
 UPDATE public.yt_pos_day_closings SET state='reopened',reopened_at=clock_timestamp(),reopened_by=p_actor,
  reopen_reason='FreeFlow 整组升级：'||s.package_name||' → '||product.title||' · '||o.order_no
  WHERE business_day=coalesce(o.pos_business_day,s.business_day) AND state='closed';
 result:=jsonb_build_object('order_id',o.id,'session_id',s.id,'target_name',product.title,'capacity',s.capacity,
  'gross_delta_rm',delta,'discount_delta_rm',discount,'net_delta_rm',net,'effective',true);
 INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 VALUES(p_actor,'freeflow.package_upgraded','freeflow_session',s.id,
  jsonb_build_object('request_id',req,'payload',payload,'from_product_id',s.package_product_id,'to_product_id',product.id,
   'from_name',s.package_name,'to_name',product.title,'capacity',s.capacity,'gross_delta_rm',delta,
   'discount_delta_rm',discount,'net_delta_rm',net,'result',result));
 INSERT INTO public.yt_pos_order_events(order_id,actor_id,event_type,source,note)
 VALUES(o.id,p_actor,'edited','cashier','FreeFlow 整组升级至 '||product.title||'；差价 RM'||net||' 已挂账');
 RETURN result;
END $function$;


-- A compact operational projection. Full histories, member details and menus
-- remain available through their existing, separately authorized operations.
CREATE OR REPLACE FUNCTION public.yt_freeflow_work_board()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  cashier boolean := coalesce(private.yt_pos_work_cashier(),false);
  today date := private.yt_business_day(now());
  result jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT coalesce(private.yt_pos_work_staff(),false) THEN
    RAISE EXCEPTION 'staff_only';
  END IF;
  WITH eligible AS (
    SELECT s.id,s.order_id,s.business_day,s.table_label,s.status,s.starts_at,s.ends_at,s.capacity,s.package_name,s.menu_id,s.holiday_limit_at, o.order_no,
      CASE WHEN cashier THEN greatest(0,coalesce(o.amount_rm,0)-coalesce(private.yt_pos_received(o.id),0)) ELSE NULL END AS balance
    FROM public.yt_freeflow_sessions s
    JOIN public.yt_member_orders o ON o.id=s.order_id
    WHERE upper(coalesce(o.order_no,'')) NOT LIKE 'TMP-%'
      AND o.status NOT IN ('pending','cancelled','refunded')
      AND o.payment_status<>'refunded' AND NOT coalesce(o.cancel_after_refund,false)
      AND coalesce(o.backdate_approval_status,'not_required') NOT IN ('awaiting_payment','rejected')
      AND ((s.status='active' AND (s.ends_at>clock_timestamp() OR private.yt_ff_last_call_available(s.id)))
        OR (cashier AND s.business_day=today AND greatest(0,coalesce(o.amount_rm,0)-coalesce(private.yt_pos_received(o.id),0))>0))
  ), cards AS (
    SELECT s.id,s.order_id,s.order_no,s.business_day,s.table_label,s.status,s.starts_at,s.ends_at,s.capacity,
      coalesce(s.package_name,m.name) AS name,s.balance,
      (SELECT count(*) FROM public.yt_freeflow_members b WHERE b.session_id=s.id AND b.status<>'removed') AS bound_count,
      (SELECT count(*) FROM public.yt_freeflow_requests r WHERE r.session_id=s.id AND r.status='pending') AS pending_cups,
      s.holiday_limit_at IS NOT NULL AS last_call_limited,
      EXISTS(SELECT 1 FROM private.yt_ff_last_call_groups g WHERE g.session_id=s.id) AS last_call_granted,
      (SELECT u.used_at FROM private.yt_ff_last_call_uses u WHERE u.session_id=s.id) AS last_call_used_at,
      private.yt_ff_last_call_available(s.id) AS last_call_available
    FROM eligible s JOIN public.yt_freeflow_menus m ON m.id=s.menu_id
  )
  SELECT jsonb_build_object(
    'cashier',cashier,'day',today,
    'sessions',coalesce((SELECT jsonb_agg(to_jsonb(c) ORDER BY c.table_label,c.order_no,c.id) FROM cards c),'[]'::jsonb),
    'unbound_orders',CASE WHEN cashier THEN coalesce((
      SELECT jsonb_agg(jsonb_build_object('id',o.id,'order_no',o.order_no,'table_label',o.table_label,
        'capacity',a.male_count+a.female_count) ORDER BY o.created_at DESC)
      FROM public.yt_ambassador_pos_sales a JOIN public.yt_member_orders o ON o.id=a.order_id
      WHERE a.business_day=today AND o.status NOT IN ('pending','cancelled','refunded')
       AND o.payment_status<>'refunded' AND NOT coalesce(o.cancel_after_refund,false)
       AND coalesce(o.backdate_approval_status,'not_required') NOT IN ('awaiting_payment','rejected')
       AND NOT EXISTS(SELECT 1 FROM public.yt_freeflow_sessions s WHERE s.order_id=o.id)
    ),'[]'::jsonb) ELSE '[]'::jsonb END,
    'last_call',CASE WHEN cashier THEN (
      SELECT jsonb_build_object('day',today,'used',true,'enabled',d.disabled_at IS NULL)
      FROM private.yt_ff_last_call_days d WHERE d.business_day=today
    ) ELSE NULL END
  ) INTO result;
  IF cashier AND result->'last_call'='null'::jsonb THEN
    result:=jsonb_set(result,'{last_call}',jsonb_build_object('day',today,'used',false,'enabled',false));
  END IF;
  RETURN result;
END
$function$;
REVOKE ALL ON FUNCTION public.yt_freeflow_work_board() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.yt_freeflow_work_board() TO authenticated;
