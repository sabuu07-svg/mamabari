-- MAMABARI SATRABASH : run this whole file once in Supabase SQL Editor.
create extension if not exists pg_cron;

-- ===== helpers =====
create or replace function dhaka_now() returns timestamp language sql stable as $$ select now() at time zone 'Asia/Dhaka' $$;
create or replace function dhaka_today() returns date language sql stable as $$ select (now() at time zone 'Asia/Dhaka')::date $$;

-- ===== tables =====
create table profiles(
  id uuid primary key references auth.users(id) on delete restrict,
  full_name text not null check (length(trim(full_name)) between 2 and 80),
  room_number text not null check (length(trim(room_number)) between 1 and 10),
  class_name text not null check (length(trim(class_name)) between 1 and 30),
  email text not null,
  role text not null default 'resident' check (role in ('admin','resident')),
  approval_status text not null default 'pending' check (approval_status in ('pending','approved','rejected')),
  account_status text not null default 'active' check (account_status in ('active','suspended','archived')),
  created_at timestamptz default now(), updated_at timestamptz default now());

create or replace function is_admin() returns boolean language sql stable security definer set search_path=public as $$
  select exists(select 1 from profiles where id=auth.uid() and role='admin' and account_status='active') $$;

-- Public signup can only ever create a pending resident.
create or replace function handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
begin
  insert into profiles(id,full_name,room_number,class_name,email)
  values(new.id, coalesce(new.raw_user_meta_data->>'full_name','নামহীন'),
    coalesce(new.raw_user_meta_data->>'room_number','-'), coalesce(new.raw_user_meta_data->>'class_name','-'), new.email);
  insert into notifications(user_id,title,message)
    select id,'নতুন নিবন্ধন', coalesce(new.raw_user_meta_data->>'full_name','নতুন সদস্য')||' অনুমোদনের অপেক্ষায়' from profiles where role='admin';
  return new;
end $$;

create table meal_records(
  id uuid primary key default gen_random_uuid(),
  resident_id uuid not null references profiles(id),
  meal_date date not null,
  status text not null default 'off' check (status in ('on','off')),
  final_status text check (final_status in ('on','off')),
  charge_amount numeric(10,2) not null default 0,
  is_settled boolean not null default false,
  selected_at timestamptz default now(), finalized_at timestamptz, created_at timestamptz default now(),
  unique(resident_id, meal_date));

create table financial_transactions(
  id uuid primary key default gen_random_uuid(),
  resident_id uuid not null references profiles(id),
  transaction_type text not null check (transaction_type in ('deposit','meal_charge','adjustment')),
  amount numeric(10,2) not null,            -- signed: deposit +, charge -
  payment_method text check (payment_method in ('cash','bkash','nagad','other')),
  reference_id uuid, description text, admin_id uuid references profiles(id),
  created_at timestamptz default now(),
  check (transaction_type<>'deposit' or amount>0),
  check (transaction_type<>'meal_charge' or amount<0));
create unique index one_charge_per_meal on financial_transactions(reference_id) where transaction_type='meal_charge';
create index on financial_transactions(resident_id, created_at desc);

-- ledger is immutable
create or replace function block_ledger_change() returns trigger language plpgsql as $$ begin raise exception 'লেজার পরিবর্তনযোগ্য নয়'; end $$;
create trigger ft_immutable before update or delete on financial_transactions for each row execute function block_ledger_change();

create table rice_inventory(id int primary key default 1 check (id=1), total_stock numeric(10,2) not null default 0 check (total_stock>=0), updated_at timestamptz default now());
insert into rice_inventory(id) values(1);
create table rice_transactions(
  id uuid primary key default gen_random_uuid(),
  transaction_type text not null check (transaction_type in ('purchase','distribute','adjustment','consume')),
  quantity_kg numeric(10,2) not null check (quantity_kg<>0),
  resident_id uuid references profiles(id), admin_id uuid references profiles(id),
  description text, created_at timestamptz default now());
create table resident_rice_balances(
  id uuid primary key default gen_random_uuid(),
  resident_id uuid unique not null references profiles(id),
  allocated_kg numeric(10,2) not null default 0 check (allocated_kg>=0),
  consumed_kg numeric(10,2) not null default 0 check (consumed_kg>=0),
  updated_at timestamptz default now());
create table notifications(id uuid primary key default gen_random_uuid(), user_id uuid not null references profiles(id), title text not null, message text, is_read boolean default false, created_at timestamptz default now());
create table admin_audit_logs(id uuid primary key default gen_random_uuid(), admin_id uuid references profiles(id), action text not null, target_user_id uuid, details jsonb, created_at timestamptz default now());
create table daily_settlements(id uuid primary key default gen_random_uuid(), settlement_date date unique not null, total_residents int, total_on int, total_off int, total_charged numeric(10,2), processed_at timestamptz default now(), status text default 'done');
create table app_settings(key text primary key, value text);
insert into app_settings values('meal_price','40'),('cutoff_hour','10');

create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

-- ===== balance view (RLS applies to caller) =====
create view my_balance with (security_invoker=true) as
select resident_id, sum(amount) balance,
  coalesce(sum(amount) filter (where transaction_type='deposit'),0) deposits,
  coalesce(-sum(amount) filter (where transaction_type='meal_charge'),0) charges,
  greatest(-sum(amount),0) due
from financial_transactions group by resident_id;

-- ===== RPC functions =====
-- Resident meal choice: server-side Dhaka time enforces 12:00 AM - 10:00 AM for TODAY only.
create or replace function set_meal(p_status text) returns void language plpgsql security definer set search_path=public as $$
declare d date := dhaka_today(); cutoff int := (select value::int from app_settings where key='cutoff_hour'); p profiles;
begin
  if p_status not in ('on','off') then raise exception 'ভুল স্ট্যাটাস'; end if;
  select * into p from profiles where id=auth.uid();
  if p.approval_status<>'approved' or p.account_status<>'active' then raise exception 'অ্যাকাউন্ট সক্রিয় নয়'; end if;
  if extract(hour from dhaka_now()) >= cutoff then raise exception 'আজকের মিল পরিবর্তনের সময় শেষ'; end if;
  insert into meal_records(resident_id,meal_date,status) values(auth.uid(),d,p_status)
  on conflict(resident_id,meal_date) do update set status=excluded.status, selected_at=now() where meal_records.is_settled=false;
end $$;

-- Idempotent settlement: callable by pg_cron (no auth.uid) or an admin. Safe to run many times.
create or replace function settle_day(p_date date default dhaka_today()) returns json language plpgsql security definer set search_path=public as $$
declare price numeric := (select value::numeric from app_settings where key='meal_price');
        cutoff int := (select value::int from app_settings where key='cutoff_hour'); r record; n_on int:=0; n_off int:=0; n_res int;
begin
  if auth.uid() is not null and not is_admin() then raise exception 'অনুমতি নেই'; end if;
  if p_date=dhaka_today() and extract(hour from dhaka_now())<cutoff then raise exception 'সময় এখনও শেষ হয়নি'; end if;
  if p_date>dhaka_today() then raise exception 'ভবিষ্যতের তারিখ'; end if;
  -- missing selection = OFF
  insert into meal_records(resident_id,meal_date,status)
    select id,p_date,'off' from profiles where role='resident' and approval_status='approved' and account_status='active'
  on conflict do nothing;
  for r in select * from meal_records where meal_date=p_date and is_settled=false for update loop
    if r.status='on' then
      insert into financial_transactions(resident_id,transaction_type,amount,reference_id,description)
        values(r.resident_id,'meal_charge',-price,r.id,'মিল চার্জ '||p_date) on conflict do nothing;
      update meal_records set final_status='on',charge_amount=price,is_settled=true,finalized_at=now() where id=r.id;
      insert into notifications(user_id,title,message) values(r.resident_id,'মিল চার্জ','আজকের মিলের জন্য ৳'||price||' কাটা হয়েছে');
    else
      update meal_records set final_status='off',charge_amount=0,is_settled=true,finalized_at=now() where id=r.id;
    end if;
  end loop;
  select count(*) filter (where final_status='on'), count(*) filter (where final_status='off'), count(*) into n_on,n_off,n_res from meal_records where meal_date=p_date;
  insert into daily_settlements(settlement_date,total_residents,total_on,total_off,total_charged)
    values(p_date,n_res,n_on,n_off,n_on*price)
  on conflict(settlement_date) do update set total_residents=excluded.total_residents,total_on=excluded.total_on,total_off=excluded.total_off,total_charged=excluded.total_charged,processed_at=now();
  insert into notifications(user_id,title,message)
    select resident_id,'বকেয়া','আপনার বকেয়া ৳'||due from my_balance_all where due>0 and p_date=dhaka_today();
  return json_build_object('date',p_date,'on',n_on,'off',n_off,'charged',n_on*price);
end $$;

create view my_balance_all as select resident_id, greatest(-sum(amount),0) due from financial_transactions group by resident_id;
revoke all on my_balance_all from anon, authenticated;

create or replace function review_resident(p_id uuid, p_approve boolean) returns void language plpgsql security definer set search_path=public as $$
begin
  if not is_admin() then raise exception 'অনুমতি নেই'; end if;
  update profiles set approval_status=case when p_approve then 'approved' else 'rejected' end, updated_at=now() where id=p_id and role='resident';
  insert into admin_audit_logs(admin_id,action,target_user_id) values(auth.uid(),case when p_approve then 'approve' else 'reject' end,p_id);
  if p_approve then insert into notifications(user_id,title,message) values(p_id,'অ্যাকাউন্ট অনুমোদিত','আপনি এখন মিল সিস্টেম ব্যবহার করতে পারবেন'); end if;
end $$;

create or replace function add_deposit(p_id uuid, p_amount numeric, p_method text, p_txn text, p_note text) returns void language plpgsql security definer set search_path=public as $$
begin
  if not is_admin() then raise exception 'অনুমতি নেই'; end if;
  if p_amount is null or p_amount<=0 then raise exception 'টাকার পরিমাণ শূন্যের বেশি হতে হবে'; end if;
  insert into financial_transactions(resident_id,transaction_type,amount,payment_method,description,admin_id)
    values(p_id,'deposit',p_amount,p_method,concat_ws(' | ',nullif(p_txn,''),nullif(p_note,'')),auth.uid());
  insert into admin_audit_logs(admin_id,action,target_user_id,details) values(auth.uid(),'deposit',p_id,jsonb_build_object('amount',p_amount,'method',p_method));
  insert into notifications(user_id,title,message) values(p_id,'টাকা যোগ হয়েছে','৳'||p_amount||' জমা হয়েছে');
end $$;

-- Manual correction with mandatory reason (positive = credit, negative = debit)
create or replace function add_adjustment(p_id uuid, p_amount numeric, p_reason text) returns void language plpgsql security definer set search_path=public as $$
begin
  if not is_admin() then raise exception 'অনুমতি নেই'; end if;
  if length(trim(coalesce(p_reason,'')))<3 then raise exception 'কারণ লিখুন'; end if;
  insert into financial_transactions(resident_id,transaction_type,amount,description,admin_id) values(p_id,'adjustment',p_amount,p_reason,auth.uid());
  insert into admin_audit_logs(admin_id,action,target_user_id,details) values(auth.uid(),'adjustment',p_id,jsonb_build_object('amount',p_amount,'reason',p_reason));
end $$;

create or replace function add_rice_stock(p_kg numeric, p_note text) returns void language plpgsql security definer set search_path=public as $$
begin
  if not is_admin() then raise exception 'অনুমতি নেই'; end if;
  if p_kg<=0 then raise exception 'পরিমাণ শূন্যের বেশি হতে হবে'; end if;
  update rice_inventory set total_stock=total_stock+p_kg, updated_at=now() where id=1;
  insert into rice_transactions(transaction_type,quantity_kg,admin_id,description) values('purchase',p_kg,auth.uid(),p_note);
end $$;

-- Central stock down + resident balance up, one transaction. Negative stock blocked by CHECK.
create or replace function distribute_rice(p_id uuid, p_kg numeric, p_note text) returns void language plpgsql security definer set search_path=public as $$
begin
  if not is_admin() then raise exception 'অনুমতি নেই'; end if;
  if p_kg<=0 then raise exception 'পরিমাণ শূন্যের বেশি হতে হবে'; end if;
  perform 1 from rice_inventory where id=1 for update;
  if (select total_stock from rice_inventory where id=1) < p_kg then raise exception 'কেন্দ্রীয় স্টকে পর্যাপ্ত চাল নেই'; end if;
  update rice_inventory set total_stock=total_stock-p_kg, updated_at=now() where id=1;
  insert into resident_rice_balances(resident_id,allocated_kg) values(p_id,p_kg)
    on conflict(resident_id) do update set allocated_kg=resident_rice_balances.allocated_kg+p_kg, updated_at=now();
  insert into rice_transactions(transaction_type,quantity_kg,resident_id,admin_id,description) values('distribute',p_kg,p_id,auth.uid(),p_note);
  insert into notifications(user_id,title,message) values(p_id,'চাল বরাদ্দ',p_kg||' কেজি চাল বরাদ্দ হয়েছে');
end $$;

create or replace function admin_today() returns table(id uuid, full_name text, room_number text, class_name text, status text, balance numeric)
language sql stable security definer set search_path=public as $$
  select p.id,p.full_name,p.room_number,p.class_name,coalesce(m.status,'off'),coalesce((select sum(amount) from financial_transactions f where f.resident_id=p.id),0)
  from profiles p left join meal_records m on m.resident_id=p.id and m.meal_date=dhaka_today()
  where is_admin() and p.role='resident' and p.approval_status='approved' order by p.room_number, p.full_name $$;

-- ===== RLS =====
alter table profiles enable row level security; alter table meal_records enable row level security;
alter table financial_transactions enable row level security; alter table rice_inventory enable row level security;
alter table rice_transactions enable row level security; alter table resident_rice_balances enable row level security;
alter table notifications enable row level security; alter table admin_audit_logs enable row level security;
alter table daily_settlements enable row level security; alter table app_settings enable row level security;

-- No INSERT/UPDATE/DELETE policies on money, meals or rice: every write goes through the SECURITY DEFINER functions above.
create policy p_self on profiles for select using (id=auth.uid() or is_admin());
create policy p_admin_upd on profiles for update using (is_admin()) with check (is_admin());
create policy m_read on meal_records for select using (resident_id=auth.uid() or is_admin());
create policy f_read on financial_transactions for select using (resident_id=auth.uid() or is_admin());
create policy ri_read on rice_inventory for select using (is_admin());
create policy rt_read on rice_transactions for select using (resident_id=auth.uid() or is_admin());
create policy rb_read on resident_rice_balances for select using (resident_id=auth.uid() or is_admin());
create policy n_read on notifications for select using (user_id=auth.uid());
create policy n_upd on notifications for update using (user_id=auth.uid()) with check (user_id=auth.uid());
create policy a_read on admin_audit_logs for select using (is_admin());
create policy ds_read on daily_settlements for select using (is_admin());
create policy as_read on app_settings for select using (true);

-- Stop residents editing role/status through any future update path
create or replace function lock_profile_fields() returns trigger language plpgsql as $$
begin if not is_admin() and (new.role<>old.role or new.approval_status<>old.approval_status or new.account_status<>old.account_status) then raise exception 'নিষিদ্ধ'; end if; return new; end $$;
create trigger lock_profile before update on profiles for each row execute function lock_profile_fields();

revoke execute on function settle_day(date) from public, anon;
grant execute on function settle_day(date) to authenticated;  -- non-admins are rejected inside (auth.uid() not null and not admin)

-- ===== Realtime =====
alter publication supabase_realtime add table meal_records, financial_transactions, resident_rice_balances, rice_inventory, notifications, profiles;

-- ===== Scheduled settlement: 10:00 Asia/Dhaka = 04:00 UTC =====
select cron.schedule('mamabari-settle','0 4 * * *',$$select settle_day()$$);

-- ===== First admin (run AFTER that person registers; replace email) =====
-- update profiles set role='admin', approval_status='approved' where email='you@example.com';
