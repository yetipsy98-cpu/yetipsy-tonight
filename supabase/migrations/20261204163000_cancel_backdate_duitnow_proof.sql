CREATE OR REPLACE FUNCTION private.yt_pos_backdate_close_cancelled_order()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if new.status in ('cancelled','rejected','refunded') and old.status is distinct from new.status then
  update public.yt_pos_order_backdate_requests set status='rejected',reviewer_id=auth.uid(),
   reviewed_at=clock_timestamp(),review_note='订单已取消，营业日回填申请自动关闭'
   where order_id=new.id and status='pending';
  if old.backdate_approval_status='awaiting_payment' then
   update public.yt_pos_duitnow_proofs set status='rejected',reviewed_by=auth.uid(),
    reviewed_at=clock_timestamp(),reject_note='付款窗口已关闭，回填申请未提交'
    where order_id=new.id and status='pending';
  end if;
 end if;
 return new;
end;$function$
;