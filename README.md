# মামাবাড়ি ছাত্রাবাস — Hostel Meal Management

Static frontend (`index.html`) + Supabase (Postgres, Auth, Realtime). **Nothing here has been run against a live Supabase project yet — follow "Test" below before trusting it.**

## Deploy
1. Create a project at supabase.com.
2. SQL Editor → paste and run `supabase/schema.sql` (tables, RLS, functions, realtime, cron). If `pg_cron` errors, enable it under Database → Extensions and re-run the last `cron.schedule` line.
3. Auth → Providers → Email: enable. For testing, turn off "Confirm email" if you like.
4. Your project URL and publishable key are already in `config.js` (local use) and `.env.example`. Never use the secret/service_role key or DB password anywhere in this project.
5. Register in the app, then make yourself admin in SQL Editor:
   `update profiles set role='admin', approval_status='approved' where email='you@example.com';`
6. Push to GitHub → Vercel → Import. Framework: Other. In Settings → Environment Variables add `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY` (values in `.env.example`). `vercel.json` already sets the build (`npm run build` → `dist`). Deploy.
7. Supabase → Auth → URL Configuration: set Site URL to your Vercel URL (needed for password-reset links).
8. Verify the schedule: SQL Editor → `select * from cron.job;` then, the next day after 10:00 AM, `select * from cron.job_run_details order by start_time desc limit 5;`.

## Security model
- RLS is on every table; residents can only SELECT their own rows. No INSERT/UPDATE policies exist for meals, money or rice, so all writes go through `SECURITY DEFINER` functions (`set_meal`, `settle_day`, `add_deposit`, `add_adjustment`, `distribute_rice`, `add_rice_stock`, `review_resident`) that check `is_admin()` / the Dhaka-time cutoff on the server.
- `financial_transactions` is append-only (trigger blocks update/delete). One meal can be charged once (unique index on `reference_id`).
- A trigger stops non-admins changing role/approval/status; the signup trigger always creates a pending `resident`.

## Settlement
`pg_cron` runs `settle_day()` at 04:00 UTC = 10:00 Asia/Dhaka. Missing selections become OFF; ON residents get one −৳40 ledger row. It is idempotent. Admins can run it manually from "আজকের মিল". Check `cron.job_run_details` to confirm it fires.

## Test checklist
Register → approve → ON/OFF before 10:00 → try after 10:00 (must fail) → deposit → manual settle twice (no double charge) → add stock, distribute rice (stock and resident balance both change) → open a second browser as a resident and confirm no access to other residents' rows.

## Not built yet
Reports/Chart.js/CSV, audit-log page, resident edit/suspend UI, adjustment UI (the `add_adjustment` function exists), low-stock/failed-settlement alerts, admin overrides of a resident's meal.
