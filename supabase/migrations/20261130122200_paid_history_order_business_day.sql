-- Keep paid-order history on the order's business day when legacy orders
-- do not have an explicit pos_business_day. Payment timestamps remain unchanged.
do $$
declare
 definition text;
 old_expr text := 'coalesce(x.pos_business_day,private.yt_business_day(coalesce(x.paid_at,x.created_at)))';
 new_expr text := 'coalesce(x.pos_business_day,private.yt_business_day(x.created_at))';
begin
 definition := pg_get_functiondef('private.yt_pos_orders_day(text,date,integer)'::regprocedure);
 if position(old_expr in definition)=0 then
  raise exception 'paid_history_business_day_anchor_missing';
 end if;
 execute replace(definition,old_expr,new_expr);
end $$;
