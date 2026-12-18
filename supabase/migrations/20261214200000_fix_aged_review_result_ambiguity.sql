create or replace function private.yt_pos_aged_order_review(p_request uuid,p_approve boolean,p_note text default '') returns jsonb
language plpgsql security definer set search_path='' as $$
declare r public.yt_pos_aged_order_requests%rowtype;o public.yt_member_orders%rowtype;note_text text:=btrim(coalesce(p_note,''));v_result jsonb;q jsonb;due numeric(12,2);
begin
 if not private.yt_work_owner() then raise exception 'owner_only';end if;
 if p_request is null or p_approve is null or length(note_text) not between 2 and 300 then raise exception 'reason_required';end if;
 select * into r from public.yt_pos_aged_order_requests where id=p_request for update;
 if not found or r.status<>'pending' then raise exception 'aged_request_not_pending';end if;
 select * into o from public.yt_member_orders where id=r.order_id and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 if p_approve then
  if o.status not in ('confirmed','fulfilled') or o.payment_status<>'unpaid' or o.amount_rm<>r.order_amount_rm or o.updated_at<>r.order_updated_at
   or private.yt_pos_received(o.id)<>0 then raise exception 'aged_order_changed_reload';end if;
  if r.request_action='complete' then
   q:=private.yt_pos_cart_summary(o.id);
   if not coalesce((q->>'can_pay')::boolean,false) then raise exception 'coupon_hold_not_ready_or_expired';end if;
   due:=round((q->>'payable_rm')::numeric,2);
   if due<>r.payable_rm then raise exception 'aged_order_changed_reload';end if;
   if r.payment_method='cash' then
    if r.cash_tendered_rm<due then raise exception 'cash_tender_insufficient';end if;
    perform set_config('app.yt_cash_tendered_rm',r.cash_tendered_rm::text,true);
    perform set_config('app.yt_cash_change_rm',r.cash_change_rm::text,true);
   end if;
   v_result:=private.yt_pos_aged_resolve(o.id,'complete',r.reason,r.payment_method);
   update public.yt_member_orders set paid_by=r.requester_id where id=o.id;
   update public.yt_pos_payment_entries set actor_id=r.requester_id
    where order_id=o.id and kind='sale' and received_at=(select paid_at from public.yt_member_orders where id=o.id);
  else
   v_result:=private.yt_pos_aged_resolve(o.id,'cancel',r.reason,null);
  end if;
  update public.yt_pos_aged_order_requests set status='approved',reviewer_id=auth.uid(),review_note=note_text,reviewed_at=clock_timestamp(),result=v_result where id=r.id;
 else
  update public.yt_pos_aged_order_requests set status='rejected',reviewer_id=auth.uid(),review_note=note_text,reviewed_at=clock_timestamp(),result=jsonb_build_object('ok',true,'status','rejected') where id=r.id;
 end if;
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),case when p_approve then 'pos.aged_order_approved' else 'pos.aged_order_rejected' end,'pos_order',o.id,
  jsonb_build_object('request_id',r.id,'request_action',r.request_action,'reason',r.reason,'review_note',note_text,'payment_method',r.payment_method,'payable_rm',r.payable_rm));
 return jsonb_build_object('ok',true,'request_id',r.id,'order_id',o.id,'status',case when p_approve then 'approved' else 'rejected' end,'result',v_result);
end $$;
