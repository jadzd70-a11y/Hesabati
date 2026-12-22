-- Lab base schema: mirrors Supabase production layout at 2026-12-06
-- (roles, auth.uid(), devices/ops/keyrings with the ORIGINAL "for all" policies)
-- Local PostgreSQL only. Never applied to Supabase.

do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin;
  end if;
end $$;

create schema if not exists auth;

create table auth.users (
  id uuid primary key,
  email text unique,
  created_at timestamptz default now()
);

create or replace function auth.uid() returns uuid
language sql stable as $$
  select nullif(
           (nullif(current_setting('request.jwt.claims', true), '')::json ->> 'sub'),
           ''
         )::uuid
$$;

create table public.devices (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  device_id text not null,
  device_name text,
  wrapped_master_key text,
  revoked boolean not null default false,
  revoked_at timestamptz,
  updated_at timestamptz not null default now(),
  unique (user_id, device_id)
);

create table public.keyrings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  iterations integer not null,
  key_version integer not null,
  wrapped_by_password text not null,
  wrapped_by_recovery text not null
);

create table public.ops (
  op_id text primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  device_id text not null,
  hlc text not null,
  ciphertext text not null,
  created_at timestamptz not null default now()
);
create index ops_user_hlc_idx on public.ops (user_id, hlc);

alter table public.devices enable row level security;
alter table public.keyrings enable row level security;
alter table public.ops enable row level security;

create policy devices_own on public.devices for all to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy keyrings_own on public.keyrings for all to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy ops_own on public.ops for all to authenticated
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

grant usage on schema public, auth to anon, authenticated;
grant select, insert on public.ops to authenticated;
grant select, insert, update on public.devices to authenticated;
grant select, insert on public.keyrings to authenticated;
grant execute on function auth.uid() to anon, authenticated;
