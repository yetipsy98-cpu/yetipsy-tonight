-- Foodcourt reconciliation supplements are archived on the day they were actually entered/paid,
-- while their pos_business_day continues to keep historical sales attribution.

do $migration$
declare d text; old_expr text; new_expr text;
begin
 d:=pg_get_functiondef('private.yt_pos_orders_day(text,date,integer)'::regprocedure);
 old_expr:='coalesce(case when coalesce(x.order_no,'''') like ''TMP-%'' then coalesce(x.requested_business_day,x.pos_business_day,private.yt_business_day(x.created_at)) else coalesce(x.pos_business_day,private.yt_business_day(x.created_at)) end,private.yt_business_day(now()))=coalesce(p_day,private.yt_business_day(now()))';
 new_expr:='coalesce(case when exists(select 1 from private.yt_foodcourt_history_orders h where h.order_id=x.id) then private.yt_business_day(coalesce(x.paid_at,x.created_at)) else coalesce(x.pos_business_day,private.yt_business_day(x.created_at)) end,private.yt_business_day(now()))=coalesce(p_day,private.yt_business_day(now()))';
 if position(old_expr in d)=0 then raise exception 'paid_history_foodcourt_day_anchor_missing'; end if;
 d:=replace(d,old_expr,new_expr);
 execute d;
end $migration$;