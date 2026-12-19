-- Applied to the nyansatek-misc Supabase project (migration "biz_apps_core").
-- Kept here as the record of what changed.
--
-- One shared, multi-tenant backend for the NYANSATEK business apps that grew out of the
-- template apps: Accounts, Hotel & Lodge, Church & Association, Clinic, Gym, Pharmacy and Transport.
-- Every business is a biz_orgs row tagged with its app; its data lives in biz_records as
-- (table, id, json) rows, which is exactly how the apps keep their data in memory.
-- An app can later move to its own Supabase project by copying the rows where app = '<app>'.

create table if not exists public.biz_orgs (
  id uuid primary key default gen_random_uuid(),
  app text not null check (app in ('accounts','hotel','church','clinic','gym','pharmacy','transport')),
  name text not null,
  plan_key text not null default 'standard',
  status text not null default 'active' check (status in ('active','trial','suspended','cancelled')),
  paid_through_date date,
  created_by uuid,
  external_refs jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists biz_orgs_app_idx on public.biz_orgs (app);

create table if not exists public.biz_members (
  org_id uuid not null references public.biz_orgs(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  app text not null,
  role text not null,                       -- the app's own role name, e.g. 'Accountant'
  is_owner boolean not null default false,  -- the owner manages users and the plan
  display_name text,
  email text,
  username text,                            -- staff sign in with this; owners with their email
  active boolean not null default true,
  must_change_password boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (org_id, user_id)
);
create unique index if not exists biz_members_username_idx on public.biz_members (app, lower(username)) where username is not null;
create index if not exists biz_members_user_idx on public.biz_members (user_id);

-- payment details the browser must never see (no RLS policies on purpose)
create table if not exists public.biz_billing (
  org_id uuid primary key references public.biz_orgs(id) on delete cascade,
  plan_cycle text,
  payment_channel text check (payment_channel in ('card','momo')),
  paystack_authorization_code text,
  paystack_subscription_code text,
  momo_phone text,
  momo_provider text,
  sales_agent_id uuid,
  signup_reference text,
  contact_email text,
  contact_phone text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create sequence if not exists public.biz_rev_seq;
create table if not exists public.biz_records (
  org_id uuid not null references public.biz_orgs(id) on delete cascade,
  tbl text not null check (length(tbl) between 1 and 40),
  id text not null check (length(id) between 1 and 80),
  data jsonb not null default '{}'::jsonb,
  deleted boolean not null default false,
  rev bigint not null default nextval('public.biz_rev_seq'),
  updated_at timestamptz not null default now(),
  updated_by uuid,
  primary key (org_id, tbl, id)
);
create index if not exists biz_records_rev_idx on public.biz_records (org_id, rev);

-- ---------- helpers ----------
create or replace function public.biz_is_member(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.biz_members m where m.org_id = p_org and m.user_id = auth.uid() and m.active)
$$;
create or replace function public.biz_is_owner(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.biz_members m where m.org_id = p_org and m.user_id = auth.uid() and m.active and m.is_owner)
$$;
-- a paid plan stays usable for 7 days after its paid-through date
create or replace function public.biz_org_usable(p_org uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.biz_orgs o where o.id = p_org and o.status in ('active','trial')
                 and (o.paid_through_date is null or o.paid_through_date >= current_date - 7))
$$;

-- every write gets a new revision number, so other devices can fetch only what changed
create or replace function public.biz_records_stamp() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_app text; dr numeric; cr numeric;
begin
  new.rev := nextval('public.biz_rev_seq');
  new.updated_at := now();
  new.updated_by := auth.uid();
  -- the ledger must always balance: a journal entry's debits equal its credits
  if new.tbl = 'journal' and not new.deleted then
    select app into v_app from public.biz_orgs where id = new.org_id;
    if v_app = 'accounts' then
      select coalesce(sum(coalesce((l->>'debit')::numeric,0)),0), coalesce(sum(coalesce((l->>'credit')::numeric,0)),0)
        into dr, cr from jsonb_array_elements(coalesce(new.data->'lines','[]'::jsonb)) l;
      if round(dr,2) <> round(cr,2) then raise exception 'Journal entry % does not balance (debits %, credits %)', new.data->>'ref', dr, cr; end if;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_biz_records_stamp on public.biz_records;
create trigger trg_biz_records_stamp before insert or update on public.biz_records
  for each row execute function public.biz_records_stamp();

-- ---------- row level security ----------
alter table public.biz_orgs enable row level security;
alter table public.biz_members enable row level security;
alter table public.biz_billing enable row level security;
alter table public.biz_records enable row level security;

drop policy if exists biz_orgs_read on public.biz_orgs;
create policy biz_orgs_read on public.biz_orgs for select to authenticated using (public.biz_is_member(id));
drop policy if exists biz_members_read on public.biz_members;
create policy biz_members_read on public.biz_members for select to authenticated using (public.biz_is_member(org_id));
drop policy if exists biz_records_read on public.biz_records;
create policy biz_records_read on public.biz_records for select to authenticated using (public.biz_is_member(org_id));
drop policy if exists biz_records_insert on public.biz_records;
create policy biz_records_insert on public.biz_records for insert to authenticated
  with check (public.biz_is_member(org_id) and public.biz_org_usable(org_id));
drop policy if exists biz_records_update on public.biz_records;
create policy biz_records_update on public.biz_records for update to authenticated
  using (public.biz_is_member(org_id) and public.biz_org_usable(org_id))
  with check (public.biz_is_member(org_id) and public.biz_org_usable(org_id));

revoke all on public.biz_orgs, public.biz_members, public.biz_billing, public.biz_records from anon, authenticated;
grant select on public.biz_orgs, public.biz_members to authenticated;
grant select, insert, update on public.biz_records to authenticated;
grant all on public.biz_orgs, public.biz_members, public.biz_billing, public.biz_records to service_role;
grant usage on sequence public.biz_rev_seq to authenticated, service_role;

-- ---------- what the app calls ----------
-- the businesses this login belongs to, for one app
create or replace function public.biz_my_orgs(p_app text)
returns table (id uuid, name text, role text, is_owner boolean, status text, paid_through_date date,
               plan_key text, usable boolean, must_change_password boolean, display_name text)
language sql stable security definer set search_path = '' as $$
  select o.id, o.name, m.role, m.is_owner, o.status, o.paid_through_date, o.plan_key,
         public.biz_org_usable(o.id), m.must_change_password, m.display_name
  from public.biz_members m join public.biz_orgs o on o.id = m.org_id
  where m.user_id = auth.uid() and m.active and o.app = p_app
  order by o.created_at
$$;

-- after a staff member sets their own password
create or replace function public.biz_password_changed()
returns void language sql security definer set search_path = '' as $$
  update public.biz_members set must_change_password = false where user_id = auth.uid()
$$;

revoke all on function public.biz_is_member(uuid), public.biz_is_owner(uuid), public.biz_org_usable(uuid),
  public.biz_my_orgs(text), public.biz_password_changed(), public.biz_records_stamp() from public, anon;
grant execute on function public.biz_is_member(uuid), public.biz_is_owner(uuid), public.biz_org_usable(uuid),
  public.biz_my_orgs(text), public.biz_password_changed() to authenticated;
