-- Hesabati 2027 — مخطط الخادم (Supabase / Postgres)
--
-- يُطبَّق مرة واحدة على مشروع Supabase (SQL Editor أو supabase db push).
-- الخادم لا يرى أي بيانات مالية: كل ما في `ops.ciphertext` مشفّر على الجهاز.
--
-- العزل بين المستخدمين مفروض من قاعدة البيانات نفسها عبر RLS، وليس من التطبيق.

-- 1) حزمة المفاتيح: مغلّفات مفتاح رئيسي (بكلمة المرور وبمفتاح الاسترجاع).
create table if not exists public.keyrings (
  user_id              uuid primary key references auth.users (id) on delete cascade,
  password_salt        text not null,
  iterations           integer not null,
  wrapped_by_password  text not null,
  wrapped_by_recovery  text not null,
  key_version          integer not null default 1,
  updated_at           timestamptz not null default now()
);

-- 2) الأجهزة: كل جهاز يحمل نسخة مغلّفة من المفتاح الرئيسي بمفتاحه الخاص.
create table if not exists public.devices (
  user_id            uuid not null references auth.users (id) on delete cascade,
  device_id          text not null,
  device_name        text,
  wrapped_master_key text not null,
  revoked            boolean not null default false,
  revoked_at         timestamptz,
  updated_at         timestamptz not null default now(),
  primary key (user_id, device_id)
);

-- 3) العمليات: غلاف علني صغير + حمولة مشفّرة.
create table if not exists public.ops (
  op_id      text primary key,
  user_id    uuid not null references auth.users (id) on delete cascade,
  device_id  text not null,
  hlc        text not null,
  ciphertext text not null,
  created_at timestamptz not null default now()
);

create index if not exists ops_user_hlc_idx on public.ops (user_id, hlc);

-- 4) عزل صارم: كل مستخدم يرى صفوفه فقط.
alter table public.keyrings enable row level security;
alter table public.devices  enable row level security;
alter table public.ops      enable row level security;

drop policy if exists keyrings_own on public.keyrings;
create policy keyrings_own on public.keyrings
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists devices_own on public.devices;
create policy devices_own on public.devices
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

drop policy if exists ops_own on public.ops;
create policy ops_own on public.ops
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- 5) منع تعديل عمليات مستخدم آخر حتى لو انتحل معرّفاً.
create or replace function public.ops_lock_user()
returns trigger language plpgsql as $$
begin
  if new.user_id <> auth.uid() then
    raise exception 'user mismatch';
  end if;
  return new;
end $$;

drop trigger if exists ops_user_guard on public.ops;
create trigger ops_user_guard before insert or update on public.ops
  for each row execute function public.ops_lock_user();

-- 6) الصلاحيات: RLS يحرس الصفوف، وGRANT يسمح بالوصول إلى الجدول أصلاً.
-- (بدونها يرد الخادم 42501 permission denied قبل أن يصل RLS إلى العمل.)
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.keyrings to authenticated;
grant select, insert, update, delete on public.devices  to authenticated;
grant select, insert, update, delete on public.ops      to authenticated;
revoke all on public.keyrings from anon;
revoke all on public.devices  from anon;
revoke all on public.ops      from anon;
