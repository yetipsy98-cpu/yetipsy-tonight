-- Keep the KDS signal worker's own cron history bounded. Other jobs are untouched.
select cron.alter_job(
 job_id := (select jobid from cron.job where jobname='yt-kds-flush-signals'),
 schedule := '10 seconds'
);
select cron.schedule('yt-kds-prune-signal-history','17 * * * *',
 $job$delete from cron.job_run_details
       where jobid in (select jobid from cron.job where jobname='yt-kds-flush-signals')
         and end_time < now() - interval '3 hours'$job$);
