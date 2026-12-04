CREATE OR REPLACE FUNCTION private.yt_pos_backdate_collect_adjustment(p_order uuid,p_amount numeric,p_method text,p_request uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO '' AS $function$
declare o public.yt_member_orders%rowtype;q public.yt_pos_order_backdate_requests%rowtype;
 payable numeric(12,2);due numeric(12,2);parts jsonb;existing jsonb;now_at timestamptz:=clock_timestamp();
begin
 if not (private.yt_pos_work_cashier() or private.yt_work_owner()) then raise exception 'cashier_only';end if;
 if p_request is null or p_amount is null or p_amount<=0 or p_amount<>round(p_amount,2)
  or p_method is null or p_method not in ('foodcourt','cash','duitnow','card','bank_transfer','other') then raise exception 'invalid_adjustment_payment';end if;
 select * into o from public.yt_member_orders where id=p_order and source='future_pos' for update;
 if not found then raise exception 'order_not_found';end if;
 if coalesce(o.order_no,'') not like 'TMP-%' or o.backdate_approval_status<>'rejected'
  or o.payment_status<>'unpaid' or o.backdate_collected_at is null
  or o.status not in ('pending','confirmed','fulfilled') then raise exception 'backdate_adjustment_not_available';end if;
 select * into q from public.yt_pos_order_backdate_requests where order_id=p_order for update;
 if not found or q.status<>'rejected' or q.request_action<>'backdate' then raise exception 'backdate_adjustment_not_available';end if;
 select value into existing from jsonb_array_elements(coalesce(o.backdate_collection_parts,'[]'::jsonb))
  where value->>'request_id'=p_request::text limit 1;
 if existing is not null then
  if abs(coalesce((existing->>'amount_rm')::numeric,0)-p_amount)>=0.01 or existing->>'method'<>p_method then raise exception 'request_conflict';end if;
  return jsonb_build_object('ok',true,'order_id',o.id,'collected_amount',o.backdate_collected_amount,'retried',true);
 end if;
 payable:=coalesce((private.yt_pos_cart_summary(p_order)->>'payable_rm')::numeric,o.amount_rm);
 due:=round(payable-coalesce(o.backdate_collected_amount,0),2);
 if due<=0 or abs(due-p_amount)>=0.01 then raise exception 'backdate_adjustment_not_due';end if;
 parts:=coalesce(o.backdate_collection_parts,'[]'::jsonb);
 if jsonb_typeof(parts)<>'array' then parts:='[]'::jsonb;end if;
 if jsonb_array_length(parts)=0 and coalesce(o.backdate_collected_amount,0)>0 then
  parts:=parts||jsonb_build_array(jsonb_build_object('request_id',gen_random_uuid(),
   'kind','sale','amount_rm',o.backdate_collected_amount,'method',o.backdate_collected_method,
   'actor_id',o.backdate_collected_by,'received_at',o.backdate_collected_at));
 end if;
 parts:=parts||jsonb_build_array(jsonb_build_object('request_id',p_request,'kind','sale','amount_rm',p_amount,
  'method',p_method,'actor_id',auth.uid(),'received_at',now_at));
 update public.yt_member_orders set backdate_collected_amount=coalesce(backdate_collected_amount,0)+p_amount,
  backdate_collection_parts=parts,backdate_collected_by=auth.uid(),backdate_collected_at=now_at,
  backdate_collected_method=p_method,updated_at=now_at where id=p_order;
 insert into public.yt_pos_order_events(order_id,actor_id,event_type,source,note)
 values(p_order,auth.uid(),'paid',case when private.yt_pos_work_cashier() then 'cashier' else 'staff' end,'回填差额暂收 '||p_amount::text||' · '||p_method);
 insert into public.audit_logs(actor_id,action,entity_type,entity_id,metadata)
 values(auth.uid(),'pos.backdate_adjustment_staged','pos_order',p_order,
  jsonb_build_object('amount_rm',p_amount,'method',p_method,'request_id',p_request,'new_collected_amount',coalesce(o.backdate_collected_amount,0)+p_amount));
 return jsonb_build_object('ok',true,'order_id',p_order,'order_no',o.order_no,
  'collected_amount',coalesce(o.backdate_collected_amount,0)+p_amount,'payable_amount',payable,'remaining_amount',round(payable-(coalesce(o.backdate_collected_amount,0)+p_amount),2));
end;$function$;
