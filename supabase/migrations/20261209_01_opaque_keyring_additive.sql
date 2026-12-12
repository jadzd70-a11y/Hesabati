-- Hesabati — المرحلة 1: جداول إضافية فقط (لا ALTER ولا DROP على أي جدول قائم)
-- التراجع الكامل: 20261209_01_opaque_keyring_additive_down.sql
-- لا يقرأ ولا يكتب في devices / keyrings / ops، ولا يمسّ أي صف قائم.

create table if not exists public.credential_verifiers (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  record     text not null,
  alg        text not null default 'opaque-rfc9807-ristretto255-sha256',
  ksf        text not null default 'argon2id-m65536-t3-p1',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.keyring_wraps (
  wrap_id       uuid primary key default gen_random_uuid(),
  user_id       uuid not null references auth.users(id) on delete cascade,
  kind          text not null check (kind in ('password','passkey','recovery')),
  credential_id text,
  salt          text,
  wrapped_mk    text not null,
  kdf_params    jsonb not null default '{}'::jsonb,
  created_at    timestamptz not null default now(),
  revoked_at    timestamptz
);
create unique index if not exists keyring_wraps_identity
  on public.keyring_wraps (user_id, kind, coalesce(credential_id, ''))
  where revoked_at is null;

create table if not exists public.auth_attempts (
  user_id  uuid not null references auth.users(id) on delete cascade,
  bucket   timestamptz not null default date_trunc('minute', now()),
  ok       boolean not null,
  n        integer not null default 1,
  primary key (user_id, bucket, ok)
);

alter table public.credential_verifiers enable row level security;
alter table public.keyring_wraps       enable row level security;
alter table public.auth_attempts       enable row level security;

drop policy if exists cv_select_own on public.credential_verifiers;
create policy cv_select_own on public.credential_verifiers for select using (auth.uid() = user_id);

drop policy if exists kw_select_own on public.keyring_wraps;
create policy kw_select_own on public.keyring_wraps for select using (auth.uid() = user_id);

-- auth_attempts: بلا سياسة (لا يراها العميل إطلاقاً)

revoke all on public.credential_verifiers from anon, authenticated;
revoke all on public.keyring_wraps       from anon, authenticated;
revoke all on public.auth_attempts       from anon, authenticated;
grant select on public.credential_verifiers to authenticated;
grant select on public.keyring_wraps       to authenticated;
grant all on public.credential_verifiers, public.keyring_wraps, public.auth_attempts to service_role;
