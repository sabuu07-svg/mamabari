-- MAMABARI SATRABASH — Supabase SQL setup
-- Run this entire file in Supabase SQL Editor using the project owner account.
create extension if not exists pgcrypto;
create table if not exists public.profiles(
 id uuid primary key references auth.users(id) on delete restrict,
 full_name text not null, room_number text not null, class_name text not null,
 email text, role text not null default 'resident' check(role in ('resident','admin')),
 approval_status text not null default 'pending' check(approval_status in ('pending','approved','rejected')),
 account_status text not null default 'active' check(account_status in ('active','suspended','archived')),
 created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);
create unique index if not exists profiles_active_room_unique on public.profiles(room_number) where account_status='active';
create table if not exists public.meal_records(
 id uuid primary key default gen_random_uuid(),
 resident_id uuid not null references public.profiles(id),
 meal_date date not null,
 status text not null default 'off' check(status in ('on','off')),
 charge_amount numeric(12,2) not null default 0 check(charge_amount>=0),
 is_settled boolean not null default false,
 selected_at timestamptz, finalized_at timestamptz,
 created_at timestamptz not null default now(),
 unique(resident_id,meal_date)
);
create table if not exists public.financial_transactions(
 id uuid primary key default gen_random_uuid(),
 resident_id uuid not null references public.profiles(id),
 transaction_type text not null check(transaction_type in ('deposit','meal_charge','adjustment')),
 amount numeric(12,2) not null check(amount>0),
 payment_method text, reference_id text, description text,
 admin_id uuid references public.profiles(id), created_at timestamptz not null default now()
);
create table if not exists public.rice_inventory(
 id int primary key default 1 check(id=1),
 total_stock numeric(12,3) not null default 0 check(total_stock>=0),
 updated_at timestamptz not null default now()
);
insert into public.rice_inventory(id,total_stock) values(1,0) on conflict(id) do nothing;
create table if not exists public.resident_rice_balances(
 resident_id uuid primary key references public.profiles(id),
 allocated_kg numeric(12,3) not null default 0 check(allocated_kg>=0),
 consumed_kg numeric(12,3) not null default 0 check(consumed_kg>=0 and consumed_kg<=allocated_kg),
 updated_at timestamptz not null default now()
);
create table if not exists public.rice_transactions(
 id uuid primary key default gen_random_uuid(),
 transaction_type text not null check(transaction_type in ('stock_in','allocation','consumption','adjustment')),
 quantity_kg numeric(12,3) not null check(quantity_kg>0),
 resident_id uuid references public.profiles(id),
 admin_id uuid references public.profiles(id),
 description text, created_at timestamptz not null default now()
);
create table if not exists public.notifications(
 id uuid primary key default gen_random_uuid(), user_id uuid not null references public.profiles(id),
 title text not null, message text not null, is_read boolean not null default false, created_at timestamptz not null default now()
);
create table if not exists public.admin_audit_logs(
 id uuid primary key default gen_random_uuid(), admin_id uuid references public.profiles(id),
 action text not null, target_user_id uuid references public.profiles(id), details jsonb,
 created_at timestamptz not null default now()
);
create table if not exists public.daily_settlements(
 id uuid primary key default gen_random_uuid(), settlement_date date not null unique,
 total_residents int not null default 0, total_on int not null default 0,
 total_off int not null default 0, total_charged numeric(12,2) not null default 0,
 processed_at timestamptz, status text not null default 'processing'
);
create index if not exists meal_records_date_idx on public.meal_records(meal_date);
create index if not exists financial_resident_idx on public.financial_transactions(resident_id,created_at desc);
create index if not exists rice_resident_idx on public.rice_transactions(resident_id,created_at desc);

create or replace function public.is_admin()
returns boolean language sql stable security definer set search_path=public
as $$ select exists(select 1 from public.profiles where id=auth.uid() and role='admin' and approval_status='approved' and account_status='active'); $$;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
 insert into public.profiles(id,full_name,room_number,class_name,email)
 values(new.id,coalesce(new.raw_user_meta_data->>'full_name','নতুন আবাসিক'),
 coalesce(new.raw_user_meta_data->>'room_number','নির্ধারিত নয়'),
 coalesce(new.raw_user_meta_data->>'class_name','নির্ধারিত নয়'),new.email);
 insert into public.resident_rice_balances(resident_id) values(new.id) on conflict do nothing;
 return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute procedure public.handle_new_user();

create or replace function public.my_account_summary()
returns jsonb language plpgsql stable security definer set search_path=public
as $$
declare uid uuid:=auth.uid(); dep numeric; charges numeric; adj numeric; bal numeric; meals int;
begin
 if uid is null then raise exception 'লগইন করুন'; end if;
 select coalesce(sum(amount),0) into dep from public.financial_transactions where resident_id=uid and transaction_type='deposit';
 select coalesce(sum(amount),0) into charges from public.financial_transactions where resident_id=uid and transaction_type='meal_charge';
 select coalesce(sum(amount),0) into adj from public.financial_transactions where resident_id=uid and transaction_type='adjustment';
 select count(*) into meals from public.meal_records where resident_id=uid and is_settled and status='on';
 bal:=dep-charges+adj;
 return jsonb_build_object('balance',bal,'total_deposits',dep,'total_charges',charges,'due',greatest(0,-bal),'charged_meals',meals);
end $$;

create or replace function public.set_my_meal(p_status text)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare uid uuid:=auth.uid(); dhaka_now timestamp; d date; result public.meal_records;
begin
 if uid is null then raise exception 'লগইন করুন'; end if;
 if p_status not in ('on','off') then raise exception 'সঠিক মিল নির্বাচন করুন'; end if;
 if not exists(select 1 from public.profiles where id=uid and approval_status='approved' and account_status='active') then raise exception 'অ্যাকাউন্ট অনুমোদিত নয়'; end if;
 dhaka_now:=now() at time zone 'Asia/Dhaka'; d:=dhaka_now::date;
 if dhaka_now::time < time '00:00' or dhaka_now::time >= time '10:00' then raise exception 'মিল নির্বাচনের সময় শেষ'; end if;
 insert into public.meal_records(resident_id,meal_date,status,selected_at)
 values(uid,d,p_status,now())
 on conflict(resident_id,meal_date) do update set status=excluded.status,selected_at=now()
 where meal_records.is_settled=false;
 select * into result from public.meal_records where resident_id=uid and meal_date=d;
 if result.is_settled then raise exception 'আজকের মিলের হিসাব ইতোমধ্যে চূড়ান্ত'; end if;
 return jsonb_build_object('status',result.status,'meal_date',result.meal_date);
end $$;

create or replace function public.admin_approve_resident(p_resident_id uuid)
returns void language plpgsql security definer set search_path=public
as $$
begin
 if not public.is_admin() then raise exception 'অনুমতি নেই'; end if;
 update public.profiles set approval_status='approved',updated_at=now() where id=p_resident_id;
 insert into public.admin_audit_logs(admin_id,action,target_user_id) values(auth.uid(),'approve_resident',p_resident_id);
 insert into public.notifications(user_id,title,message) values(p_resident_id,'অ্যাকাউন্ট অনুমোদিত','আপনার মেস অ্যাকাউন্ট অনুমোদিত হয়েছে।');
end $$;

create or replace function public.admin_add_deposit(p_resident_id uuid,p_amount numeric,p_method text,p_note text default null)
returns void language plpgsql security definer set search_path=public
as $$
begin
 if not public.is_admin() then raise exception 'অনুমতি নেই'; end if;
 if p_amount<=0 then raise exception 'টাকার পরিমাণ সঠিক নয়'; end if;
 insert into public.financial_transactions(resident_id,transaction_type,amount,payment_method,description,admin_id)
 values(p_resident_id,'deposit',p_amount,p_method,coalesce(p_note,'অ্যাডমিন কর্তৃক টাকা জমা'),auth.uid());
 insert into public.admin_audit_logs(admin_id,action,target_user_id,details) values(auth.uid(),'add_deposit',p_resident_id,jsonb_build_object('amount',p_amount,'method',p_method));
 insert into public.notifications(user_id,title,message) values(p_resident_id,'টাকা জমা হয়েছে','আপনার অ্যাকাউন্টে ৳'||p_amount||' যোগ হয়েছে।');
end $$;

create or replace function public.admin_add_rice_stock(p_quantity numeric,p_note text default null)
returns void language plpgsql security definer set search_path=public
as $$
begin
 if not public.is_admin() then raise exception 'অনুমতি নেই'; end if;
 if p_quantity<=0 then raise exception 'পরিমাণ সঠিক নয়'; end if;
 update public.rice_inventory set total_stock=total_stock+p_quantity,updated_at=now() where id=1;
 insert into public.rice_transactions(transaction_type,quantity_kg,admin_id,description) values('stock_in',p_quantity,auth.uid(),coalesce(p_note,'মেসের চাল স্টকে যোগ'));
 insert into public.admin_audit_logs(admin_id,action,details) values(auth.uid(),'rice_stock_in',jsonb_build_object('kg',p_quantity));
end $$;

create or replace function public.admin_allocate_rice(p_resident_id uuid,p_quantity numeric,p_note text default null)
returns void language plpgsql security definer set search_path=public
as $$
begin
 if not public.is_admin() then raise exception 'অনুমতি নেই'; end if;
 if p_quantity<=0 then raise exception 'পরিমাণ সঠিক নয়'; end if;
 update public.rice_inventory set total_stock=total_stock-p_quantity,updated_at=now() where id=1 and total_stock>=p_quantity;
 if not found then raise exception 'মেসে পর্যাপ্ত চাল নেই'; end if;
 insert into public.resident_rice_balances(resident_id) values(p_resident_id) on conflict do nothing;
 update public.resident_rice_balances set allocated_kg=allocated_kg+p_quantity,updated_at=now() where resident_id=p_resident_id;
 insert into public.rice_transactions(transaction_type,quantity_kg,resident_id,admin_id,description) values('allocation',p_quantity,p_resident_id,auth.uid(),coalesce(p_note,'আবাসিককে চাল বরাদ্দ'));
 insert into public.rice_transactions(transaction_type,quantity_kg,admin_id,description) values('allocation',p_quantity,auth.uid(),'আবাসিককে চাল বরাদ্দ: '||p_resident_id::text);
end $$;

create or replace function public.settle_daily_meals(p_date date default null)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare d date; n int; on_count int; off_count int; total numeric;
begin
 if not public.is_admin() and auth.uid() is not null then raise exception 'অনুমতি নেই'; end if;
 d:=coalesce(p_date,(now() at time zone 'Asia/Dhaka')::date);
 if d>(now() at time zone 'Asia/Dhaka')::date then raise exception 'ভবিষ্যতের তারিখ নয়'; end if;
 insert into public.daily_settlements(settlement_date,status) values(d,'processing') on conflict(settlement_date) do nothing;
 if exists(select 1 from public.daily_settlements where settlement_date=d and status='completed') then return jsonb_build_object('status','already_completed','date',d); end if;
 -- Missing choice defaults to OFF; only explicitly ON records are charged.
 insert into public.meal_records(resident_id,meal_date,status,charge_amount,is_settled,finalized_at)
 select p.id,d,'off',0,true,now() from public.profiles p
 where p.role='resident' and p.approval_status='approved' and p.account_status='active'
 on conflict(resident_id,meal_date) do nothing;
 -- Charge only ON rows not previously settled; transaction + settled flag are atomic.
 with pending as (
  select id,resident_id from public.meal_records where meal_date=d and status='on' and is_settled=false for update
 ), ins as (
  insert into public.financial_transactions(resident_id,transaction_type,amount,description)
  select resident_id,'meal_charge',40,'দৈনিক মিল চার্জ — '||d::text from pending
  returning resident_id
 )
 update public.meal_records m set charge_amount=40,is_settled=true,finalized_at=now()
 where m.meal_date=d and m.status='on' and m.is_settled=false;
 update public.meal_records set is_settled=true,charge_amount=0,finalized_at=now()
 where meal_date=d and status='off' and is_settled=false;
 select count(*),count(*) filter(where status='on'),count(*) filter(where status='off'),coalesce(sum(charge_amount),0)
 into n,on_count,off_count,total from public.meal_records where meal_date=d;
 update public.daily_settlements set total_residents=n,total_on=on_count,total_off=off_count,total_charged=total,processed_at=now(),status='completed' where settlement_date=d;
 return jsonb_build_object('date',d,'residents',n,'on',on_count,'off',off_count,'charged',total,'status','completed');
end $$;

-- RLS
alter table public.profiles enable row level security;
alter table public.meal_records enable row level security;
alter table public.financial_transactions enable row level security;
alter table public.rice_inventory enable row level security;
alter table public.resident_rice_balances enable row level security;
alter table public.rice_transactions enable row level security;
alter table public.notifications enable row level security;
alter table public.admin_audit_logs enable row level security;
alter table public.daily_settlements enable row level security;

drop policy if exists "profiles self or admin read" on public.profiles;
create policy "profiles self or admin read" on public.profiles for select to authenticated using(id=auth.uid() or public.is_admin());
drop policy if exists "profile self update limited" on public.profiles;
create policy "profile self update limited" on public.profiles for update to authenticated using(id=auth.uid()) with check(id=auth.uid() and role='resident');
drop policy if exists "meal self or admin read" on public.meal_records;
create policy "meal self or admin read" on public.meal_records for select to authenticated using(resident_id=auth.uid() or public.is_admin());
drop policy if exists "transactions self or admin read" on public.financial_transactions;
create policy "transactions self or admin read" on public.financial_transactions for select to authenticated using(resident_id=auth.uid() or public.is_admin());
drop policy if exists "rice balance self or admin read" on public.resident_rice_balances;
create policy "rice balance self or admin read" on public.resident_rice_balances for select to authenticated using(resident_id=auth.uid() or public.is_admin());
drop policy if exists "rice transactions self or admin read" on public.rice_transactions;
create policy "rice transactions self or admin read" on public.rice_transactions for select to authenticated using(resident_id=auth.uid() or public.is_admin() or (resident_id is null and public.is_admin()));
drop policy if exists "rice inventory authenticated read" on public.rice_inventory;
create policy "rice inventory authenticated read" on public.rice_inventory for select to authenticated using(true);
drop policy if exists "notifications own or admin read" on public.notifications;
create policy "notifications own or admin read" on public.notifications for select to authenticated using(user_id=auth.uid() or public.is_admin());
drop policy if exists "notifications own update" on public.notifications;
create policy "notifications own update" on public.notifications for update to authenticated using(user_id=auth.uid()) with check(user_id=auth.uid());
drop policy if exists "audit admin only" on public.admin_audit_logs;
create policy "audit admin only" on public.admin_audit_logs for select to authenticated using(public.is_admin());
drop policy if exists "settlement admin read" on public.daily_settlements;
create policy "settlement admin read" on public.daily_settlements for select to authenticated using(public.is_admin());

-- Grant RPC execution to authenticated users; admin RPCs verify role internally.
grant execute on function public.my_account_summary() to authenticated;
grant execute on function public.set_my_meal(text) to authenticated;
grant execute on function public.admin_approve_resident(uuid) to authenticated;
grant execute on function public.admin_add_deposit(uuid,numeric,text,text) to authenticated;
grant execute on function public.admin_add_rice_stock(numeric,text) to authenticated;
grant execute on function public.admin_allocate_rice(uuid,numeric,text) to authenticated;
grant execute on function public.settle_daily_meals(date) to authenticated;

-- Enable Realtime for client-visible tables (ignore duplicate publication membership).
do $$ begin
 alter publication supabase_realtime add table public.meal_records;
exception when duplicate_object then null; when undefined_object then null; end $$;
do $$ begin
 alter publication supabase_realtime add table public.financial_transactions;
exception when duplicate_object then null; when undefined_object then null; end $$;
do $$ begin
 alter publication supabase_realtime add table public.rice_transactions;
exception when duplicate_object then null; when undefined_object then null; end $$;
do $$ begin
 alter publication supabase_realtime add table public.profiles;
exception when duplicate_object then null; when undefined_object then null; end $$;
do $$ begin
 alter publication supabase_realtime add table public.notifications;
exception when duplicate_object then null; when undefined_object then null; end $$;
