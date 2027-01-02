-- Keep the privileged projection in the private schema.
ALTER FUNCTION public.yt_freeflow_work_board() SET SCHEMA private;
REVOKE ALL ON FUNCTION private.yt_freeflow_work_board() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION private.yt_freeflow_work_board() TO authenticated;

CREATE FUNCTION public.yt_freeflow_work_board()
RETURNS jsonb
LANGUAGE sql
SECURITY INVOKER
SET search_path TO ''
AS $function$ SELECT private.yt_freeflow_work_board() $function$;
REVOKE ALL ON FUNCTION public.yt_freeflow_work_board() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.yt_freeflow_work_board() TO authenticated;
