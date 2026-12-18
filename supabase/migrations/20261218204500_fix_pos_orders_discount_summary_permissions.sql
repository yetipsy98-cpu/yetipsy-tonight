begin;
CREATE OR REPLACE FUNCTION public.yt_pos_orders(p_scope text DEFAULT 'active'::text,p_limit integer DEFAULT 60)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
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