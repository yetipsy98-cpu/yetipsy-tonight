-- Replace user-facing series bindings with product-category benefit bindings.
-- The historical backup is exported separately before this migration.
ALTER TABLE public.yt_pos_reward_rules
  ADD COLUMN IF NOT EXISTS category_pending boolean NOT NULL DEFAULT false;

-- Order item category snapshots must survive when legacy series IDs are retired.
ALTER TABLE public.yt_member_order_items
  DROP CONSTRAINT IF EXISTS yt_member_order_items_series_id_at_order_fkey;

-- Series-bound GamePass discounts are intentionally left unbound until Owner
-- chooses the replacement category. Existing wallet rows remain untouched.
UPDATE public.yt_pos_reward_rules
SET mode='disabled', product_id=NULL, series_id=NULL, category_pending=true,
    updated_at=clock_timestamp()
WHERE mode='series' OR series_id IS NOT NULL;

-- Keep the old table/API shape temporarily for RPC compatibility, but replace
-- every legacy series row with one pending benefit configuration per real
-- drink category. The original rows are present in the pre-change backup.
UPDATE public.yt_shop_products SET series_id=NULL WHERE series_id IS NOT NULL;
DELETE FROM public.yt_pos_series;

INSERT INTO public.yt_pos_series(name,benefit_mode,game_plays,point_percent,can_split,active)
SELECT DISTINCT btrim(p.category),'pending',1,NULL::numeric,true,true
FROM public.yt_shop_products p
WHERE p.is_drink AND nullif(btrim(p.category),'') IS NOT NULL
;

-- Product menu categories remain unchanged. Their category benefit profile is
-- now selected automatically by the existing product category value.
UPDATE public.yt_shop_products p
SET series_id=c.id
FROM public.yt_pos_series c
WHERE p.is_drink AND btrim(p.category)=c.name;

-- Preserve category attribution on historical sales for existing products.
-- The immutable snapshot trigger is paused only for this verified one-time migration.
ALTER TABLE public.yt_member_order_items DISABLE TRIGGER yt_pos_snap_series;
UPDATE public.yt_member_order_items i
SET series_id_at_order=c.id
FROM public.yt_shop_products p
JOIN public.yt_pos_series c ON c.name=btrim(p.category)
WHERE i.product_id=p.id AND p.is_drink;
ALTER TABLE public.yt_member_order_items ENABLE TRIGGER yt_pos_snap_series;

-- Keep the existing RPC contract while turning its product binding into a
-- category lookup. A newly introduced drink category gets a safe pending rule.
CREATE OR REPLACE FUNCTION private.yt_pos_owner_product_v2(
 p_id uuid,p_name text,p_category text,p_price numeric,p_active boolean,p_sort integer,p_series uuid
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE v_product uuid;v_category_id uuid;v_is_drink boolean;
BEGIN
 IF NOT private.yt_has_role('owner') OR NOT private.yt_pos_work_staff() THEN RAISE EXCEPTION 'owner_only';END IF;
 v_product:=private.yt_pos_owner_product(p_id,p_name,p_category,p_price,p_active,p_sort);
 SELECT is_drink INTO v_is_drink FROM public.yt_shop_products WHERE id=v_product;
 IF v_is_drink AND nullif(btrim(p_category),'') IS NOT NULL THEN
  INSERT INTO public.yt_pos_series(name,benefit_mode,game_plays,point_percent,can_split,active)
  VALUES(btrim(p_category),'pending',1,NULL::numeric,true,true)
  ON CONFLICT(name) DO NOTHING;
  SELECT id INTO v_category_id FROM public.yt_pos_series WHERE name=btrim(p_category);
 END IF;
 UPDATE public.yt_shop_products SET series_id=v_category_id WHERE id=v_product;
 RETURN v_product;
END;
$$;

-- Category benefit settings can only update categories present on drink
-- products. This disables creation of free-form series records through the old
-- RPC while keeping the existing client call shape stable.
CREATE OR REPLACE FUNCTION private.yt_pos_owner_series(
 p_id uuid,p_name text,p_mode text,p_plays integer,p_point_percent numeric,p_split boolean,p_active boolean
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $$
DECLARE v uuid;
BEGIN
 IF NOT private.yt_has_role('owner') OR NOT private.yt_pos_work_staff() THEN RAISE EXCEPTION 'owner_only';END IF;
 IF p_id IS NULL OR length(btrim(coalesce(p_name,''))) NOT BETWEEN 2 AND 80
  OR p_split IS NULL OR p_active IS NULL OR p_mode NOT IN('pending','games','choose','none')
  OR p_plays IS NULL OR p_plays NOT BETWEEN 0 AND 1
  OR p_point_percent IS NOT NULL AND p_point_percent NOT BETWEEN 0 AND 30
  OR NOT EXISTS(SELECT 1 FROM public.yt_pos_series WHERE id=p_id AND name=btrim(p_name))
  OR NOT EXISTS(SELECT 1 FROM public.yt_shop_products WHERE is_drink AND btrim(category)=btrim(p_name))
 THEN RAISE EXCEPTION 'invalid_category_rule';END IF;
 IF p_active AND p_mode IN('games','choose') AND p_plays<>1 THEN RAISE EXCEPTION 'category_needs_one_game';END IF;
 UPDATE public.yt_pos_series SET benefit_mode=p_mode,game_plays=p_plays,
  point_percent=p_point_percent,can_split=p_split,active=p_active,updated_at=clock_timestamp()
 WHERE id=p_id RETURNING id INTO v;
 IF v IS NULL THEN RAISE EXCEPTION 'category_not_found';END IF;
 INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 VALUES(auth.uid(),'pos.category_benefit_saved','pos_category',v,
  jsonb_build_object('mode',p_mode,'game_plays',p_plays,'active',p_active));
 RETURN v;
END;
$$;

-- Include the migration state in the Owner reward list.
CREATE OR REPLACE FUNCTION private.yt_pos_owner_reward_rules()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=''
AS $$
BEGIN
 IF NOT private.yt_has_role('owner') OR NOT private.yt_pos_work_staff() THEN
  RAISE EXCEPTION 'owner_only';
 END IF;
 RETURN coalesce((
  SELECT jsonb_agg(jsonb_build_object(
   'reward_id',r.id,'reward_name',r.name,'active',r.active,
   'description',r.description,'category',r.category,'validity_days',r.validity_days,
   'next_day_only',r.next_day_only,'redeem_start_at',r.redeem_start_at,
   'redeem_end_at',r.redeem_end_at,'daily_start_local',r.daily_start_local,
   'daily_end_local',r.daily_end_local,
   'mode',coalesce(rule.mode,'legacy'),'product_id',rule.product_id,
   'series_id',rule.series_id,'category_pending',coalesce(rule.category_pending,false),
   'discount_type',coalesce(rule.discount_type,'free'),
   'discount_value',coalesce(rule.discount_value,0),
   'min_paid_drinks',coalesce(rule.min_paid_drinks,1),
   'min_spend_rm',coalesce(rule.min_spend_rm,0),'configured',rule.reward_id is not null,
   'updated_at',rule.updated_at
  ) ORDER BY r.name,r.id)
  FROM public.rewards r
  LEFT JOIN public.yt_pos_reward_rules rule ON rule.reward_id=r.id
 ),'[]'::jsonb);
END;
$$;

CREATE OR REPLACE FUNCTION private.yt_pos_category_pending_clear()
RETURNS trigger LANGUAGE plpgsql SET search_path=''
AS $$
BEGIN
 IF NEW.mode IN ('product','series','any_drink','legacy') THEN
  NEW.category_pending:=false;
 END IF;
 RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS yt_pos_reward_category_pending_clear ON public.yt_pos_reward_rules;
CREATE TRIGGER yt_pos_reward_category_pending_clear
BEFORE INSERT OR UPDATE ON public.yt_pos_reward_rules
FOR EACH ROW EXECUTE FUNCTION private.yt_pos_category_pending_clear();

NOTIFY pgrst,'reload schema';
