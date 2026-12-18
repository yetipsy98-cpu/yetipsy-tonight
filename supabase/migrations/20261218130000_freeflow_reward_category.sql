-- Make FreeFlow a selectable reward category without treating it as a GamePass drink category.
begin;

insert into public.yt_pos_series(name,benefit_mode,game_plays,point_percent,can_split,active)
values('FreeFlow','none',0,null,true,true)
on conflict(name) do update
set benefit_mode='none',game_plays=0,point_percent=null,can_split=true,active=true,updated_at=clock_timestamp();

update public.yt_shop_products p
set series_id=s.id
from public.yt_pos_series s
where s.name='FreeFlow' and p.category='FreeFlow'
  and p.id in(select product_id from public.yt_freeflow_packages)
  and p.series_id is distinct from s.id;

-- Keep historical order-item category snapshots aligned; financial snapshots are untouched.
alter table public.yt_member_order_items disable trigger yt_pos_snap_series;
update public.yt_member_order_items i
set series_id_at_order=p.series_id
from public.yt_shop_products p
join public.yt_freeflow_packages f on f.product_id=p.id
where i.product_id=p.id and i.series_id_at_order is distinct from p.series_id;
alter table public.yt_member_order_items enable trigger yt_pos_snap_series;

-- Future FreeFlow package products receive the same selectable category binding.
create or replace function private.yt_ff_bind_reward_category() returns trigger
language plpgsql security definer set search_path=''
as $$
begin
 update public.yt_shop_products p set series_id=s.id
 from public.yt_pos_series s
 where s.name='FreeFlow' and p.id=new.product_id and p.category='FreeFlow';
 return new;
end
$$;
revoke all on function private.yt_ff_bind_reward_category() from public,anon,authenticated;
drop trigger if exists yt_ff_bind_reward_category on public.yt_freeflow_packages;
create trigger yt_ff_bind_reward_category
after insert or update of product_id on public.yt_freeflow_packages
for each row execute function private.yt_ff_bind_reward_category();

-- Series-bound reservation offers may target FreeFlow packages as well as drinks.
create or replace function private.yt_pos_reservation_discount(p_order uuid) returns numeric
language plpgsql stable security definer set search_path to '' as $f$
declare r public.yt_pos_reservations%rowtype; gross numeric:=0; drinks int:=0; matched numeric:=0; result numeric:=0;
begin
 select * into r from public.yt_pos_reservations where order_id=p_order;
 if not found or r.offer_reward_id is null or r.offer_redeemed_at is not null then return 0; end if;
 select coalesce(sum(i.quantity*i.unit_price_rm),0),
  coalesce(sum(i.quantity) filter(where i.is_drink_at_order),0),
  coalesce(sum(i.quantity*i.unit_price_rm) filter(where
   (i.is_drink_at_order and (r.offer_mode='any_drink' or r.offer_mode='product' and i.product_id=r.offer_product_id or r.offer_mode='series' and i.series_id_at_order=r.offer_series_id))
   or (r.offer_mode='series' and i.series_id_at_order=r.offer_series_id and exists(select 1 from public.yt_freeflow_packages ff where ff.product_id=i.product_id))
  ),0)
 into gross,drinks,matched from public.yt_member_order_items i where i.order_id=p_order;
 if drinks<coalesce((r.offer_snapshot->>'min_paid_drinks')::int,0) or gross<coalesce((r.offer_snapshot->>'min_spend_rm')::numeric,0) or matched<=0 then return 0; end if;
 if r.offer_discount_type='percent' then result:=matched*least(100,greatest(0,r.offer_discount_value))/100; else result:=least(matched,greatest(0,r.offer_discount_value)); end if;
 return round(result,2);
end $f$;
revoke all on function private.yt_pos_reservation_discount(uuid) from public,anon,authenticated;

commit;