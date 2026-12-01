-- Run after enabling pg_cron in Supabase Dashboard.
-- Bangladesh 10:00 AM = 04:00 UTC.
-- This schedule calls the settlement function using the database owner context.
select cron.schedule(
  'mamabari-daily-meal-settlement',
  '0 4 * * *',
  $$select public.settle_daily_meals((now() at time zone 'Asia/Dhaka')::date);$$
);
-- Check scheduled jobs:
-- select * from cron.job;
-- Check run history:
-- select * from cron.job_run_details order by start_time desc limit 20;
