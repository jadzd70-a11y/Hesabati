-- Hesabati 2027 — جداول دالة OPAQUE.
-- تُطبَّق على بيئة الاختبار المعزولة فقط (Postgres مؤقت في CI).
-- ولا تُنفَّذ على الإنتاج إلا بموافقة صريحة منفصلة.

create table if not exists opaque_verifiers (
  user_key   text primary key,
  record     text not null,
  alg        text not null,
  ksf        text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists opaque_flows (
  id         text primary key,
  user_key   text not null,
  ke1        text not null,
  seed       text not null,
  exp        timestamptz not null,
  used_at    timestamptz
);
create index if not exists opaque_flows_exp_idx on opaque_flows (exp);

create table if not exists opaque_attempts (
  bucket       text primary key,
  n            integer not null default 0,
  window_start timestamptz not null default now()
);

-- تنظيف دوري (اختياري في الاختبار، مطلوب في الإنتاج عبر cron).
create or replace function opaque_gc() returns void language sql as $$
  delete from opaque_flows where exp < now() - interval '1 hour';
  delete from opaque_attempts where window_start < now() - interval '1 day';
$$;
