-- The detail's most recent visit is relative to the selected report period.
do $$
declare body text;
begin
 select pg_get_functiondef('private.yt_freeflow_return_report(date,date,integer)'::regprocedure) into body;
 if position('''last'',last_day' in body)=0 then raise exception 'return_report_definition_changed';end if;
 execute replace(body,'''last'',last_day','''last'',last_in');
end $$;
