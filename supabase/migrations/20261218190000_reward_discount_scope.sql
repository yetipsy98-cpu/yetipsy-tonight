begin;
alter table public.yt_pos_reward_rules
 add column if not exists discount_scope text not null default 'single_unit',
 add column if not exists min_qualifying_units integer not null default 0;
alter table public.yt_pos_preorder_holds
 add column if not exists discount_scope text not null default 'single_unit',
 add column if not exists min_qualifying_units integer not null default 0,
 add column if not exists scope_product_id uuid,
 add column if not exists scope_series_id uuid;
alter table public.yt_pos_reward_holds
 add column if not exists discount_scope text not null default 'single_unit',
 add column if not exists min_qualifying_units integer not null default 0,
 add column if not exists scope_product_id uuid,
 add column if not exists scope_series_id uuid;
alter table public.yt_pos_reward_rules drop constraint if exists yt_pos_reward_rules_discount_scope_check;
alter table public.yt_pos_reward_rules add constraint yt_pos_reward_rules_discount_scope_check check(discount_scope in('single_unit','all_eligible'));
alter table public.yt_pos_reward_rules drop constraint if exists yt_pos_reward_rules_min_qualifying_units_check;
alter table public.yt_pos_reward_rules add constraint yt_pos_reward_rules_min_qualifying_units_check check(min_qualifying_units between 0 and 80);
alter table public.yt_pos_preorder_holds drop constraint if exists yt_pos_preorder_holds_discount_scope_check;
alter table public.yt_pos_preorder_holds add constraint yt_pos_preorder_holds_discount_scope_check check(discount_scope in('single_unit','all_eligible'));
alter table public.yt_pos_preorder_holds drop constraint if exists yt_pos_preorder_holds_min_qualifying_units_check;
alter table public.yt_pos_preorder_holds add constraint yt_pos_preorder_holds_min_qualifying_units_check check(min_qualifying_units between 0 and 80);
alter table public.yt_pos_preorder_holds drop constraint if exists yt_pos_preorder_holds_check;
alter table public.yt_pos_preorder_holds add constraint yt_pos_preorder_holds_chosen_scope_check check(state<>'chosen' or chosen_product_id is not null or (discount_scope='all_eligible' and discount_type<>'free'));
alter table public.yt_pos_reward_holds drop constraint if exists yt_pos_reward_holds_discount_scope_check;
alter table public.yt_pos_reward_holds add constraint yt_pos_reward_holds_discount_scope_check check(discount_scope in('single_unit','all_eligible'));
alter table public.yt_pos_reward_holds drop constraint if exists yt_pos_reward_holds_min_qualifying_units_check;
alter table public.yt_pos_reward_holds add constraint yt_pos_reward_holds_min_qualifying_units_check check(min_qualifying_units between 0 and 80);
alter table public.yt_pos_reward_holds drop constraint if exists yt_pos_reward_holds_check1;
alter table public.yt_pos_reward_holds add constraint yt_pos_reward_holds_ready_scope_check check(state<>'ready' or order_item_id is not null or discount_scope='all_eligible');

create or replace function private.yt_pos_cart_scope_quote(p_cart jsonb,p_mode text,p_product uuid,p_series uuid)
returns table(qualifying_units integer,qualifying_gross numeric)
language sql stable security definer set search_path to '' as $f$
 select coalesce(sum((e.value->>'quantity')::int),0)::int,
        coalesce(sum(p.price_rm*(e.value->>'quantity')::int),0)::numeric
 from jsonb_array_elements(coalesce(p_cart,'[]'::jsonb)) e(value)
 join public.yt_shop_products p on p.id=(e.value->>'product_id')::uuid and p.active
 where (p_mode='product' and p.id=p_product)
    or (p_mode='series' and p.series_id=p_series)
    or (p_mode='any_drink' and p.is_drink);
$f$;
revoke all on function private.yt_pos_cart_scope_quote(jsonb,text,uuid,uuid) from public,anon,authenticated;

create or replace function private.yt_pos_order_scope_quote(p_order uuid,p_mode text,p_product uuid,p_series uuid)
returns table(qualifying_units integer,qualifying_gross numeric)
language sql stable security definer set search_path to '' as $f$
 select coalesce(sum(i.quantity),0)::int,coalesce(sum(i.quantity*i.unit_price_rm),0)::numeric
 from public.yt_member_order_items i
 where i.order_id=p_order and i.quantity>0
   and ((p_mode='product' and i.product_id=p_product)
     or (p_mode='series' and i.series_id_at_order=p_series)
     or (p_mode='any_drink' and i.is_drink_at_order));
$f$;
revoke all on function private.yt_pos_order_scope_quote(uuid,text,uuid,uuid) from public,anon,authenticated;

create or replace function private.yt_pos_scope_discount(p_type text,p_value numeric,p_gross numeric)
returns numeric language sql immutable set search_path to '' as $f$
 select case p_type when 'fixed' then least(greatest(coalesce(p_gross,0),0),coalesce(p_value,0))
                    when 'percent' then round(greatest(coalesce(p_gross,0),0)*coalesce(p_value,0)/100,2)
                    else 0 end;
$f$;
revoke all on function private.yt_pos_scope_discount(text,numeric,numeric) from public,anon,authenticated;

create or replace function private.yt_pos_owner_reward_scope_save(p_reward uuid,p_scope text,p_min_qualifying integer)
returns boolean language plpgsql security definer set search_path to '' as $f$
declare r public.yt_pos_reward_rules%rowtype;
begin
 if auth.uid() is null or not private.yt_has_role('owner') or not private.yt_pos_work_staff() then raise exception 'owner_only';end if;
 if p_reward is null or p_scope not in('single_unit','all_eligible') or p_min_qualifying is null or p_min_qualifying not between 0 and 80 then raise exception 'invalid_reward_scope';end if;
 select * into r from public.yt_pos_reward_rules where reward_id=p_reward for update;
 if not found then raise exception 'reward_not_mapped';end if;
 if p_scope='all_eligible' and (r.discount_type='free' or r.mode not in('product','series','any_drink')) then raise exception 'invalid_reward_scope';end if;
 update public.yt_pos_reward_rules set discount_scope=p_scope,min_qualifying_units=p_min_qualifying,updated_by=auth.uid(),updated_at=clock_timestamp() where reward_id=p_reward;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'pos.reward_scope_saved','reward',p_reward,jsonb_build_object('discount_scope',p_scope,'min_qualifying_units',p_min_qualifying));
 return true;
end;$f$;
revoke all on function private.yt_pos_owner_reward_scope_save(uuid,text,integer) from public,anon,authenticated;

create or replace function public.yt_pos_owner_reward_scope_save(p_reward uuid,p_scope text,p_min_qualifying integer)
returns boolean language sql security definer set search_path to '' as $f$
 select private.yt_pos_owner_reward_scope_save(p_reward,p_scope,p_min_qualifying);
$f$;
revoke all on function public.yt_pos_owner_reward_scope_save(uuid,text,integer) from public,anon;
grant execute on function public.yt_pos_owner_reward_scope_save(uuid,text,integer) to authenticated;

CREATE OR REPLACE FUNCTION private.yt_pos_owner_reward_rules()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
   'discount_scope',coalesce(rule.discount_scope,'single_unit'),
   'min_qualifying_units',coalesce(rule.min_qualifying_units,0),
   'min_paid_drinks',coalesce(rule.min_paid_drinks,1),
   'min_spend_rm',coalesce(rule.min_spend_rm,0),'configured',rule.reward_id is not null,
   'updated_at',rule.updated_at
  ) ORDER BY r.name,r.id)
  FROM public.rewards r
  LEFT JOIN public.yt_pos_reward_rules rule ON rule.reward_id=r.id
 ),'[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION private.yt_pos_preorder_scan_by_hash(p_draft uuid, p_hash text, p_request uuid, p_cart jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE actor uuid:=auth.uid(); tok public.redeem_tokens%rowtype;w public.user_rewards%rowtype;
m public.yt_pos_reward_rules%rowtype;h public.yt_pos_preorder_holds%rowtype;
v_gross numeric;v_drinks int;v_count int;v_options jsonb;v_until timestamptz;v_qualifying int;v_qualifying_gross numeric;
BEGIN
 IF NOT private.yt_pos_work_staff() THEN RAISE EXCEPTION 'staff_only';END IF;
 IF p_draft IS NULL OR p_hash IS NULL OR p_request IS NULL THEN RAISE EXCEPTION 'invalid_request';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('yt-pos-draft:'||actor::text||':'||p_draft::text,0));
 IF EXISTS(SELECT 1 FROM private.yt_pos_draft_submissions WHERE operator_id=actor AND draft_id=p_draft) THEN RAISE EXCEPTION 'draft_already_submitted';END IF;
 IF (SELECT count(*) FROM public.yt_pos_preorder_holds WHERE operator_id=actor AND draft_id=p_draft AND state IN('pending','chosen'))>=20 THEN RAISE EXCEPTION 'too_many_cart_rewards';END IF;
 SELECT gross_rm,paid_drinks,valid_units INTO v_gross,v_drinks,v_count FROM private.yt_pos_draft_price(p_cart);
 
 SELECT * INTO tok FROM public.redeem_tokens
 WHERE token_hash=p_hash FOR UPDATE;
 IF NOT FOUND OR tok.consumed_at IS NOT NULL OR tok.expires_at<=clock_timestamp()
 THEN RAISE EXCEPTION 'token_invalid_rescan_wallet';END IF;
 SELECT * INTO w FROM public.user_rewards WHERE id=tok.user_reward_id FOR UPDATE;
 IF NOT FOUND OR w.status<>'available' OR w.redeem_after>clock_timestamp()
 OR w.expires_at<=clock_timestamp() OR NOT private.yt_redeem_hours(w.reward_id)
 THEN RAISE EXCEPTION 'reward_unavailable';END IF;
 PERFORM private.yt_pos_assert_reward_bound(w.reward_id);
 SELECT * INTO m FROM public.yt_pos_reward_rules WHERE reward_id=w.reward_id;
 IF NOT FOUND OR m.mode NOT IN('product','series','any_drink')
 THEN RAISE EXCEPTION 'reward_pos_binding_required';END IF;
 IF m.mode='any_drink' AND m.discount_type='free' THEN RAISE EXCEPTION 'any_drink_discount_only';END IF;
 IF v_drinks<m.min_paid_drinks OR v_gross<m.min_spend_rm THEN RAISE EXCEPTION 'minimum_purchase_not_met';END IF;
 SELECT qualifying_units,qualifying_gross INTO v_qualifying,v_qualifying_gross
 FROM private.yt_pos_cart_scope_quote(p_cart,m.mode,m.product_id,m.series_id);
 IF v_qualifying<m.min_qualifying_units THEN RAISE EXCEPTION 'minimum_purchase_not_met';END IF;
 IF EXISTS(SELECT 1 FROM public.yt_pos_reward_holds x WHERE x.user_reward_id=w.id
 AND x.state IN('reserved','ready'))
 THEN RAISE EXCEPTION 'reward_reserved_by_another_order';END IF;
 SELECT * INTO h FROM public.yt_pos_preorder_holds
 WHERE user_reward_id=w.id AND operator_id=actor AND draft_id=p_draft AND state IN('pending','chosen') FOR UPDATE;
 IF FOUND THEN
  IF h.expires_at>clock_timestamp() AND (h.operator_id<>actor OR h.draft_id<>p_draft)
  THEN RAISE EXCEPTION 'reward_reserved_by_other_cart';END IF;
  IF h.expires_at<=clock_timestamp() THEN
   UPDATE public.yt_pos_preorder_holds SET state='expired',updated_at=clock_timestamp() WHERE id=h.id;
  ELSE
   RETURN jsonb_build_object('id',h.id,'reward_name',(SELECT name FROM public.rewards WHERE id=w.reward_id),
    'mode',h.rule_mode,'discount_type',h.discount_type,'discount_value',h.discount_value,
    'state',h.state,'discount_scope',h.discount_scope,'min_qualifying_units',h.min_qualifying_units,'expires_at',h.expires_at,'idempotent',true,'products',coalesce((SELECT jsonb_agg(jsonb_build_object('product_id',p.id,'name',p.title,'price_rm',p.price_rm)) FROM public.yt_shop_products p WHERE p.active AND ((m.mode='product' AND p.id=m.product_id) OR (m.mode='series' AND p.series_id=m.series_id) OR (m.mode='any_drink' AND p.is_drink))),'[]'::jsonb));
  END IF;
 END IF;
 v_until:=least(w.expires_at,clock_timestamp()+interval '120 minutes');
 INSERT INTO public.yt_pos_preorder_holds(
 draft_id,operator_id,user_reward_id,reward_id,request_id,rule_mode,
 discount_type,discount_value,min_paid_drinks,min_spend_rm,discount_scope,min_qualifying_units,scope_product_id,scope_series_id,expires_at)
 VALUES(p_draft,actor,w.id,w.reward_id,p_request,m.mode,m.discount_type,m.discount_value,
 m.min_paid_drinks,m.min_spend_rm,m.discount_scope,m.min_qualifying_units,m.product_id,m.series_id,v_until) RETURNING * INTO h;
 SELECT coalesce(jsonb_agg(jsonb_build_object('product_id',p.id,'name',p.title,'price_rm',p.price_rm)
 ORDER BY p.title),'[]'::jsonb) INTO v_options
 FROM public.yt_shop_products p WHERE p.active
 AND ((m.mode='product' AND p.id=m.product_id)
 OR (m.mode='series' AND p.series_id=m.series_id)
 OR (m.mode='any_drink' AND p.is_drink));
 RETURN jsonb_build_object('id',h.id,'reward_name',(SELECT name FROM public.rewards WHERE id=w.reward_id),
 'mode',h.rule_mode,'discount_type',h.discount_type,'discount_value',h.discount_value,
 'min_paid_drinks',h.min_paid_drinks,'min_spend_rm',h.min_spend_rm,'discount_scope',h.discount_scope,'min_qualifying_units',h.min_qualifying_units,
 'state',h.state,'expires_at',h.expires_at,'products',v_options,'idempotent',false);
END;$function$;

CREATE OR REPLACE FUNCTION private.yt_pos_preorder_choose(p_hold uuid,p_product uuid,p_unit integer,p_cart jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE h public.yt_pos_preorder_holds%rowtype;m public.yt_pos_reward_rules%rowtype;
 price numeric;drink boolean;qty int;d numeric;v_gross numeric;v_drinks int;v_cnt int;
 eligible_units int;eligible_gross numeric;
BEGIN
 IF NOT private.yt_pos_work_staff() THEN RAISE EXCEPTION 'staff_only';END IF;
 IF p_hold IS NULL THEN RAISE EXCEPTION 'invalid_request';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('yt-pos-draft:'||auth.uid()::text||':'||(SELECT draft_id::text FROM public.yt_pos_preorder_holds WHERE id=p_hold),0));
 SELECT * INTO h FROM public.yt_pos_preorder_holds WHERE id=p_hold FOR UPDATE;
 IF NOT FOUND OR h.operator_id<>auth.uid() THEN RAISE EXCEPTION 'hold_not_found';END IF;
 IF h.state='chosen' AND h.expires_at>clock_timestamp() THEN
  RETURN jsonb_build_object('ok',true,'idempotent',true,'discount_rm',h.discount_rm,'id',h.id,'discount_scope',h.discount_scope,'state',h.state);
 END IF;
 IF h.state<>'pending' OR h.expires_at<=clock_timestamp() THEN RAISE EXCEPTION 'hold_expired_rescan';END IF;
 SELECT * INTO m FROM public.yt_pos_reward_rules WHERE reward_id=h.reward_id;
 IF NOT FOUND OR m.mode<>h.rule_mode OR m.discount_type<>h.discount_type OR m.discount_value<>h.discount_value
   OR m.discount_scope<>h.discount_scope OR m.min_qualifying_units<>h.min_qualifying_units
   OR m.min_paid_drinks<>h.min_paid_drinks OR m.min_spend_rm<>h.min_spend_rm
 THEN RAISE EXCEPTION 'reward_binding_changed_rescan';END IF;
 SELECT gross_rm,paid_drinks,valid_units INTO v_gross,v_drinks,v_cnt FROM private.yt_pos_draft_price(p_cart);
 IF v_drinks<h.min_paid_drinks OR v_gross<h.min_spend_rm THEN RAISE EXCEPTION 'minimum_purchase_not_met';END IF;
 IF h.discount_scope='all_eligible' THEN
  IF h.discount_type='free' OR p_product IS NOT NULL OR p_unit IS NOT NULL THEN RAISE EXCEPTION 'invalid_request';END IF;
  SELECT qualifying_units,qualifying_gross INTO eligible_units,eligible_gross
   FROM private.yt_pos_cart_scope_quote(p_cart,h.rule_mode,h.scope_product_id,h.scope_series_id);
  IF eligible_units<h.min_qualifying_units OR eligible_gross<=0 THEN RAISE EXCEPTION 'minimum_purchase_not_met';END IF;
  d:=private.yt_pos_scope_discount(h.discount_type,h.discount_value,eligible_gross);
  IF d<=0 THEN RAISE EXCEPTION 'invalid_discount';END IF;
  IF EXISTS(SELECT 1 FROM public.yt_pos_preorder_holds x WHERE x.operator_id=h.operator_id AND x.draft_id=h.draft_id
    AND x.id<>h.id AND x.state='chosen' AND x.discount_type<>'free') THEN RAISE EXCEPTION 'paid_cart_item_already_discounted';END IF;
  UPDATE public.yt_pos_preorder_holds SET state='chosen',chosen_product_id=NULL,chosen_unit=NULL,discount_rm=d,updated_at=clock_timestamp() WHERE id=h.id;
  RETURN jsonb_build_object('ok',true,'id',h.id,'discount_rm',d,'discount_scope',h.discount_scope,'qualifying_units',eligible_units,'state','chosen');
 END IF;
 IF p_product IS NULL THEN RAISE EXCEPTION 'invalid_request';END IF;
 SELECT p.price_rm,p.is_drink INTO price,drink FROM public.yt_shop_products p WHERE p.id=p_product AND p.active;
 IF NOT FOUND OR price<=0 THEN RAISE EXCEPTION 'product_unavailable';END IF;
 IF NOT ((m.mode='product' AND m.product_id=p_product)
    OR (m.mode='series' AND EXISTS(SELECT 1 FROM public.yt_shop_products p WHERE p.id=p_product AND p.series_id=m.series_id))
    OR (m.mode='any_drink' AND drink)) THEN RAISE EXCEPTION 'reward_product_mismatch';END IF;
 IF h.discount_type='free' THEN
  IF p_unit IS NOT NULL THEN RAISE EXCEPTION 'invalid_free_unit';END IF;
  d:=price;
 ELSE
  IF p_unit IS NULL OR p_unit<1 THEN RAISE EXCEPTION 'choose_paid_cart_item';END IF;
  SELECT sum((e->>'quantity')::int) INTO qty FROM jsonb_array_elements(p_cart) e WHERE e->>'product_id'=p_product::text;
  IF qty IS NULL OR p_unit>qty THEN RAISE EXCEPTION 'paid_cart_item_missing';END IF;
  d:=CASE h.discount_type WHEN 'fixed' THEN least(price,h.discount_value) WHEN 'percent' THEN round(price*h.discount_value/100,2) ELSE 0 END;
  IF d<=0 THEN RAISE EXCEPTION 'invalid_discount';END IF;
  IF EXISTS(SELECT 1 FROM public.yt_pos_preorder_holds x WHERE x.operator_id=h.operator_id AND x.draft_id=h.draft_id
    AND x.state='chosen' AND x.discount_type<>'free' AND x.chosen_product_id=p_product AND x.chosen_unit=p_unit)
  THEN RAISE EXCEPTION 'paid_cart_item_already_discounted';END IF;
 END IF;
 UPDATE public.yt_pos_preorder_holds SET state='chosen',chosen_product_id=p_product,chosen_unit=p_unit,discount_rm=d,updated_at=clock_timestamp() WHERE id=h.id;
 RETURN jsonb_build_object('ok',true,'id',h.id,'discount_rm',d,'discount_scope',h.discount_scope,'free_item',h.discount_type='free','state','chosen');
END;$function$;;

CREATE OR REPLACE FUNCTION private.yt_pos_preorder_summary(p_draft uuid,p_cart jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE g numeric;paid int;units int;d numeric:=0;free_amt numeric:=0;holds jsonb:='[]';unresolved int:=0;
 h public.yt_pos_preorder_holds%rowtype;p public.yt_shop_products%rowtype;qty int;net_drinks int:=0;net_spend numeric:=0;line jsonb;u int;cut numeric;v_valid boolean;mins int:=0;spend numeric:=0;
 q_units int;q_gross numeric;hold_discount numeric;all_discount numeric:=0;
BEGIN
 IF NOT private.yt_pos_work_staff() THEN RAISE EXCEPTION 'staff_only';END IF;
 SELECT gross_rm,paid_drinks,valid_units INTO g,paid,units FROM private.yt_pos_draft_price(p_cart);
 FOR h IN SELECT * FROM public.yt_pos_preorder_holds WHERE operator_id=auth.uid() AND draft_id=p_draft AND state IN('pending','chosen') ORDER BY created_at LOOP
  SELECT * INTO p FROM public.yt_shop_products WHERE id=h.chosen_product_id;
  SELECT coalesce(sum((e->>'quantity')::int),0)::int INTO qty FROM jsonb_array_elements(p_cart) e WHERE e->>'product_id'=h.chosen_product_id::text;
  IF h.discount_scope='all_eligible' THEN
   SELECT qualifying_units,qualifying_gross INTO q_units,q_gross FROM private.yt_pos_cart_scope_quote(p_cart,h.rule_mode,h.scope_product_id,h.scope_series_id);
   hold_discount:=private.yt_pos_scope_discount(h.discount_type,h.discount_value,q_gross);
   v_valid:=h.state='chosen' AND h.expires_at>clock_timestamp() AND q_units>=h.min_qualifying_units AND q_gross>0 AND hold_discount>0;
  ELSE
   hold_discount:=h.discount_rm;
   v_valid:=h.state='chosen' AND h.expires_at>clock_timestamp() AND coalesce(p.active,false)
     AND (h.discount_type='free' OR (h.chosen_unit BETWEEN 1 AND qty));
  END IF;
  IF v_valid THEN
   d:=d+hold_discount;
   IF h.discount_scope='all_eligible' THEN all_discount:=all_discount+hold_discount;END IF;
   IF h.discount_type='free' THEN free_amt:=free_amt+p.price_rm;END IF;
  ELSE unresolved:=unresolved+1;END IF;
  mins:=greatest(mins,h.min_paid_drinks);spend:=greatest(spend,h.min_spend_rm);
  holds:=holds||jsonb_build_array(jsonb_build_object('id',h.id,'state',h.state,'reward_name',(SELECT name FROM public.rewards WHERE id=h.reward_id),
   'discount_rm',CASE WHEN v_valid THEN hold_discount ELSE 0 END,'discount_type',h.discount_type,'discount_scope',h.discount_scope,
   'min_qualifying_units',h.min_qualifying_units,'expires_at',h.expires_at,
   'chosen_product_id',h.chosen_product_id,'chosen_product_name',p.title,'chosen_unit',h.chosen_unit,'valid',v_valid));
 END LOOP;
 FOR line IN SELECT value FROM jsonb_array_elements(p_cart) LOOP
  SELECT * INTO p FROM public.yt_shop_products WHERE id=(line->>'product_id')::uuid;
  FOR u IN 1..(line->>'quantity')::int LOOP
   SELECT coalesce(sum(z.discount_rm),0) INTO cut FROM public.yt_pos_preorder_holds z
    WHERE z.operator_id=auth.uid() AND z.draft_id=p_draft AND z.state='chosen' AND z.expires_at>clock_timestamp()
     AND z.discount_type<>'free' AND z.discount_scope='single_unit' AND z.chosen_product_id=p.id AND z.chosen_unit=u;
   net_spend:=net_spend+greatest(0,p.price_rm-cut);
   IF p.is_drink AND p.price_rm-cut>0 THEN net_drinks:=net_drinks+1;END IF;
  END LOOP;
 END LOOP;
 net_spend:=greatest(0,net_spend-all_discount);
 RETURN jsonb_build_object('gross_rm',g+free_amt,'purchased_gross_rm',g,'paid_drinks',net_drinks,
  'reserved_discount_rm',d,'payable_rm',greatest(0,g+free_amt-d),'unresolved_count',unresolved,'holds',holds,
  'can_submit',unresolved=0 AND (jsonb_array_length(holds)=0 OR (net_drinks>=mins AND net_spend>=spend AND (mins=0 OR net_spend>0))));
END;$function$;;

CREATE OR REPLACE FUNCTION private.yt_pos_preorder_attach(p_draft uuid,p_order uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE o public.yt_member_orders%rowtype;h public.yt_pos_preorder_holds%rowtype;
 w public.user_rewards%rowtype;item public.yt_member_order_items%rowtype;prod public.yt_shop_products%rowtype;
 m public.yt_pos_reward_rules%rowtype;item_id uuid;hold_id uuid;
 subtotal numeric;paid int;tot_discount numeric:=0;added numeric:=0;v_exp timestamptz;n int:=0;
 q_units int;q_gross numeric;v_discount numeric;
BEGIN
 IF NOT private.yt_pos_work_staff() THEN RAISE EXCEPTION 'staff_only';END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended('yt-pos-draft:'||auth.uid()::text||':'||p_draft::text,0));
 SELECT * INTO o FROM public.yt_member_orders WHERE id=p_order AND source='future_pos' FOR UPDATE;
 IF NOT FOUND OR o.created_by<>auth.uid() OR o.payment_status<>'unpaid' OR o.status NOT IN('pending','confirmed') THEN RAISE EXCEPTION 'order_not_available_for_preorder';END IF;
 SELECT count(*) INTO n FROM public.yt_pos_preorder_holds WHERE draft_id=p_draft AND operator_id=auth.uid() AND state='attached' AND attached_order_id=p_order;
 IF n>0 THEN
  IF EXISTS(SELECT 1 FROM public.yt_pos_preorder_holds WHERE draft_id=p_draft AND operator_id=auth.uid() AND state IN('pending','chosen')) THEN RAISE EXCEPTION 'draft_partial_attachment';END IF;
  RETURN jsonb_build_object('attached',n,'idempotent',true);
 END IF;
 IF EXISTS(SELECT 1 FROM public.yt_pos_preorder_holds WHERE draft_id=p_draft AND operator_id=auth.uid() AND state IN('pending','chosen')
   AND (state<>'chosen' OR expires_at<=clock_timestamp())) THEN RAISE EXCEPTION 'preorder_coupon_not_ready_or_expired';END IF;
 SELECT coalesce(sum(i.quantity*i.unit_price_rm),0),coalesce(sum(i.quantity) FILTER (WHERE p.is_drink AND i.unit_price_rm>0),0)::int
 INTO subtotal,paid FROM public.yt_member_order_items i JOIN public.yt_shop_products p ON p.id=i.product_id WHERE i.order_id=p_order;
 FOR h IN SELECT * FROM public.yt_pos_preorder_holds WHERE draft_id=p_draft AND operator_id=auth.uid() AND state='chosen' ORDER BY user_reward_id,id FOR UPDATE LOOP
  PERFORM private.yt_pos_assert_reward_bound(h.reward_id);
  SELECT * INTO w FROM public.user_rewards WHERE id=h.user_reward_id FOR UPDATE;
  IF NOT FOUND OR w.status<>'available' OR w.expires_at<=clock_timestamp() OR w.redeem_after>clock_timestamp() THEN RAISE EXCEPTION 'reward_unavailable';END IF;
  IF paid<h.min_paid_drinks OR subtotal<h.min_spend_rm THEN RAISE EXCEPTION 'minimum_purchase_not_met';END IF;
  IF EXISTS(SELECT 1 FROM public.yt_pos_reward_holds b WHERE b.user_reward_id=w.id AND b.state IN('ready','reserved')) THEN RAISE EXCEPTION 'reward_reserved_by_other_order';END IF;
  SELECT * INTO m FROM public.yt_pos_reward_rules WHERE reward_id=h.reward_id;
  IF NOT FOUND OR m.mode<>h.rule_mode OR m.discount_type<>h.discount_type OR m.discount_value<>h.discount_value
    OR m.discount_scope<>h.discount_scope OR m.min_paid_drinks<>h.min_paid_drinks OR m.min_spend_rm<>h.min_spend_rm
    OR m.min_qualifying_units<>h.min_qualifying_units
    OR m.product_id IS DISTINCT FROM h.scope_product_id OR m.series_id IS DISTINCT FROM h.scope_series_id
  THEN RAISE EXCEPTION 'reward_binding_changed_rescan';END IF;
  item_id:=NULL;v_discount:=h.discount_rm;
  IF h.discount_scope='all_eligible' THEN
   IF h.discount_type='free' THEN RAISE EXCEPTION 'invalid_reward_scope';END IF;
   SELECT qualifying_units,qualifying_gross INTO q_units,q_gross FROM private.yt_pos_order_scope_quote(p_order,h.rule_mode,h.scope_product_id,h.scope_series_id);
   IF q_units<h.min_qualifying_units OR q_gross<=0 THEN RAISE EXCEPTION 'minimum_purchase_not_met';END IF;
   v_discount:=private.yt_pos_scope_discount(h.discount_type,h.discount_value,q_gross);
   IF v_discount<=0 THEN RAISE EXCEPTION 'invalid_discount';END IF;
   IF EXISTS(SELECT 1 FROM public.yt_pos_reward_holds b WHERE b.order_id=p_order AND b.state='ready' AND b.discount_type<>'free') THEN RAISE EXCEPTION 'paid_cart_item_already_discounted';END IF;
   IF EXISTS(SELECT 1 FROM public.yt_member_order_items i JOIN public.yt_pos_item_units u ON u.order_item_id=i.id
     WHERE i.order_id=p_order AND ((h.rule_mode='product' AND i.product_id=h.scope_product_id)
       OR (h.rule_mode='series' AND i.series_id_at_order=h.scope_series_id)
       OR (h.rule_mode='any_drink' AND i.is_drink_at_order))
       AND (u.reward_redemption_id IS NOT NULL OR u.reward_discount_rm>0))
   THEN RAISE EXCEPTION 'paid_cart_item_already_discounted';END IF;
  ELSE
   SELECT * INTO prod FROM public.yt_shop_products WHERE id=h.chosen_product_id AND active;
   IF NOT FOUND OR prod.price_rm<=0 THEN RAISE EXCEPTION 'product_unavailable';END IF;
   IF NOT ((m.mode='product' AND m.product_id=h.chosen_product_id)
      OR (m.mode='series' AND prod.series_id=m.series_id)
      OR (m.mode='any_drink' AND prod.is_drink)) THEN RAISE EXCEPTION 'reward_binding_changed_rescan';END IF;
   IF h.discount_type='free' THEN
    IF h.chosen_unit IS NOT NULL THEN RAISE EXCEPTION 'invalid_free_unit';END IF;
    INSERT INTO public.yt_member_order_items(order_id,product_id,item_name,quantity,unit_price_rm)
    VALUES(p_order,prod.id,prod.title,1,prod.price_rm) RETURNING id INTO item_id;
    INSERT INTO public.yt_pos_item_units(order_item_id,unit_number) VALUES(item_id,1);
    added:=added+prod.price_rm;v_discount:=prod.price_rm;
   ELSE
    SELECT * INTO item FROM public.yt_member_order_items WHERE order_id=p_order AND product_id=prod.id ORDER BY id LIMIT 1;
    IF NOT FOUND OR h.chosen_unit IS NULL OR h.chosen_unit>item.quantity THEN RAISE EXCEPTION 'paid_cart_item_missing';END IF;
    item_id:=item.id;
    IF EXISTS(SELECT 1 FROM public.yt_pos_reward_holds b WHERE b.order_item_id=item_id AND b.unit_number=h.chosen_unit AND b.state='ready') THEN RAISE EXCEPTION 'paid_cart_item_already_discounted';END IF;
    v_discount:=CASE h.discount_type WHEN 'fixed' THEN least(prod.price_rm,h.discount_value) WHEN 'percent' THEN round(prod.price_rm*h.discount_value/100,2) ELSE 0 END;
    IF v_discount<=0 THEN RAISE EXCEPTION 'invalid_discount';END IF;
   END IF;
  END IF;
  v_exp:=w.expires_at;
  INSERT INTO public.yt_pos_reward_holds(order_id,user_reward_id,reward_id,operator_id,request_id,state,rule_mode,discount_type,discount_value,
   discount_rm,order_item_id,unit_number,added_item_id,expires_at,min_paid_drinks,min_spend_rm,discount_scope,min_qualifying_units,scope_product_id,scope_series_id)
  VALUES(p_order,h.user_reward_id,h.reward_id,auth.uid(),h.request_id,'ready',h.rule_mode,h.discount_type,h.discount_value,
   v_discount,item_id,CASE WHEN h.discount_type='free' THEN 1 ELSE h.chosen_unit END,
   CASE WHEN h.discount_type='free' THEN item_id ELSE NULL END,v_exp,h.min_paid_drinks,h.min_spend_rm,h.discount_scope,h.min_qualifying_units,h.scope_product_id,h.scope_series_id)
  RETURNING id INTO hold_id;
  UPDATE public.yt_pos_preorder_holds SET state='attached',attached_order_id=p_order,attached_hold_id=hold_id,discount_rm=v_discount,updated_at=clock_timestamp() WHERE id=h.id;
  tot_discount:=tot_discount+v_discount;n:=n+1;
 END LOOP;
 IF n>0 AND NOT (private.yt_pos_order_minimum(p_order)->>'minimum_met')::boolean THEN RAISE EXCEPTION 'minimum_one_paid_drink';END IF;
 IF added>0 THEN UPDATE public.yt_member_orders SET amount_rm=amount_rm+added,updated_at=clock_timestamp() WHERE id=p_order;END IF;
 IF n>0 THEN
  INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
  VALUES(auth.uid(),'pos.preorder_cart_locked','pos_order',p_order,jsonb_build_object('rewards',n,'estimated_discount',tot_discount,'paid_drinks',paid));
 END IF;
 RETURN jsonb_build_object('attached',n,'discount_rm',tot_discount,'payable_rm',subtotal+added-tot_discount,'idempotent',false);
END;$function$;;

CREATE OR REPLACE FUNCTION private.yt_pos_order_minimum(p_order uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE n int;v numeric;needed int;spend numeric;holds int;h public.yt_pos_reward_holds%rowtype;
 q_units int;q_gross numeric;qualifying_ok boolean:=true;all_discount numeric:=0;
BEGIN
 IF NOT private.yt_pos_work_staff() THEN RAISE EXCEPTION 'staff_only';END IF;
 SELECT count(*),greatest(0,coalesce(max(min_paid_drinks),0)),coalesce(max(min_spend_rm),0)
 INTO holds,needed,spend FROM public.yt_pos_reward_holds WHERE order_id=p_order AND state IN('reserved','ready');
 SELECT count(*) FILTER(WHERE i.is_drink_at_order AND i.unit_price_rm-coalesce(h.discount_rm,0)>0),
  coalesce(sum(greatest(0,i.unit_price_rm-coalesce(h.discount_rm,0))),0)
 INTO n,v FROM public.yt_member_order_items i JOIN public.yt_pos_item_units u ON u.order_item_id=i.id
 LEFT JOIN public.yt_pos_reward_holds h ON h.order_item_id=i.id AND h.unit_number=u.unit_number AND h.state='ready'
 WHERE i.order_id=p_order;
 FOR h IN SELECT * FROM public.yt_pos_reward_holds WHERE order_id=p_order AND state IN('reserved','ready') LOOP
  IF h.min_qualifying_units>0 THEN
   SELECT qualifying_units,qualifying_gross INTO q_units,q_gross FROM private.yt_pos_order_scope_quote(p_order,h.rule_mode,h.scope_product_id,h.scope_series_id);
   IF q_units<h.min_qualifying_units THEN qualifying_ok:=false;END IF;
  END IF;
  IF h.discount_scope='all_eligible' AND h.state='ready' THEN all_discount:=all_discount+h.discount_rm;END IF;
 END LOOP;
 v:=greatest(0,v-all_discount);
 RETURN jsonb_build_object('minimum_met',holds=0 OR (n>=needed AND v>=spend AND qualifying_ok),'paid_drinks',n,'net_purchase_rm',v,'qualifying_met',qualifying_ok);
END;$function$;;

CREATE OR REPLACE FUNCTION private.yt_pos_checkout_redeem()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
DECLARE h public.yt_pos_reward_holds%rowtype;w public.user_rewards%rowtype;v_red uuid;
 v_time timestamptz:=clock_timestamp();m public.yt_pos_reward_rules%rowtype;
 q_units int;q_gross numeric;unit_row record;v_idx int;v_count int;v_remaining numeric;v_share numeric;
BEGIN
 IF NOT (old.payment_status='unpaid' AND new.payment_status='paid' AND old.source='future_pos')
  OR EXISTS(SELECT 1 FROM public.yt_ambassador_pos_sales WHERE order_id=new.id) THEN RETURN new;END IF;
 FOR h IN SELECT * FROM public.yt_pos_reward_holds WHERE order_id=new.id AND state IN('reserved','ready') ORDER BY id FOR UPDATE LOOP
  IF h.state<>'ready' OR h.expires_at<=clock_timestamp() THEN RAISE EXCEPTION 'coupon_hold_not_ready_or_expired';END IF;
  SELECT * INTO w FROM public.user_rewards WHERE id=h.user_reward_id FOR UPDATE;
  IF NOT FOUND OR w.status<>'available' OR w.expires_at<=clock_timestamp() THEN RAISE EXCEPTION 'coupon_no_longer_available';END IF;
  IF EXISTS(SELECT 1 FROM public.redemptions WHERE user_reward_id=w.id) THEN RAISE EXCEPTION 'coupon_already_redeemed';END IF;
  IF h.discount_scope='all_eligible' THEN
   SELECT qualifying_units,qualifying_gross INTO q_units,q_gross FROM private.yt_pos_order_scope_quote(new.id,h.rule_mode,h.scope_product_id,h.scope_series_id);
   IF q_units<h.min_qualifying_units OR q_gross<=0 OR private.yt_pos_scope_discount(h.discount_type,h.discount_value,q_gross) IS DISTINCT FROM h.discount_rm
    THEN RAISE EXCEPTION 'coupon_cart_item_missing';END IF;
   SELECT count(*) INTO v_count FROM public.yt_member_order_items i JOIN public.yt_pos_item_units u ON u.order_item_id=i.id
    WHERE i.order_id=new.id AND NOT u.retired AND ((h.rule_mode='product' AND i.product_id=h.scope_product_id)
      OR (h.rule_mode='series' AND i.series_id_at_order=h.scope_series_id)
      OR (h.rule_mode='any_drink' AND i.is_drink_at_order));
   IF v_count<>q_units OR EXISTS(SELECT 1 FROM public.yt_member_order_items i JOIN public.yt_pos_item_units u ON u.order_item_id=i.id
    WHERE i.order_id=new.id AND NOT u.retired AND ((h.rule_mode='product' AND i.product_id=h.scope_product_id)
      OR (h.rule_mode='series' AND i.series_id_at_order=h.scope_series_id)
      OR (h.rule_mode='any_drink' AND i.is_drink_at_order))
      AND (u.reward_redemption_id IS NOT NULL OR u.reward_discount_rm>0)) THEN RAISE EXCEPTION 'coupon_cart_item_missing';END IF;
   INSERT INTO public.redemptions(user_reward_id,customer_id,staff_id,request_id,redeemed_at)
    VALUES(w.id,w.customer_id,new.paid_by,h.id,v_time) RETURNING id INTO v_red;
   UPDATE public.user_rewards SET status='redeemed',redeemed_at=v_time WHERE id=w.id;
   UPDATE public.redeem_tokens SET consumed_at=v_time WHERE user_reward_id=w.id AND consumed_at IS NULL;
   v_remaining:=h.discount_rm;v_idx:=0;
   FOR unit_row IN SELECT i.id AS item_id,u.unit_number,i.unit_price_rm FROM public.yt_member_order_items i
     JOIN public.yt_pos_item_units u ON u.order_item_id=i.id
     WHERE i.order_id=new.id AND NOT u.retired AND ((h.rule_mode='product' AND i.product_id=h.scope_product_id)
       OR (h.rule_mode='series' AND i.series_id_at_order=h.scope_series_id)
       OR (h.rule_mode='any_drink' AND i.is_drink_at_order))
     ORDER BY i.id,u.unit_number LOOP
    v_idx:=v_idx+1;
    IF v_idx=v_count THEN v_share:=v_remaining;
    ELSE v_share:=least(unit_row.unit_price_rm,floor(h.discount_rm*unit_row.unit_price_rm/q_gross*100)/100);END IF;
    IF v_share<0 OR v_share>unit_row.unit_price_rm THEN RAISE EXCEPTION 'discount_exceeds_bill';END IF;
    v_remaining:=v_remaining-v_share;
    UPDATE public.yt_pos_item_units SET reward_discount_rm=v_share,
     reward_redemption_id=CASE WHEN v_idx=1 THEN v_red ELSE NULL END
    WHERE order_item_id=unit_row.item_id AND unit_number=unit_row.unit_number;
   END LOOP;
   IF v_idx<>q_units OR v_remaining<>0 THEN RAISE EXCEPTION 'coupon_cart_item_missing';END IF;
   UPDATE public.yt_pos_reward_holds SET state='settled',redemption_id=v_red,settled_at=v_time,updated_at=v_time WHERE id=h.id;
   INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
    VALUES(new.paid_by,'pos.coupon_checked_out','pos_order',new.id,
     jsonb_build_object('hold_id',h.id,'redemption_id',v_red,'discount_rm',h.discount_rm,'discount_scope','all_eligible','qualifying_units',q_units));
   CONTINUE;
  END IF;
  IF NOT EXISTS(SELECT 1 FROM public.yt_pos_item_units u WHERE u.order_item_id=h.order_item_id AND u.unit_number=h.unit_number
    AND u.reward_redemption_id IS NULL AND u.game_pass_id IS NULL) THEN RAISE EXCEPTION 'coupon_cart_item_missing';END IF;
  INSERT INTO public.redemptions(user_reward_id,customer_id,staff_id,request_id,redeemed_at)
   VALUES(w.id,w.customer_id,new.paid_by,h.id,v_time) RETURNING id INTO v_red;
  UPDATE public.user_rewards SET status='redeemed',redeemed_at=v_time WHERE id=w.id;
  UPDATE public.redeem_tokens SET consumed_at=v_time WHERE user_reward_id=w.id AND consumed_at IS NULL;
  UPDATE public.yt_pos_item_units SET reward_redemption_id=v_red,reward_discount_rm=h.discount_rm
   WHERE order_item_id=h.order_item_id AND unit_number=h.unit_number;
  UPDATE public.yt_pos_reward_holds SET state='settled',redemption_id=v_red,settled_at=v_time,updated_at=v_time WHERE id=h.id;
  INSERT INTO public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
   VALUES(new.paid_by,'pos.coupon_checked_out','pos_order',new.id,
    jsonb_build_object('hold_id',h.id,'redemption_id',v_red,'item_id',h.order_item_id,'discount_rm',h.discount_rm));
 END LOOP;
 RETURN new;
END;$function$;;

-- Apply the FREEFLOW code's configured 5% promotion to all qualifying package items.
update public.yt_pos_reward_rules r
set discount_scope='all_eligible',min_qualifying_units=4,min_paid_drinks=0,updated_at=clock_timestamp()
where r.mode='series' and r.discount_type='percent'
 and r.reward_id in (
  select o.reward_id from private.yt_offer_short_codes c
  join public.reward_offers o on o.id=c.offer_id
  where c.code_hash=encode(sha256(convert_to('FREEFLOW','UTF8')),'hex')
 );
notify pgrst,'reload schema';
commit;
