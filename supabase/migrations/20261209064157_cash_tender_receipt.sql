-- Persist the amount the cashier received separately from recognized sales.
alter table public.yt_pos_payment_entries
 add column cash_tendered_rm numeric(12,2),
 add column cash_change_rm numeric(12,2),
 add constraint yt_pos_payment_cash_tender_nonnegative
  check (cash_tendered_rm is null or cash_tendered_rm >= 0),
 add constraint yt_pos_payment_cash_change_nonnegative
  check (cash_change_rm is null or cash_change_rm >= 0),
 add constraint yt_pos_payment_cash_tender_pair
  check ((cash_tendered_rm is null)=(cash_change_rm is null));

create function private.yt_pos_payment_cash_details() returns trigger
language plpgsql security definer set search_path='' as $$
declare tendered numeric(12,2); change_value numeric(12,2);
begin
 if new.method not in ('cash','AB_Cash') or new.kind<>'sale' then return new;end if;
 tendered:=nullif(current_setting('app.yt_cash_tendered_rm',true),'')::numeric;
 change_value:=nullif(current_setting('app.yt_cash_change_rm',true),'')::numeric;
 if tendered is null or change_value is null then
  select nullif(x.part->>'cash_tendered_rm','')::numeric,
         nullif(x.part->>'cash_change_rm','')::numeric
   into tendered,change_value
  from public.yt_member_orders o
  cross join lateral jsonb_array_elements(o.backdate_collection_parts) x(part)
  where o.id=new.order_id and x.part->>'method'='cash'
   and coalesce(x.part->>'kind','sale')='sale'
   and (x.part->>'amount_rm')::numeric=new.amount_rm
  order by nullif(x.part->>'received_at','')::timestamptz desc nulls last
  limit 1;
 end if;
 if tendered is not null and change_value is not null then
  new.cash_tendered_rm:=tendered;new.cash_change_rm:=change_value;
 end if;
 return new;
end;$$;

create trigger yt_pos_payment_cash_details_before_insert
 before insert on public.yt_pos_payment_entries
 for each row execute function private.yt_pos_payment_cash_details();

-- This wrapper keeps the existing checkout logic authoritative while attaching
-- the cashier's tender/change values to the payment ledger entry in the same transaction.
create function private.yt_pos_cash_checkout(
 p_order uuid,p_cash_tendered_rm numeric,p_preps jsonb default '[]'::jsonb
) returns jsonb language plpgsql security definer set search_path='' as $$
declare quote jsonb;due numeric(12,2);result jsonb;change_value numeric(12,2);
begin
 if not private.yt_pos_work_cashier() then raise exception 'cashier_only';end if;
 if p_order is null or p_cash_tendered_rm is null
  or p_cash_tendered_rm<0 or p_cash_tendered_rm>100000
  or p_preps is null or jsonb_typeof(p_preps)<>'array' then
  raise exception 'invalid_cash_tender';
 end if;
 quote:=private.yt_pos_cart_summary(p_order);
 if not coalesce((quote->>'can_pay')::boolean,false) then
  raise exception 'coupon_hold_not_ready_or_expired';
 end if;
 due:=round((quote->>'payable_rm')::numeric,2);
 if p_cash_tendered_rm<due then raise exception 'cash_tender_insufficient';end if;
 change_value:=round(p_cash_tendered_rm-due,2);
 perform set_config('app.yt_cash_tendered_rm',p_cash_tendered_rm::text,true);
 perform set_config('app.yt_cash_change_rm',change_value::text,true);
 if jsonb_array_length(p_preps)>0 then
  result:=private.yt_pos_checkout_with_prep(p_order,'cash',p_preps);
 else
  result:=private.yt_pos_action(p_order,'paid',null,'cash');
 end if;
 if coalesce((result->>'backdate_approval_pending')::boolean,false) then
  update public.yt_member_orders o set backdate_collection_parts=(
   select jsonb_agg(case when x.part->>'method'='cash'
      and coalesce(x.part->>'kind','sale')='sale'
     then x.part||jsonb_build_object('cash_tendered_rm',p_cash_tendered_rm,
       'cash_change_rm',change_value)
     else x.part end order by x.ordinality)
   from jsonb_array_elements(o.backdate_collection_parts) with ordinality x(part,ordinality)
  ) where o.id=p_order;
 end if;
 return result;
end;$$;

create function public.yt_pos_cash_checkout(
 p_order uuid,p_cash_tendered_rm numeric,p_preps jsonb default '[]'::jsonb
) returns jsonb language sql security invoker set search_path='' as $$
 select private.yt_pos_cash_checkout(p_order,p_cash_tendered_rm,p_preps)
$$;
revoke all on function private.yt_pos_cash_checkout(uuid,numeric,jsonb),public.yt_pos_cash_checkout(uuid,numeric,jsonb) from public,anon;
grant execute on function private.yt_pos_cash_checkout(uuid,numeric,jsonb),public.yt_pos_cash_checkout(uuid,numeric,jsonb) to authenticated;

-- Keep the existing bill RPC stable; fetch the optional cash-only fields separately.
create function private.yt_pos_cash_tender_get(p_order uuid) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare tendered numeric(12,2);change_value numeric(12,2);
begin
 if not private.yt_pos_work_staff() then raise exception 'staff_only';end if;
 select e.cash_tendered_rm,e.cash_change_rm into tendered,change_value
 from public.yt_pos_payment_entries e
 where e.order_id=p_order and e.method in ('cash','AB_Cash') and e.kind='sale'
  and e.cash_tendered_rm is not null
 order by e.id desc limit 1;
 return jsonb_build_object('cash_tendered_rm',tendered,'cash_change_rm',change_value);
end;$$;
create function public.yt_pos_cash_tender_get(p_order uuid) returns jsonb
language sql security invoker set search_path='' as $$
 select private.yt_pos_cash_tender_get(p_order)
$$;
revoke all on function private.yt_pos_cash_tender_get(uuid),public.yt_pos_cash_tender_get(uuid) from public,anon;
grant execute on function private.yt_pos_cash_tender_get(uuid),public.yt_pos_cash_tender_get(uuid) to authenticated;
