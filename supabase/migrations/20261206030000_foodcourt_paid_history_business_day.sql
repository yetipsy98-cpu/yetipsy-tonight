-- Foodcourt reconciliation orders belong in paid history on the business day being reconciled.
-- Keep excluding cancelled/refunded and temporary orders as configured by the preceding migration.

do $migration$
declare d text; old_expr text; new_expr text;
begin
 d:=pg_get_functiondef('private.yt_pos_orders_day(text,date,integer)'::regprocedure);
 old_expr:='coalesce(case when exists(select 1 from private.yt_foodcourt_history_orders h where h.order_id=x.id) then private.yt_business_day(coalesce(x.paid_at,x.created_at)) else coalesce(x.pos_business_day,private.yt_business_day(x.created_at)) end,private.yt_business_day(now()))=coalesce(p_day,private.yt_business_day(now()))';
 new_expr:='coalesce(x.pos_business_day,private.yt_business_day(x.created_at))=coalesce(p_day,private.yt_business_day(now()))';
 if position(old_expr in d)=0 then raise exception 'foodcourt_paid_history_day_anchor_missing'; end if;
 d:=replace(d,old_expr,new_expr);
 execute d;
end $migration$;