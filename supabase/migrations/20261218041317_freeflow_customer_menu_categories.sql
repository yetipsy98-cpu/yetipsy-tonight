-- Expose the existing product category in the customer-facing FreeFlow menu.
-- Keep the order, stock, queue and payment paths in the existing core untouched.
CREATE OR REPLACE FUNCTION private.yt_freeflow_core(
  p_actor uuid,
  p_guest boolean,
  p_action text,
  p_data jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  result jsonb;
  sessions jsonb;
BEGIN
  result := private.yt_freeflow_core_before_feedback(p_actor, p_guest, p_action, p_data);

  IF p_action = 'mine' AND jsonb_typeof(result) = 'array' THEN
    SELECT coalesce(jsonb_agg(
      s.value || jsonb_build_object(
        'products', coalesce((
          SELECT jsonb_agg(
            product.value || jsonb_build_object(
              'category', coalesce(nullif(btrim(p.category), ''), '未分类')
            ) ORDER BY product.ordinality
          )
          FROM jsonb_array_elements(coalesce(s.value->'products', '[]'::jsonb))
            WITH ORDINALITY AS product(value, ordinality)
          LEFT JOIN public.yt_shop_products p
            ON p.id = nullif(product.value->>'id', '')::uuid
        ), '[]'::jsonb)
      ) ORDER BY s.ordinality
    ), '[]'::jsonb)
    INTO sessions
    FROM jsonb_array_elements(result) WITH ORDINALITY AS s(value, ordinality);

    result := sessions;
  END IF;

  RETURN result;
END
$function$;
