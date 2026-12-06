-- Let the POS order-history selector choose settled, cancelled, TMP, or all records.
-- The frontend applies the selector; cancelled backfills remain excluded from settled by default.

do $migration$
declare d text; old_filter text; new_filter text; old_day text; new_day text;
begin
 d:=pg_get_functiondef('private.yt_pos_orders_day(text,date,integer)'::regprocedure);
 old_filter:='(p_scope=''paid'' and x.payment_status in (''paid'',''refunded'') and x.status not in (''cancelled'',''refunded'') and not coalesce(x.cancel_after_refund,false) and coalesce(x.order_no,'''') not like ''TMP-%''';
 new_filter:='(p_scope=''paid'' and (x.payment_status in (''paid'',''refunded'') or x.status=''cancelled'' or coalesce(x.order_no,'''') like ''TMP-%'')';
 if position(old_filter in d)=0 then raise exception 'paid_history_status_filter_anchor_missing'; end if;
 d:=replace(d,old_filter,new_filter);

 old_day:='coalesce(x.pos_business_day,private.yt_business_day(x.created_at))=coalesce(p_day,private.yt_business_day(now()))';
 new_day:='coalesce(case when coalesce(x.order_no,'''') like ''TMP-%'' then coalesce(x.requested_business_day,x.pos_business_day,private.yt_business_day(x.created_at)) else coalesce(x.pos_business_day,private.yt_business_day(x.created_at)) end,private.yt_business_day(now()))=coalesce(p_day,private.yt_business_day(now()))';
 if position(old_day in d)=0 then raise exception 'paid_history_business_day_filter_anchor_missing'; end if;
 d:=replace(d,old_day,new_day);
 execute d;
end $migration$;