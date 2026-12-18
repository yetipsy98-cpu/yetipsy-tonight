begin;
CREATE OR REPLACE FUNCTION private.yt_pos_refresh_scope_discount(p_order uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_hold record;v_units integer;v_gross numeric;v_discount numeric;v_paid text;
BEGIN
 SELECT payment_status INTO v_paid FROM public.yt_member_orders WHERE id=p_order AND source='future_pos' FOR UPDATE;
 IF NOT FOUND OR v_paid<>'unpaid' THEN RETURN;END IF;
 FOR v_hold IN
  SELECT id,rule_mode,discount_type,discount_value,min_qualifying_units,scope_product_id,scope_series_id
  FROM public.yt_pos_reward_holds
  WHERE order_id=p_order AND state='ready' AND discount_scope='all_eligible'
  FOR UPDATE
 LOOP
  SELECT qualifying_units,qualifying_gross INTO v_units,v_gross
  FROM private.yt_pos_order_scope_quote(p_order,v_hold.rule_mode,v_hold.scope_product_id,v_hold.scope_series_id);
  v_discount:=CASE WHEN v_units>=v_hold.min_qualifying_units AND v_gross>0
    THEN private.yt_pos_scope_discount(v_hold.discount_type,v_hold.discount_value,v_gross)
    ELSE 0 END;
  UPDATE public.yt_pos_reward_holds SET discount_rm=v_discount,updated_at=clock_timestamp() WHERE id=v_hold.id;
 END LOOP;
END;$function$;
REVOKE ALL ON FUNCTION private.yt_pos_refresh_scope_discount(uuid) FROM public,anon,authenticated;

CREATE OR REPLACE FUNCTION private.yt_pos_scope_discount_refresh_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_order uuid;
BEGIN
 v_order:=CASE WHEN TG_OP='DELETE' THEN OLD.order_id ELSE NEW.order_id END;
 PERFORM private.yt_pos_refresh_scope_discount(v_order);
 RETURN NULL;
END;$function$;
REVOKE ALL ON FUNCTION private.yt_pos_scope_discount_refresh_trigger() FROM public,anon,authenticated;
DROP TRIGGER IF EXISTS yt_pos_scope_discount_refresh ON public.yt_member_order_items;
CREATE TRIGGER yt_pos_scope_discount_refresh
AFTER INSERT OR UPDATE OF quantity,unit_price_rm,series_id_at_order OR DELETE
ON public.yt_member_order_items
FOR EACH ROW EXECUTE FUNCTION private.yt_pos_scope_discount_refresh_trigger();

DO $block$
DECLARE v_order uuid;
BEGIN
 FOR v_order IN SELECT DISTINCT order_id FROM public.yt_pos_reward_holds WHERE state='ready' AND discount_scope='all_eligible' LOOP
  PERFORM private.yt_pos_refresh_scope_discount(v_order);
 END LOOP;
END;$block$;

CREATE OR REPLACE FUNCTION public.yt_pos_orders(p_scope text DEFAULT 'active'::text,p_limit integer DEFAULT 60)
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
 SELECT coalesce(jsonb_agg(x.value||jsonb_build_object(
   'payable_rm',CASE WHEN x.value->>'payment_status'='unpaid' THEN greatest(0,
    coalesce((x.value->>'amount_rm')::numeric,0)
    -coalesce((SELECT sum(h.discount_rm) FROM public.yt_pos_reward_holds h
      WHERE h.order_id=(x.value->>'id')::uuid AND h.state='ready' AND h.expires_at>clock_timestamp()),0)
    -coalesce((SELECT sum(CASE WHEN c.kind='R0' THEN 5 ELSE 0 END) FROM public.yt_moon_guest_codes c
      WHERE c.reserved_order_id=(x.value->>'id')::uuid AND c.status='reserved'
       AND c.valid_until>=(clock_timestamp() AT TIME ZONE 'Asia/Kuala_Lumpur')::date),0)
    -private.yt_pos_reservation_discount((x.value->>'id')::uuid))
    ELSE coalesce((x.value->>'amount_rm')::numeric,0) END
  ) ORDER BY x.ordinal),'[]'::jsonb)
 FROM jsonb_array_elements(private.yt_pos_orders(p_scope,p_limit)) WITH ORDINALITY AS x(value,ordinal)
$function$;
notify pgrst,'reload schema';
commit;