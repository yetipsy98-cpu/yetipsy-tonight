-- Record the amount actually collected for backdate orders; edited payable differences remain open for settlement.
CREATE OR REPLACE FUNCTION private.yt_pos_payment_capture()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
declare v_received numeric(12,2);
begin
 if new.source='future_pos' and new.payment_status='paid' and old.payment_status<>'paid' then
  v_received:=case when new.backdate_collected_at is not null
   then coalesce(new.backdate_collected_amount,new.amount_rm)
   else new.amount_rm end;
  if v_received>0 then
   insert into public.yt_pos_payment_entries(order_id,request_id,method,amount_rm,kind,received_at,business_day,actor_id)
   values(new.id,gen_random_uuid(),new.payment_method,v_received,'sale',new.paid_at,
    coalesce(new.pos_business_day,private.yt_business_day(new.created_at)),new.paid_by);
  end if;
 end if;
 return new;
end;
$function$;
