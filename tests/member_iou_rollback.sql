begin;
do $test$
declare a uuid;b uuid;v jsonb;idv text;sig text:='data:image/png;base64,'||repeat('A',120);denied boolean:=false;
begin
 select auth_user_id into a from public.pin_accounts order by auth_user_id limit 1;
 select auth_user_id into b from public.pin_accounts where auth_user_id<>a order by auth_user_id limit 1;
 if a is null or b is null then raise exception 'test_members_missing';end if;
 perform set_config('request.jwt.claim.sub',a::text,true);
 v:=public.yt_member_iou('create',jsonb_build_object('target_user',b,'quantity',3,'reason','rollback test','signature',sig,'share',true,'photo_allowed',false),null);
 idv:=v->>'id';
 if v->>'status'<>'pending' then raise exception 'create_failed';end if;
 begin perform public.yt_member_iou('accept',jsonb_build_object('id',idv,'signature',sig),null); exception when others then if sqlerrm='iou_not_allowed' then denied:=true;else raise;end if;end;
 if not denied then raise exception 'authorization_failed';end if;
 perform set_config('request.jwt.claim.sub',b::text,true);
 v:=public.yt_member_iou('accept',jsonb_build_object('id',idv,'signature',sig,'share',true),null);
 if v->>'status'<>'active' then raise exception 'accept_failed';end if;
 perform set_config('request.jwt.claim.sub',a::text,true);
 perform public.yt_member_iou('settle',jsonb_build_object('id',idv,'quantity',2),null);
 perform set_config('request.jwt.claim.sub',b::text,true);
 v:=public.yt_member_iou('settle_decide',jsonb_build_object('id',idv,'accept',true),null);
 if (v->>'remaining')::int<>1 then raise exception 'settle_failed';end if;
 v:=public.yt_member_iou('get',jsonb_build_object('id',idv),null);
 if v->>'creditor_signature' is null then raise exception 'signature_missing';end if;
end $test$;
rollback;
