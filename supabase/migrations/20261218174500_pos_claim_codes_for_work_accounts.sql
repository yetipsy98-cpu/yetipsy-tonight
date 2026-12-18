begin;

-- POS code claims are transient order redemptions. The employee account is not a customer wallet.
alter table private.yt_pos_offer_code_claims alter column user_reward_id drop not null;
alter table private.yt_pos_offer_code_claims drop constraint yt_pos_offer_code_claims_state_check;
alter table private.yt_pos_offer_code_claims add constraint yt_pos_offer_code_claims_state_check
 check(state in('claiming','active','released','settled'));

create or replace function private.yt_reject_work_account_customer_awards() returns trigger
language plpgsql security definer set search_path to '' as $function$
begin
 if new.customer_id is not null
   and exists(select 1 from public.work_accounts where auth_user_id=new.customer_id)
   and not exists(
     select 1 from private.yt_pos_offer_code_claims c
     where c.operator_id=new.customer_id and c.request_id=new.request_id and c.state='claiming'
   ) then
  raise exception 'work_accounts_not_customer_members';
 end if;
 return new;
end;$function$;

create or replace function private.yt_pos_preorder_claim_offer_code(p_draft uuid,p_code text,p_request uuid,p_cart jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $f$
declare actor uuid:=auth.uid();v_now timestamptz:=clock_timestamp();v_attempts int;v_code text;v_code_hash text;v_token uuid;v_offer public.reward_offers%rowtype;v_existing private.yt_pos_offer_code_claims%rowtype;v_reward public.rewards%rowtype;v_award uuid:=gen_random_uuid();v_token_hash text;v_result jsonb;v_payload_hash text;
begin
 if actor is null or not private.yt_pos_work_staff() then raise exception 'staff_only';end if;
 if p_draft is null or p_request is null or p_cart is null then raise exception 'invalid_request';end if;
 insert into private.yt_redeem_code_attempts as a(operator_id,window_started_at,attempts)
 values(actor,v_now,1) on conflict(operator_id) do update set
 attempts=case when a.window_started_at<=v_now-interval '1 minute' then 1 else least(a.attempts+1,21) end,
 window_started_at=case when a.window_started_at<=v_now-interval '1 minute' then v_now else a.window_started_at end
 returning attempts into v_attempts;
 if v_attempts>20 then return jsonb_build_object('error_code','short_code_rate_limited');end if;
 if coalesce(p_code,'') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
  v_token:=p_code::uuid;v_code_hash:=encode(sha256(convert_to(v_token::text,'UTF8')),'hex');
 else
  v_code:=upper(regexp_replace(coalesce(p_code,''),'[[:space:]-]','','g'));
  if v_code!~'^[A-Z0-9]{4,24}$' then return jsonb_build_object('error_code','short_code_invalid_or_expired');end if;
  v_code_hash:=encode(sha256(convert_to(v_code,'UTF8')),'hex');
 end if;
 v_payload_hash:=encode(sha256(convert_to(p_cart::text,'UTF8')),'hex');
 perform pg_advisory_xact_lock(hashtextextended('yt-pos-offer-claim:'||actor::text||':'||p_request::text,0));
 if exists(select 1 from private.yt_pos_draft_submissions where operator_id=actor and draft_id=p_draft) then return jsonb_build_object('error_code','draft_already_submitted');end if;
 select * into v_existing from private.yt_pos_offer_code_claims where operator_id=actor and request_id=p_request for update;
 if found then
  if v_existing.draft_id<>p_draft or v_existing.code_hash<>v_code_hash or v_existing.payload_hash<>v_payload_hash or v_existing.state<>'active' then
   return jsonb_build_object('error_code','claim_request_conflict');
  end if;
  v_result:=private.yt_pos_preorder_scan_by_hash(p_draft,v_existing.token_hash,p_request,p_cart);
  if v_result ? 'error_code' then return v_result;end if;
  return v_result||jsonb_build_object('source','offer_claim');
 end if;
 begin
  if v_token is not null then
   select * into v_offer from public.reward_offers o where o.token_hash=v_code_hash for update;
  else
   select o.* into v_offer from private.yt_offer_short_codes c join public.reward_offers o on o.id=c.offer_id
    where c.code_hash=v_code_hash for update of o;
  end if;
  if not found then return jsonb_build_object('error_code','short_code_invalid_or_expired');end if;
  if not v_offer.active or v_offer.starts_at>v_now or v_offer.ends_at<=v_now or v_offer.claimed_count>=v_offer.max_claims then raise exception 'offer_unavailable';end if;
  select * into v_reward from public.rewards where id=v_offer.reward_id and active;
  if not found then raise exception 'reward_unavailable';end if;
  if not private.yt_redeem_hours(v_reward.id) then raise exception 'outside_redeem_hours';end if;
  perform private.yt_pos_assert_reward_bound(v_reward.id);
  if not exists(select 1 from public.yt_pos_reward_rules where reward_id=v_reward.id and mode in('product','series','any_drink')) then raise exception 'reward_pos_binding_required';end if;
  v_token:=gen_random_uuid();v_token_hash:=encode(sha256(convert_to(v_token::text,'UTF8')),'hex');
  insert into private.yt_pos_offer_code_claims(offer_id,operator_id,draft_id,request_id,code_hash,payload_hash,user_reward_id,token_hash,state)
  values(v_offer.id,actor,p_draft,p_request,v_code_hash,v_payload_hash,null,v_token_hash,'claiming');
  insert into public.user_rewards(id,customer_id,reward_id,issued_by,redeem_after,expires_at,request_id)
  values(v_award,actor,v_reward.id,v_offer.issued_by,
   case when v_reward.next_day_only then (((v_now at time zone 'Asia/Kuala_Lumpur')::date+1)::timestamp at time zone 'Asia/Kuala_Lumpur') else v_now end,
   v_now+make_interval(days=>v_reward.validity_days),p_request);
  insert into public.redeem_tokens(user_reward_id,token_hash,expires_at)
  values(v_award,v_token_hash,least(v_now+interval '120 minutes',v_now+make_interval(days=>v_reward.validity_days)));
  update public.reward_offers set claimed_count=claimed_count+1 where id=v_offer.id;
  update private.yt_pos_offer_code_claims set user_reward_id=v_award,state='active'
  where operator_id=actor and request_id=p_request and state='claiming';
  v_result:=private.yt_pos_preorder_scan_by_hash(p_draft,v_token_hash,p_request,p_cart);
  if v_result ? 'error_code' then raise exception '%',v_result->>'error_code';end if;
  return v_result||jsonb_build_object('source','offer_claim');
 exception when raise_exception then return jsonb_build_object('error_code',sqlerrm);end;
end $f$;

commit;
