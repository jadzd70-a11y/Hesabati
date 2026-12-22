-- =====================================================================
-- Hesabati — R50 / المرحلة (أ) : ترحيل قاعدة البيانات
-- للمراجعة فقط — **لم يُنفَّذ** ولن يُنفَّذ قبل موافقة صريحة.
--
-- المبادئ الحاكمة:
--  * لا يمسّ أي حساب غير الحساب المستدعي (auth.uid()).
--  * لا يحذف أي عملية تلقائياً: الحذف يحدث فقط عند استدعاء purge_my_ops() من التطبيق.
--  * لا يلمس keyrings / auth.users / بيانات Hotmail بأي شكل.
--  * كل الدوال SECURITY DEFINER بلا معاملات مستخدم قابلة للانتحال.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1) أرشيف العمليات: نسخة مشفّرة كما هي (الخادم لا يملك المفتاح أصلاً)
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

create index if not exists ops_archive_user_batch_idx
  on public.ops_archive (user_id, batch);

alter table public.ops_archive enable row level security;

drop policy if exists ops_archive_select_own on public.ops_archive;
create policy ops_archive_select_own on public.ops_archive
  for select to authenticated
  using (auth.uid() = user_id);

revoke all on public.ops_archive from anon;
revoke insert, update, delete, truncate, references, trigger
  on public.ops_archive from authenticated;   -- الكتابة فقط عبر الدالة

-- ---------------------------------------------------------------------
-- 2) حالة الحساب: generation + أرضية HLC + قفل تسجيل الأجهزة
-- ---------------------------------------------------------------------
create table if not exists public.account_state (
  user_id       uuid primary key references auth.users(id) on delete cascade,
  generation    integer     not null default 1,
  reset_hlc     text        not null default '',
  reset_at      timestamptz,
  archive_batch uuid,
  device_lock   boolean     not null default false,
  constraint reset_hlc_format check (
    reset_hlc = '' or reset_hlc ~ '^[0-9]{13}:[0-9]{6}:[A-Za-z0-9_-]{1,64}$'
  )
);

alter table public.account_state enable row level security;

drop policy if exists account_state_select_own on public.account_state;
create policy account_state_select_own on public.account_state
  for select to authenticated
  using (auth.uid() = user_id);

revoke all on public.account_state from anon;
revoke insert, update, delete, truncate, references, trigger
  on public.account_state from authenticated;  -- الكتابة فقط عبر الدوال

-- ---------------------------------------------------------------------
-- 3) سياسة ops: قراءة للمالك + إدراج من جهاز **نشط** وفوق الأرضية
--    (السياسة القديمة ops_own كانت for all ⇒ يجب استبدالها،
--     لأن السياسات المتعددة تُجمع بـ OR ولا تُقيّد)
-- ---------------------------------------------------------------------
drop policy if exists ops_own on public.ops;

drop policy if exists ops_select_own on public.ops;
create policy ops_select_own on public.ops
  for select to authenticated
  using (auth.uid() = user_id);

drop policy if exists ops_insert_active_device on public.ops;
create policy ops_insert_active_device on public.ops
  for insert to authenticated
  with check (
    auth.uid() = user_id
    and exists (
      select 1 from public.devices d
      where d.user_id  = auth.uid()
        and d.device_id = ops.device_id
        and d.revoked   = false
    )
    and hlc > coalesce(
      (select s.reset_hlc from public.account_state s where s.user_id = auth.uid()),
      ''
    )
  );

-- ---------------------------------------------------------------------
-- 4) الإلغاء أحادي الاتجاه: لا يمكن لجهاز أن يُلغي إلغاء نفسه
-- ---------------------------------------------------------------------
create or replace function public.devices_no_unrevoke()
returns trigger
language plpgsql
as $$
begin
  if old.revoked and not new.revoked then
    raise exception 'device revocation is one-way';
  end if;
  return new;
end $$;

drop trigger if exists devices_revocation_one_way on public.devices;
create trigger devices_revocation_one_way
  before update on public.devices
  for each row execute function public.devices_no_unrevoke();

-- ---------------------------------------------------------------------
-- 5) قفل تسجيل الأجهزة: أثناء القفل لا يمكن لأي جهاز (حتى القديم)
--    أن يسجّل نفسه من جديد. يُفتح من الجهاز الحالي عند الحاجة.
-- ---------------------------------------------------------------------
create or replace function public.devices_insert_guard()
returns trigger
language plpgsql
as $$
begin
  if exists (
    select 1 from public.account_state s
    where s.user_id = new.user_id and s.device_lock
  ) then
    raise exception 'device registration is locked for this account';
  end if;
  return new;
end $$;

drop trigger if exists devices_insert_lock on public.devices;
create trigger devices_insert_lock
  before insert on public.devices
  for each row execute function public.devices_insert_guard();

-- ---------------------------------------------------------------------
-- 6) تصفير عمليات **الحساب المستدعي فقط** (أرشفة ثم حذف، ذرّياً)
-- ---------------------------------------------------------------------
create or replace function public.purge_my_ops(p_reset_hlc text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  uid uuid := auth.uid();
  b   uuid := gen_random_uuid();
  n   integer := 0;
begin
  if uid is null then
    raise exception 'authenticated user required';
  end if;
  if p_reset_hlc is null
     or p_reset_hlc !~ '^[0-9]{13}:[0-9]{6}:[A-Za-z0-9_-]{1,64}$' then
    raise exception 'reset_hlc must be a real HLC value produced by the app';
  end if;

  insert into public.ops_archive (op_id, user_id, device_id, hlc, ciphertext, created_at, batch)
  select o.op_id, o.user_id, o.device_id, o.hlc, o.ciphertext, o.created_at, b
    from public.ops o
   where o.user_id = uid;               -- ← القيد الوحيد

  delete from public.ops where user_id = uid;
  get diagnostics n = row_count;

  insert into public.account_state (user_id, generation, reset_hlc, reset_at, archive_batch, device_lock)
  values (uid, 1, p_reset_hlc, now(), b, true)
  on conflict (user_id) do update
     set generation    = account_state.generation + 1,
         reset_hlc     = excluded.reset_hlc,
         reset_at      = now(),
         archive_batch = excluded.archive_batch,
         device_lock   = true;

  return jsonb_build_object('deleted', n, 'batch', b, 'reset_hlc', p_reset_hlc);
end $$;

revoke all on function public.purge_my_ops(text) from public, anon;
grant execute on function public.purge_my_ops(text) to authenticated;

-- ---------------------------------------------------------------------
-- 7) إلغاء كل الأجهزة **عدا** الجهاز الحالي (المُتحقَّق من ملكيته)
-- ---------------------------------------------------------------------
create or replace function public.revoke_other_devices(p_current_device text)
returns integer
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  uid uuid := auth.uid();
  n   integer := 0;
begin
  if uid is null then
    raise exception 'authenticated user required';
  end if;
  if p_current_device is null or p_current_device = '' then
    raise exception 'current device id is required';
  end if;
  if not exists (
    select 1 from public.devices d
    where d.user_id = uid and d.device_id = p_current_device and d.revoked = false
  ) then
    raise exception 'current device is not registered for this account';
  end if;

  update public.devices
     set revoked = true, revoked_at = now(), updated_at = now()
   where user_id = uid                    -- ← لا يمسّ أي حساب آخر
     and device_id <> p_current_device    -- ← الجهاز الحالي مستثنى
     and revoked = false;

  get diagnostics n = row_count;
  return n;
end $$;

revoke all on function public.revoke_other_devices(text) from public, anon;
grant execute on function public.revoke_other_devices(text) to authenticated;

-- ---------------------------------------------------------------------
-- 8) فتح قفل الأجهزة (عند إضافة هاتف جديد لاحقاً)
-- ---------------------------------------------------------------------
create or replace function public.unlock_my_devices(p_current_device text)
returns boolean
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare uid uuid := auth.uid();
begin
  if uid is null then raise exception 'authenticated user required'; end if;
  if not exists (
    select 1 from public.devices d
    where d.user_id = uid and d.device_id = p_current_device and d.revoked = false
  ) then
    raise exception 'current device is not registered for this account';
  end if;
  update public.account_state set device_lock = false where user_id = uid;
  return true;
end $$;

revoke all on function public.unlock_my_devices(text) from public, anon;
grant execute on function public.unlock_my_devices(text) to authenticated;

-- ---------------------------------------------------------------------
-- 9) التراجع: إعادة العمليات المؤرشفة وإعادة ضبط الأرضية
-- ---------------------------------------------------------------------
create or replace function public.ops_reset_rollback(p_batch uuid)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  uid uuid := auth.uid();
  n   integer := 0;
begin
  if uid is null then raise exception 'authenticated user required'; end if;
  if not exists (
    select 1 from public.ops_archive a where a.user_id = uid and a.batch = p_batch
  ) then
    raise exception 'archive batch not found for this account';
  end if;

  insert into public.ops (op_id, user_id, device_id, hlc, ciphertext, created_at)
  select a.op_id, a.user_id, a.device_id, a.hlc, a.ciphertext, a.created_at
    from public.ops_archive a
   where a.user_id = uid and a.batch = p_batch
  on conflict (op_id) do nothing;
  get diagnostics n = row_count;

  update public.account_state
     set reset_hlc = '', reset_at = null, device_lock = false
   where user_id = uid;

  return jsonb_build_object('restored', n, 'batch', p_batch);
end $$;

revoke all on function public.ops_reset_rollback(uuid) from public, anon;
grant execute on function public.ops_reset_rollback(uuid) to authenticated;

-- ---------------------------------------------------------------------
-- 10) أقل صلاحية: سحب ما لا يحتاجه العميل إطلاقاً
-- ---------------------------------------------------------------------
revoke truncate, references, trigger
  on public.ops, public.devices, public.keyrings
  from anon, authenticated;

commit;

-- =====================================================================
-- تحقق بعد التنفيذ (قراءة فقط):
--   select count(*) from public.ops where user_id = auth.uid();          -- بعد التصفير: 0
--   select generation, reset_hlc, device_lock from public.account_state where user_id = auth.uid();
--   select device_id, revoked from public.devices where user_id = auth.uid();
--   select left(u.email,1)||'***@'||split_part(u.email,'@',2), count(o.*)
--     from auth.users u left join public.ops o on o.user_id = u.id group by 1;  -- Hotmail كما هو
-- =====================================================================
