-- Runs the expire-parties function every night. Deploy the function first. It takes no input and only ever
-- deletes parties the database says are over, so it needs no key.
create extension if not exists pg_cron;
create extension if not exists pg_net;

select cron.schedule(
  'expire-parties',
  '17 9 * * *',
  $$ select net.http_post(
       url := 'https://pqhivowrzdzwxxfhclqn.supabase.co/functions/v1/expire-parties',
       body := '{}'::jsonb,
       timeout_milliseconds := 60000
     ) $$
);
