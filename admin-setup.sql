-- Run ONLY after you have registered your own account and verified your email.
-- Replace the email below with the exact email used for your account.
-- Run this from Supabase SQL Editor as project owner.
update public.profiles
set role='admin', approval_status='approved', account_status='active'
where email='YOUR_ADMIN_EMAIL_HERE';
-- Confirm exactly one row was updated before continuing.
