-- Cancellation is a full-order refund in the POS ledger; cancelled sales are excluded from sales performance.
-- Actual daily cash-close continues to use the full payment ledger.

create or replace function private.yt_pos_performance_entries()
returns setof public.yt_pos_payment_entries
language sql stable security definer set search_path to ''
as $function$
 select e
 from public.yt_pos_payment_entries e
 join public.yt_member_orders o on o.id=e.order_id
 where o.status not in ('cancelled','refunded')
   and not coalesce(o.cancel_after_refund,false);
$function$;
revoke all on function private.yt_pos_performance_entries() from public,anon,authenticated;

do $migration$
declare d text; old_fragment text; new_fragment text;
begin
 -- Owner sales-performance report excludes all ledger rows belonging to a cancelled order.
 d:=pg_get_functiondef('private.yt_owner_report_v8(date,date,integer,text)'::regprocedure);
 if position('public.yt_pos_payment_entries' in d)=0 then raise exception 'owner_report_v8_patch_source_not_found'; end if;
 d:=replace(d,'public.yt_pos_payment_entries','private.yt_pos_performance_entries()');
 execute d;

 -- The paid archive is scoped to the original business day, includes paid Foodcourt supplements,
 -- and excludes cancelled, awaiting-refund, and temporary orders.
 d:=pg_get_functiondef('private.yt_pos_orders_day(text,date,integer)'::regprocedure);
 old_fragment:='(p_scope=''paid'' and (x.payment_status in (''paid'',''refunded'') or x.status=''cancelled'' or coalesce(x.order_no,'''') like ''TMP-%'')';
 new_fragment:='(p_scope=''paid'' and x.payment_status in (''paid'',''refunded'') and x.status not in (''cancelled'',''refunded'') and not coalesce(x.cancel_after_refund,false) and coalesce(x.order_no,'''') not like ''TMP-%''';
 if position(old_fragment in d)=0 then raise exception 'paid_history_patch_source_not_found'; end if;
 d:=replace(d,old_fragment,new_fragment);
 execute d;

 -- A full cancellation of a paid order records the refund automatically on its original payment
 -- method. Ordinary revisions still leave payment collection/refunds to their existing workflow.
 d:=pg_get_functiondef('private.yt_pos_owner_revision_apply(uuid,jsonb,text,text,text,timestamptz,uuid,boolean,boolean)'::regprocedure);
 old_fragment:='if p_cancel then update public.yt_pos_order_chits set status=''cancelled'' where order_id=p_order;end if;';
 new_fragment:=old_fragment||E'
 if p_cancel and v.payment_status=''paid'' and balance<0 then
'
  ||'  perform private.yt_pos_adjustment_pay(p_order,balance,'
  ||'case lower(replace(replace(coalesce(v.payment_method,''cash''),''Freeflow-'',''''),''AB_'','''')) '
  ||'when ''foodcourt'' then ''foodcourt'' when ''cash'' then ''cash'' when ''duitnow'' then ''duitnow'' '
  ||'when ''card'' then ''card'' when ''bank_transfer'' then ''bank_transfer'' else ''other'' end,'
  ||'left(coalesce(nullif(btrim(p_reason),''''),''订单取消'')||'' · 自动退款'',300),'
  ||'md5(p_request::text||'':cancel-refund'')::uuid);
'
  ||'  select * into v from public.yt_member_orders where id=p_order;
'
  ||'  received:=private.yt_pos_received(p_order);balance:=v.amount_rm-received;
'
  ||' end if;';
 if position(old_fragment in d)=0 then raise exception 'owner_revision_cancel_patch_source_not_found'; end if;
 d:=replace(d,old_fragment,new_fragment);
 execute d;

 -- Foodcourt uses the same revision path, so avoid posting the auto-refund twice.
 d:=pg_get_functiondef('private.yt_foodcourt_reconcile(text,jsonb)'::regprocedure);
 old_fragment:='if balance<>0 then perform private.yt_pos_adjustment_pay(';
 new_fragment:='if balance<>0 and not cancel_order then perform private.yt_pos_adjustment_pay(';
 if position(old_fragment in d)=0 then raise exception 'foodcourt_cancel_patch_source_not_found'; end if;
 d:=replace(d,old_fragment,new_fragment);
 execute d;
end $migration$;