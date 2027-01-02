-- Include expired active groups for Cashier Last Call selection.
CREATE OR REPLACE FUNCTION private.yt_freeflow_work_board()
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
        OR (cashier AND s.business_day=today AND (s.status='active' OR greatest(0,coalesce(o.amount_rm,0)-coalesce(private.yt_pos_received(o.id),0))>0)))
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
