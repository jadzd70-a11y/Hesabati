-- Phase 3 / بند واحد: حالة جلسة OPAQUE الدائمة (منع إعادة الاستخدام).
-- إضافي فقط: CREATE TABLE. لا ALTER ولا DROP على أي جدول قائم.
create table if not exists public.opaque_flows (
  flow_id      uuid primary key default gen_random_uuid(),
  user_id      uuid not null references auth.users (id) on delete cascade,
  kind         text not null check (kind in ('login','register')),
  ke1          bytea,               -- رسالة العميل الأولى (لإعادة بناء الحالة حتمياً)
  expires_at   timestamptz not null default now() + interval '90 seconds',
  consumed_at  timestamptz,
  attempts     int not null default 0,
  created_at   timestamptz not null default now()
);
create index if not exists opaque_flows_live on public.opaque_flows (user_id, expires_at) where consumed_at is null;
alter table public.opaque_flows enable row level security;
-- لا سياسات للعميل: الوصول عبر service_role فقط داخل دالة الحافة.
revoke all on public.opaque_flows from anon, authenticated;
