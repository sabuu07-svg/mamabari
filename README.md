# MAMABARI SATRABASH

বাংলা মেস মিল ম্যানেজমেন্ট ওয়েব অ্যাপ। Supabase + HTML/CSS/JavaScript.

## 1. Supabase setup
1. Open your Supabase project.
2. Go to SQL Editor → New query.
3. Paste and run `supabase/schema.sql`.
4. Register your own account from the website.
5. Verify email if email confirmation is enabled.
6. In SQL Editor, edit `supabase/admin-setup.sql`, replace `YOUR_ADMIN_EMAIL_HERE` with your exact email, then run it.
7. Enable `pg_cron` from Database → Extensions (if available on your plan), then run `supabase/cron.sql`.

## 2. Configure
`config.js` already contains the Supabase project URL and browser-safe publishable key supplied by the project owner. Publishable keys are intended for frontend use. Never add a service role or secret key to browser files or GitHub.

## 3. Run locally
This is a static site. Open `index.html` using a local static server (recommended: VS Code Live Server). Or deploy the folder to Vercel.

## 4. Vercel
Import the GitHub repository. For this static HTML version no build command is required; set the output directory to `.` if Vercel asks.

## 5. Important operational notes
- Meal choices can be changed between 00:00 and 10:00 Asia/Dhaka.
- Unselected meals default to OFF when settlement runs.
- The settlement function is idempotent and charges only unsettled ON records.
- Cron schedule: 04:00 UTC = 10:00 Bangladesh time.
- If pg_cron is unavailable, use a trusted external scheduler to call a protected server-side function. Do not expose database secrets in the browser.
- Admin account is promoted manually with `admin-setup.sql`.
- Test the complete flow with test users before relying on real financial records.

## 6. Limitations in this initial build
- Supabase email confirmation and password recovery redirect URLs must be configured in Authentication → URL Configuration.
- Supabase Free projects may pause after inactivity and have usage limits.
- The interface currently supports resident approval, meal, deposit and rice allocation workflows. Some advanced features such as edit resident profile, consumption entry, detailed export filters and admin override workflow need a later extension.
- No service-role key is used by the frontend.
