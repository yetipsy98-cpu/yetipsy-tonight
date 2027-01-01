-- Synthetic records only. Run inside a transaction and roll back.
do $test$
declare
  token uuid:=gen_random_uuid();
  other_token uuid:=gen_random_uuid();
  guest uuid;
  member uuid;
  session_id uuid;
  product uuid;
  individual uuid:=gen_random_uuid();
  batch uuid:=gen_random_uuid();
begin
  select r.session_id,r.product_id into session_id,product from public.yt_freeflow_requests r
    where r.session_id is not null and r.product_id is not null limit 1;
  if session_id is null then raise exception 'test_fixture_missing';end if;
  insert into public.yt_freeflow_guests(token_hash) values(private.yt_play_hash(token)) returning id into guest;
  insert into public.yt_freeflow_guests(token_hash) values(private.yt_play_hash(other_token));
  insert into public.yt_freeflow_members(session_id,guest_id,status) values(session_id,guest,'closed') returning id into member;
  insert into public.yt_freeflow_requests(member_id,guest_id,session_id,product_id,item_name,request_id,status)
    values(member,guest,session_id,product,'Test',individual,'cancelled');
  insert into public.yt_freeflow_requests(submitted_member_id,session_id,product_id,item_name,request_id,status,is_group_order,batch_id)
    values(member,session_id,product,'Test',md5(batch::text||':1')::uuid,'cancelled',true,batch);
  if not (public.yt_freeflow_request_status(individual,token)->>'found')::boolean
    or not (public.yt_freeflow_request_status(batch,token)->>'found')::boolean
    or (public.yt_freeflow_request_status(individual,other_token)->>'found')::boolean
    or (public.yt_freeflow_request_status(gen_random_uuid(),token)->>'found')::boolean then
    raise exception 'request status ownership or lookup failed';
  end if;
end
$test$;
