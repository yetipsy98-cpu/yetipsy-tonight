-- Keep privileged implementation outside the exposed public schema.
alter function public.yt_member_iou(text,jsonb,uuid) set schema freeflow_api;
revoke all on function freeflow_api.yt_member_iou(text,jsonb,uuid) from public,anon,authenticated;
grant execute on function freeflow_api.yt_member_iou(text,jsonb,uuid) to anon,authenticated;
create function public.yt_member_iou(p_action text,p_data jsonb default '{}',p_credential uuid default null)
returns jsonb language sql security invoker set search_path='' as $$
 select freeflow_api.yt_member_iou(p_action,p_data,p_credential)
$$;
revoke all on function public.yt_member_iou(text,jsonb,uuid) from public,anon,authenticated;
grant execute on function public.yt_member_iou(text,jsonb,uuid) to anon,authenticated;
