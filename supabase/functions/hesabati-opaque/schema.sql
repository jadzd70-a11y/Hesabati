-- Hesabati 2027 — جداول دالة OPAQUE.
--
-- أسماء مستقلة تماماً (`hesabati_opaque_*`) كي لا تتعارض مع أي جدول قائم.
-- لا CREATE OR REPLACE على جدول موجود، ولا ALTER، ولا DROP، ولا أي لمس
-- للجداول القديمة (opaque_flows / credential_verifiers / auth_attempts).
--
-- الحماية: RLS مفعّل + سحب كل صلاحيات anon/authenticated + بلا أي سياسة.
-- أي وصول عبر PostgREST مرفوض؛ الدالة وحدها تصل (دور المالك عبر DATABASE_URL).

create table if not exists hesabati_opaque_verifiers (
  user_key   text primary key,
  record     text not null,
  alg        text not null,
  ksf        text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists hesabati_opaque_flows (
  id         text primary key,
  user_key   text not null,
  ke1        text not null,
  seed       text not null,
  exp        timestamptz not null,
  used_at    timestamptz
);
create index if not exists hesabati_opaque_flows_exp_idx on hesabati_opaque_flows (exp);

-- أغلفة MK المشفَّرة: الخادم يخزّن بايتات مغلقة فقط، ولا يملك مفتاح فتحها.
-- المفتاح المشتق من export_key يبقى على الجهاز حصراً.
create table if not exists hesabati_opaque_wraps (
  user_key   text primary key,
  blob       text not null,
  alg        text not null default 'opaque-export-hkdf-sha256/v1',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table hesabati_opaque_wraps enable row level security;
revoke all on hesabati_opaque_wraps from anon, authenticated;

-- جلسات ما بعد OPAQUE: بصمة الرمز (SHA-256) فقط. لا MK، لا export_key،
-- لا بيانات مالية. يمكن إلغاء أي جلسة وحدها دون المساس بالحساب.
create table if not exists hesabati_opaque_sessions (
  token_hash text primary key,
  user_key   text not null,
  exp        timestamptz not null,
  created_at timestamptz not null default now(),
  last_seen  timestamptz,
  revoked_at timestamptz
);
create index if not exists hesabati_opaque_sessions_user_idx on hesabati_opaque_sessions (user_key);
create index if not exists hesabati_opaque_sessions_exp_idx on hesabati_opaque_sessions (exp);
alter table hesabati_opaque_sessions enable row level security;
revoke all on hesabati_opaque_sessions from anon, authenticated;

create table if not exists hesabati_opaque_attempts (
  bucket       text primary key,
  n            integer not null default 0,
  window_start timestamptz not null default now()
);

-- تشديد الوصول: لا سياسات = رفض كامل لغير المالك.
alter table hesabati_opaque_verifiers enable row level security;
alter table hesabati_opaque_flows     enable row level security;
alter table hesabati_opaque_attempts  enable row level security;

revoke all on hesabati_opaque_verifiers from anon, authenticated;
revoke all on hesabati_opaque_flows     from anon, authenticated;
revoke all on hesabati_opaque_attempts  from anon, authenticated;

-- تنظيف دوري (اختياري في الاختبار، مطلوب في الإنتاج عبر cron).
create or replace function hesabati_opaque_gc() returns void language sql as $$
  delete from hesabati_opaque_flows where exp < now() - interval '1 hour';
  delete from hesabati_opaque_attempts where window_start < now() - interval '1 day';
$$;

revoke all on function hesabati_opaque_gc() from anon, authenticated;
