begin;
CREATE OR REPLACE FUNCTION private.yt_pos_order_minimum(p_order uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE n int;v numeric;needed int;spend numeric;holds int;v_hold public.yt_pos_reward_holds%rowtype;
 q_units int;q_gross numeric;qualifying_ok boolean:=true;all_discount numeric:=0;
BEGIN
 IF NOT private.yt_pos_work_staff() THEN RAISE EXCEPTION 'staff_only';END IF;
 SELECT count(*),greatest(0,coalesce(max(min_paid_drinks),0)),coalesce(max(min_spend_rm),0)
 INTO holds,needed,spend FROM public.yt_pos_reward_holds WHERE order_id=p_order AND state IN('reserved','ready');
 SELECT count(*) FILTER(WHERE i.is_drink_at_order AND i.unit_price_rm-coalesce(rh.discount_rm,0)>0),
  coalesce(sum(greatest(0,i.unit_price_rm-coalesce(rh.discount_rm,0))),0)
 INTO n,v FROM public.yt_member_order_items i JOIN public.yt_pos_item_units u ON u.order_item_id=i.id
 LEFT JOIN public.yt_pos_reward_holds rh ON rh.order_item_id=i.id AND rh.unit_number=u.unit_number AND rh.state='ready'
 WHERE i.order_id=p_order;
 FOR v_hold IN SELECT h.* FROM public.yt_pos_reward_holds h WHERE h.order_id=p_order AND h.state IN('reserved','ready') LOOP
  IF v_hold.min_qualifying_units>0 THEN
   SELECT qualifying_units,qualifying_gross INTO q_units,q_gross FROM private.yt_pos_order_scope_quote(p_order,v_hold.rule_mode,v_hold.scope_product_id,v_hold.scope_series_id);
   IF q_units<v_hold.min_qualifying_units THEN qualifying_ok:=false;END IF;
  END IF;
  IF v_hold.discount_scope='all_eligible' AND v_hold.state='ready' THEN all_discount:=all_discount+v_hold.discount_rm;END IF;
 END LOOP;
 v:=greatest(0,v-all_discount);
 RETURN jsonb_build_object('minimum_met',holds=0 OR (n>=needed AND v>=spend AND qualifying_ok),'paid_drinks',n,'net_purchase_rm',v,'qualifying_met',qualifying_ok);
END;$function$;
notify pgrst,'reload schema';
commit;