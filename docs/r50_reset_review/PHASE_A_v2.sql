-- =====================================================================
-- Hesabati — R50 / المرحلة (أ) — النسخة 2 (بعد ملاحظات المراجعة)
-- للمراجعة فقط — **لم يُنفَّذ**.
--
-- التغييرات عن النسخة 1:
--   * (1) قفل الأجهزة مُفعَّل داخل سياسة الإدراج **و** عبر trigger يقفل صف
--         account_state بـ FOR SHARE ⇒ أي رفع متزامن ينتظر ثم يُرفض.
--   * (2) عملية سحابية **واحدة ذرّية**: purge_my_ops(p_reset_hlc, p_current_device)
--         تقفل الحساب أولاً، ثم تؤرشف، ثم تحذف، ثم تلغي الأجهزة، ثم تثبّت الأرضية.
--   * (3) تراجع كامل: يحفظ snapshot لحالة الحساب وحالة الأجهزة، ويعيدها كلها.
--   * (4) لا يمسّ Hotmail: كل شيء مقيّد بـ auth.uid().
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 0) حالة سابقة محفوظة للتراجع الكامل
-- ---------------------------------------------------------------------
create table if not exists public.account_state (
  user_id        uuid primary key references auth.users(id) on delete cascade,
  generation     integer     not null default 1,
  reset_hlc      text        not null default '',
  reset_at       timestamptz,
  archive_batch  uuid,
  device_lock    boolean     not null default false,
  prev_state     jsonb,                 -- (3) لقطة الحالة قبل التصفير
  constraint reset_hlc_format check (
    reset_hlc = '' or reset_hlc ~ '^[0-9]{13}:[0-9]{6}:[A-Za-z0-9_-]{1,64}$'
  )
);

alter table public.account_state enable row level security;
drop policy if exists account_state_select_own on public.account_state;
create policy account_state_select_own on public.account_state
  for select to authenticated using (auth.uid() = user_id);
revoke all on public.account_state from anon;
revoke insert, update, delete, truncate, references, trigger
  on public.account_state from authenticated;

-- لقطة حالة الأجهزة (revoked/revoked_at) لاستعادتها في التراجع
create table if not exists public.devices_prev_state (
  batch      uuid not null,
  user_id    uuid not null,
  device_id  text not null,
  revoked    boolean not null,
  revoked_at timestamptz,
  primary key (batch, device_id)
);
alter table public.devices_prev_state enable row level security;
drop policy if exists devices_prev_select_own on public.devices_prev_state;
create policy devices_prev_select_own on public.devices_prev_state
  for select to authenticated using (auth.uid() = user_id);
revoke all on public.devices_prev_state from anon;
revoke insert, update, delete, truncate, references, trigger
  on public.devices_prev_state from authenticated;

-- ---------------------------------------------------------------------
-- 1) الأرشيف
-- ---------------------------------------------------------------------
create table if not exists public.ops_archive (
  op_id       text        not null,
  user_id     uuid        not null,
  device_id   text        not null,
  hlc         text        not null,
  ciphertext  text        not null,
  created_at  timestamptz,
  archived_at timestamptz not null default now(),
  batch       uuid        not null
);
create index if not exists ops_archive_user_batch_idx on public.ops_archive (user_id, batch);
alter table public.ops_archive enable row level security;
drop policy if exists ops_archive_select_own on public.ops_archive;
create policy ops_archive_select_own on public.ops_archive
  for select to authenticated using (auth.uid() = user_id);
revoke all on public.ops_archive from anon;
revoke insert, update, delete, truncate, references, trigger
  on public.ops_archive from authenticated;

-- ---------------------------------------------------------------------
-- 2) قفل الأجهزة: trigger يمنع أي إدراج أثناء القفل (سباق-آمن)
--    FOR SHARE يقفل صف account_state ⇒ يتعارض مع FOR UPDATE داخل purge
--    ⇒ الرفع المتزامن ينتظر حتى يُثبَّت device_lock ثم يُرفض.
-- ---------------------------------------------------------------------
create or replace function public.ops_insert_guard()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare locked boolean;
begin
  select s.device_lock into locked
    from public.account_state s
   where s.user_id = new.user_id
   for share;
  if coalesce(locked, false) then
    raise exception 'account is locked for financial reset; uploads are refused';
  end if;
  return new;
end $$;

drop trigger if exists ops_insert_lock on public.ops;
create trigger ops_insert_lock
  before insert on public.ops
  for each row execute function public.ops_insert_guard();

-- نفس المنع على مستوى RLS (دفاع ثانٍ)
drop policy if exists ops_own on public.ops;
drop policy if exists ops_select_own on public.ops;
create policy ops_select_own on public.ops for select to authenticated
  using (auth.uid() = user_id);

drop policy if exists ops_insert_active_device on public.ops;
create policy ops_insert_active_device on public.ops for insert to authenticated
  with check (
    auth.uid() = user_id
    and exists (select 1 from public.devices d
                where d.user_id = auth.uid() and d.device_id = device_id and d.revoked = false)
    and coalesce((select s.device_lock from public.account_state s
                  where s.user_id = auth.uid()), false) = false
    and hlc > coalesce((select s.reset_hlc from public.account_state s
                        where s.user_id = auth.uid()), '')
  );

-- ---------------------------------------------------------------------
-- 3) الإلغاء أحادي الاتجاه + قفل التسجيل
-- ---------------------------------------------------------------------
create or replace function public.devices_no_unrevoke()
returns trigger language plpgsql as $$
begin
  if old.revoked and not new.revoked then
    raise exception 'device revocation is one-way';
  end if;
  return new;
end $$;
drop trigger if exists devices_revocation_one_way on public.devices;
create trigger devices_revocation_one_way before update on public.devices
  for each row execute function public.devices_no_unrevoke();

create or replace function public.devices_insert_guard()
returns trigger language plpgsql
security definer set search_path = public, pg_temp as $$
begin
  if exists (select 1 from public.account_state s
             where s.user_id = new.user_id and s.device_lock) then
    raise exception 'device registration is locked for this account';
  end if;
  return new;
end $$;
drop trigger if exists devices_insert_lock on public.devices;
create trigger devices_insert_lock before insert on public.devices
  for each row execute function public.devices_insert_guard();

-- ---------------------------------------------------------------------
-- 4) العملية الذرّية الواحدة
-- ---------------------------------------------------------------------
create or replace function public.purge_my_ops(
  p_reset_hlc      text,
  p_current_device text
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  uid        uuid := auth.uid();
  b          uuid := gen_random_uuid();
  n_ops      integer := 0;
  n_revoked  integer := 0;
  prev       jsonb;
begin
  if uid is null then
    raise exception 'authenticated user required';
  end if;
  if p_reset_hlc is null
     or p_reset_hlc !~ '^[0-9]{13}:[0-9]{6}:[A-Za-z0-9_-]{1,64}$' then
    raise exception 'reset_hlc must be a real HLC value produced by the app';
  end if;
  if p_current_device is null or p_current_device = '' then
    raise exception 'current device id is required';
  end if;
  if not exists (select 1 from public.devices d
                 where d.user_id = uid and d.device_id = p_current_device and d.revoked = false) then
    raise exception 'current device is not registered for this account';
  end if;

  -- (أ) القفل أولاً وقبل أي حذف — وهذا ما يمنع أي رفع بين الخطوات
  insert into public.account_state (user_id, generation, reset_hlc, reset_at, archive_batch, device_lock)
  values (uid, 1, '', null, null, true)
  on conflict (user_id) do update
     set device_lock = true                 -- يأخذ قفل صف FOR UPDATE
  returning jsonb_build_object(
      'generation', account_state.generation,
      'reset_hlc',  account_state.reset_hlc,
      'reset_at',   account_state.reset_at,
      'archive_batch', account_state.archive_batch,
      'device_lock', false) into prev;

  -- (ب) لقطة حالة الأجهزة للتراجع الكامل
  insert into public.devices_prev_state (batch, user_id, device_id, revoked, revoked_at)
  select b, d.user_id, d.device_id, d.revoked, d.revoked_at
    from public.devices d where d.user_id = uid;

  -- (ج) أرشفة ثم حذف عمليات المستدعي فقط
  insert into public.ops_archive (op_id, user_id, device_id, hlc, ciphertext, created_at, batch)
  select o.op_id, o.user_id, o.device_id, o.hlc, o.ciphertext, o.created_at, b
    from public.ops o where o.user_id = uid;
  delete from public.ops where user_id = uid;
  get diagnostics n_ops = row_count;

  -- (د) إلغاء كل الأجهزة عدا الحالي
  update public.devices
     set revoked = true, revoked_at = now(), updated_at = now()
   where user_id = uid and device_id <> p_current_device and revoked = false;
  get diagnostics n_revoked = row_count;

  -- (هـ) تثبيت الأرضية والجيل وحفظ اللقطة
  update public.account_state
     set generation    = account_state.generation + 1,
         reset_hlc     = p_reset_hlc,
         reset_at      = now(),
         archive_batch = b,
         device_lock   = true,
         prev_state    = prev
   where user_id = uid;

  return jsonb_build_object(
    'deleted', n_ops,
    'revoked', n_revoked,
    'batch', b,
    'reset_hlc', p_reset_hlc
  );
end $$;

revoke all on function public.purge_my_ops(text, text) from public, anon;
grant execute on function public.purge_my_ops(text, text) to authenticated;

-- فتح قفل الأجهزة لاحقاً (عند إضافة هاتف جديد)
create or replace function public.unlock_my_devices(p_current_device text)
returns boolean language plpgsql security definer set search_path = public, pg_temp as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'authenticated user required'; end if;
  if not exists (select 1 from public.devices d
                 where d.user_id = uid and d.device_id = p_current_device and d.revoked = false) then
    raise exception 'current device is not registered for this account';
  end if;
  update public.account_state set device_lock = false where user_id = uid;
  return true;
end $$;
revoke all on function public.unlock_my_devices(text) from public, anon;
grant execute on function public.unlock_my_devices(text) to authenticated;

-- ---------------------------------------------------------------------
-- 5) التراجع الكامل (حالة الحساب + الأجهزة + العمليات)
-- ---------------------------------------------------------------------
create or replace function public.ops_reset_rollback(p_batch uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  uid     uuid := auth.uid();
  b       uuid;
  prev    jsonb;
  n_ops   integer := 0;
  n_dev   integer := 0;
begin
  if uid is null then raise exception 'authenticated user required'; end if;

  select s.archive_batch, s.prev_state into b, prev
    from public.account_state s where s.user_id = uid;

  if b is null then
    raise exception 'no reset recorded for this account';
  end if;
  if p_batch is not null and p_batch <> b then
    raise exception 'batch mismatch (latest batch is %)', b;
  end if;

  -- (أ) إرجاع حالة الحساب أولاً (يفتح القفل ويُفرغ الأرضية)
  update public.account_state
     set generation    = coalesce((prev->>'generation')::int, 1),
         reset_hlc     = coalesce(prev->>'reset_hlc', ''),
         reset_at      = case when prev->>'reset_at' is null then null
                              else (prev->>'reset_at')::timestamptz end,
         archive_batch = case when prev->>'archive_batch' is null then null
                              else (prev->>'archive_batch')::uuid end,
         device_lock   = coalesce((prev->>'device_lock')::boolean, false),
         prev_state    = null
   where user_id = uid;

  -- (ب) إرجاع حالة الأجهزة كما كانت (revoked/revoked_at)
  update public.devices d
     set revoked = p.revoked, revoked_at = p.revoked_at, updated_at = now()
    from public.devices_prev_state p
   where p.batch = b and p.user_id = uid and d.user_id = uid and d.device_id = p.device_id;
  get diagnostics n_dev = row_count;

  -- (ج) إرجاع العمليات المؤرشفة (يعمل ولو كان الأرشيف فارغاً: 0 صف)
  insert into public.ops (op_id, user_id, device_id, hlc, ciphertext, created_at)
  select a.op_id, a.user_id, a.device_id, a.hlc, a.ciphertext, a.created_at
    from public.ops_archive a
   where a.user_id = uid and a.batch = b
  on conflict (op_id) do nothing;
  get diagnostics n_ops = row_count;

  return jsonb_build_object('restored_ops', n_ops, 'restored_devices', n_dev, 'batch', b);
end $$;

revoke all on function public.ops_reset_rollback(uuid) from public, anon;
grant execute on function public.ops_reset_rollback(uuid) to authenticated;

-- ---------------------------------------------------------------------
-- 6) أقل صلاحية
-- ---------------------------------------------------------------------
revoke truncate, references, trigger
  on public.ops, public.devices, public.keyrings from anon, authenticated;

commit;

-- =====================================================================
-- بعد التنفيذ (قراءة فقط):
--   select generation, reset_hlc, device_lock, archive_batch from public.account_state
--    where user_id = auth.uid();
--   select count(*) from public.ops where user_id = auth.uid();       -- 0
-- =====================================================================
