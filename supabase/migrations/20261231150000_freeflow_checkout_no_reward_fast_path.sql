-- The draft lock is already held by this function before creating the order.
-- Avoid loading and locking the reward attachment pipeline when the draft has
-- no reward to attach. Pending/chosen/attached holds still use the full path.
do $migration$
declare definition text; old_fragment text; new_fragment text;
begin
 select pg_get_functiondef('private.yt_pos_create_order_with_rewards(uuid,text,text,jsonb,text,uuid)'::regprocedure) into definition;
 old_fragment := $old$detail:=private.yt_pos_preorder_attach(p_draft,(data->>'id')::uuid);$old$;
 new_fragment := $new$
 if exists(select 1 from public.yt_pos_preorder_holds
   where draft_id=p_draft and operator_id=auth.uid() and state in ('pending','chosen','attached')) then
  detail:=private.yt_pos_preorder_attach(p_draft,(data->>'id')::uuid);
 else
  detail:=jsonb_build_object('attached',0,'discount_rm',0,
    'payable_rm',coalesce((data->>'amount_rm')::numeric,0),'idempotent',false);
 end if;$new$;
 if position(old_fragment in definition)=0 then raise exception 'checkout_function_changed'; end if;
 execute replace(definition,old_fragment,new_fragment);
end $migration$;
