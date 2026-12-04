DO $$
DECLARE
 definition text;
 old_filter text;
 new_filter text;
 old_day text;
 new_day text;
BEGIN
 definition := pg_get_functiondef('private.yt_pos_orders_day(text,date,integer)'::regprocedure);
 old_filter := $old$or (p_scope='paid' and (x.payment_status in ('paid','refunded') or x.status='cancelled')$old$;
 new_filter := $new$or (p_scope='paid' and (x.payment_status in ('paid','refunded') or x.status='cancelled' or coalesce(x.order_no,'') like 'TMP-%')$new$;
 IF position(old_filter in definition)=0 THEN
  RAISE EXCEPTION 'paid_record_filter_changed';
 END IF;
 definition := replace(definition,old_filter,new_filter);
 old_day := $old$coalesce(x.pos_business_day,private.yt_business_day(x.created_at))=coalesce(p_day,private.yt_business_day(now()))$old$;
 new_day := $new$coalesce(case when coalesce(x.order_no,'') like 'TMP-%' then coalesce(x.requested_business_day,x.pos_business_day,private.yt_business_day(x.created_at)) else coalesce(x.pos_business_day,private.yt_business_day(x.created_at)) end,private.yt_business_day(now()))=coalesce(p_day,private.yt_business_day(now()))$new$;
 IF position(old_day in definition)=0 THEN
  RAISE EXCEPTION 'paid_record_day_filter_changed';
 END IF;
 definition := replace(definition,old_day,new_day);
 EXECUTE definition;
END $$;