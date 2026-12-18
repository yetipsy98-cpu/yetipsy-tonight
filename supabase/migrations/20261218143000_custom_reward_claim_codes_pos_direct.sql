begin;

-- Owner can choose a readable claim code; blank keeps the existing random 8-character code.
create or replace function private.yt_create_offer_v6(
 p_reward uuid,p_token uuid,p_from timestamptz,p_until timestamptz,p_max integer,p_per_user integer,p_custom_code text
) returns jsonb language plpgsql security definer set search_path to '' as $f$
declare v_offer uuid;v_code text;v_bytes bytea;i int;j int;v_custom boolean:=nullif(btrim(coalesce(p_custom_code,'')),'') is not null;
 alphabet constant text:='23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
begin
 if auth.uid() is null or not private.yt_has_role('owner') then raise exception 'owner_only';end if;
 if v_custom then
  v_code:=upper(regexp_replace(coalesce(p_custom_code,''),'[[:space:]-]','','g'));
  if v_code!~'^[A-Z0-9]{4,24}$' then raise exception 'custom_claim_code_invalid';end if;
 end if;
 v_offer:=private.yt_create_offer(p_reward,p_token,p_from,p_until,p_max,p_per_user);
 if v_custom then
  begin
   insert into private.yt_offer_short_codes(offer_id,code_hash)
   values(v_offer,encode(sha256(convert_to(v_code,'UTF8')),'hex'));
  exception when unique_violation then raise exception 'custom_claim_code_taken';end;
  return jsonb_build_object('offer_id',v_offer,'short_code',v_code,
   'display_code',case when length(v_code)=8 then substr(v_code,1,4)||'-'||substr(v_code,5,4) else v_code end,'expires_at',p_until);
 end if;
 for j in 1..5 loop
  v_code:='';v_bytes:=extensions.gen_random_bytes(8);
  for i in 0..7 loop v_code:=v_code||substr(alphabet,1+(get_byte(v_bytes,i)%32),1);end loop;
  begin
   insert into private.yt_offer_short_codes(offer_id,code_hash)
   values(v_offer,encode(sha256(convert_to(v_code,'UTF8')),'hex'));
   return jsonb_build_object('offer_id',v_offer,'short_code',v_code,
    'display_code',substr(v_code,1,4)||'-'||substr(v_code,5,4),'expires_at',p_until);
  exception when unique_violation then null;end;
 end loop;
 raise exception 'short_code_generation_failed';
end $f$;

create or replace function public.yt_create_offer_v6(
 p_reward uuid,p_token uuid,p_from timestamptz,p_until timestamptz,p_max integer,p_per_user integer,p_custom_code text
) returns jsonb language sql set search_path to '' as $f$
 select private.yt_create_offer_v6(p_reward,p_token,p_from,p_until,p_max,p_per_user,p_custom_code);
$f$;
revoke all on function public.yt_create_offer_v6(uuid,uuid,timestamptz,timestamptz,integer,integer,text) from public,anon;
grant execute on function public.yt_create_offer_v6(uuid,uuid,timestamptz,timestamptz,integer,integer,text) to authenticated;

-- Keep customer redemption semantics and rate limiting, while accepting the custom-code alphabet and length.
create or replace function private.yt_claim_offer_code(p_code text,p_request uuid) returns jsonb
language plpgsql security definer set search_path to '' as $function$
declare actor uuid:=auth.uid();v_now timestamptz:=clock_timestamp();v_attempts int;v_code text;v_hash text;v_awards jsonb;
begin
 if actor is null or p_request is null then raise exception 'not_authenticated';end if;
 insert into private.yt_offer_code_attempts as a(customer_id,window_started_at,attempts)
 values(actor,v_now,1) on conflict(customer_id) do update set
 attempts=case when a.window_started_at<=v_now-interval '1 minute' then 1 else least(a.attempts+1,21) end,
 window_started_at=case when a.window_started_at<=v_now-interval '1 minute' then v_now else a.window_started_at end
 returning attempts into v_attempts;
 if v_attempts>20 then return jsonb_build_object('error_code','claim_code_rate_limited');end if;
 v_code:=upper(regexp_replace(coalesce(p_code,''),'[[:space:]-]','','g'));
 if v_code!~'^[A-Z0-9]{4,24}$' then return jsonb_build_object('error_code','claim_code_invalid');end if;
 select o.token_hash into v_hash from private.yt_offer_short_codes c join public.reward_offers o on o.id=c.offer_id
 where c.code_hash=encode(sha256(convert_to(v_code,'UTF8')),'hex');
 if not found then return jsonb_build_object('error_code','claim_code_invalid');end if;
 begin
  select jsonb_agg(to_jsonb(a)) into v_awards from private.yt_claim_offer_by_hash(v_hash,p_request) a;
  return jsonb_build_object('awards',coalesce(v_awards,'[]'::jsonb));
 exception when raise_exception then return jsonb_build_object('error_code',sqlerrm);end;
end $function$;

-- POS claims are attached to the active cart and use the existing preorder/checkout reward pipeline.
create table if not exists private.yt_pos_offer_code_claims(
 id uuid primary key default gen_random_uuid(),
 offer_id uuid not null references public.reward_offers(id),
 operator_id uuid not null references auth.users(id),
 draft_id uuid not null,
 request_id uuid not null,
 code_hash text not null,
 payload_hash text not null,
 user_reward_id uuid not null references public.user_rewards(id),
 token_hash text not null,
 state text not null default 'active' check(state in('active','released','settled')),
 created_at timestamptz not null default clock_timestamp(),
 unique(operator_id,request_id),
 unique(user_reward_id)
);
alter table private.yt_pos_offer_code_claims enable row level security;
revoke all on private.yt_pos_offer_code_claims from public,anon,authenticated;

create or replace function private.yt_pos_preorder_claim_offer_code(p_draft uuid,p_code text,p_request uuid,p_cart jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $f$
declare actor uuid:=auth.uid();v_now timestamptz:=clock_timestamp();v_attempts int;v_code text;v_code_hash text;v_token uuid;v_offer public.reward_offers%rowtype;v_existing private.yt_pos_offer_code_claims%rowtype;v_reward public.rewards%rowtype;v_award uuid;v_token_hash text;v_result jsonb;v_payload_hash text;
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
  insert into public.user_rewards(customer_id,reward_id,issued_by,redeem_after,expires_at,request_id)
  values(actor,v_reward.id,v_offer.issued_by,
   case when v_reward.next_day_only then (((v_now at time zone 'Asia/Kuala_Lumpur')::date+1)::timestamp at time zone 'Asia/Kuala_Lumpur') else v_now end,
   v_now+make_interval(days=>v_reward.validity_days),p_request) returning id into v_award;
  v_token:=gen_random_uuid();v_token_hash:=encode(sha256(convert_to(v_token::text,'UTF8')),'hex');
  insert into public.redeem_tokens(user_reward_id,token_hash,expires_at)
  values(v_award,v_token_hash,least(v_now+interval '120 minutes',v_now+make_interval(days=>v_reward.validity_days)));
  update public.reward_offers set claimed_count=claimed_count+1 where id=v_offer.id;
  insert into private.yt_pos_offer_code_claims(offer_id,operator_id,draft_id,request_id,code_hash,payload_hash,user_reward_id,token_hash)
  values(v_offer.id,actor,p_draft,p_request,v_code_hash,v_payload_hash,v_award,v_token_hash);
  v_result:=private.yt_pos_preorder_scan_by_hash(p_draft,v_token_hash,p_request,p_cart);
  if v_result ? 'error_code' then raise exception '%',v_result->>'error_code';end if;
  return v_result||jsonb_build_object('source','offer_claim');
 exception when raise_exception then return jsonb_build_object('error_code',sqlerrm);end;
end $f$;

create or replace function public.yt_pos_preorder_claim_offer_code(p_draft uuid,p_code text,p_request uuid,p_cart jsonb)
returns jsonb language sql security definer set search_path to '' as $f$
 select private.yt_pos_preorder_claim_offer_code(p_draft,p_code,p_request,p_cart);
$f$;
revoke all on function public.yt_pos_preorder_claim_offer_code(uuid,text,uuid,jsonb) from public,anon;
grant execute on function public.yt_pos_preorder_claim_offer_code(uuid,text,uuid,jsonb) to authenticated;

create or replace function private.yt_pos_offer_claim_transition(p_user_reward uuid,p_next text) returns void
language plpgsql security definer set search_path to '' as $f$
declare c private.yt_pos_offer_code_claims%rowtype;
begin
 select * into c from private.yt_pos_offer_code_claims where user_reward_id=p_user_reward and state='active' for update;
 if not found then return;end if;
 if p_next='settled' then
  update private.yt_pos_offer_code_claims set state='settled' where id=c.id;
 elsif p_next in('released','expired') then
  update private.yt_pos_offer_code_claims set state='released' where id=c.id;
  update public.user_rewards set status='revoked' where id=c.user_reward_id and status='available';
  update public.reward_offers set claimed_count=greatest(0,claimed_count-1) where id=c.offer_id;
 end if;
end $f$;
revoke all on function private.yt_pos_offer_claim_transition(uuid,text) from public,anon,authenticated;

create or replace function private.yt_pos_preorder_offer_claim_state() returns trigger
language plpgsql security definer set search_path to '' as $f$
begin
 if new.state is distinct from old.state and new.state in('released','expired') then
  perform private.yt_pos_offer_claim_transition(new.user_reward_id,new.state);
 end if;
 return new;
end $f$;
revoke all on function private.yt_pos_preorder_offer_claim_state() from public,anon,authenticated;
drop trigger if exists yt_pos_preorder_offer_claim_state on public.yt_pos_preorder_holds;
create trigger yt_pos_preorder_offer_claim_state after update of state on public.yt_pos_preorder_holds
for each row execute function private.yt_pos_preorder_offer_claim_state();

create or replace function private.yt_pos_reward_offer_claim_state() returns trigger
language plpgsql security definer set search_path to '' as $f$
begin
 if new.state is distinct from old.state and new.state='settled' then
  perform private.yt_pos_offer_claim_transition(new.user_reward_id,'settled');
 elsif new.state is distinct from old.state and new.state in('released','expired') then
  perform private.yt_pos_offer_claim_transition(new.user_reward_id,new.state);
 end if;
 return new;
end $f$;
revoke all on function private.yt_pos_reward_offer_claim_state() from public,anon,authenticated;
drop trigger if exists yt_pos_reward_offer_claim_state on public.yt_pos_reward_holds;
create trigger yt_pos_reward_offer_claim_state after update of state on public.yt_pos_reward_holds
for each row execute function private.yt_pos_reward_offer_claim_state();

commit;
