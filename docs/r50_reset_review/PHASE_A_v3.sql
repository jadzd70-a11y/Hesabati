-- =====================================================================
-- Hesabati — R50 / المرحلة (أ) — النسخة 3 (بعد المراجعة الثانية)
-- للمراجعة فقط — **لم يُنفَّذ**.
--
-- إصلاحات هذه النسخة:
--   (1) RLS: مقارنة صريحة `d.device_id = ops.device_id` + اختبار جهاز مزوّر.
--   (2) تراجع الأجهزة عبر token مصرّح فقط (لا يُفتح للمستخدم العادي).
--   (3) idempotency بـ p_request_id + last_result + عدم استبدال اللقطة.
--   (5) معالجة غياب صف account_state (row_existed) واستعادته/حذفه في التراجع.
-- =====================================================================

begin;

-- ---------------------------------------------------------------------
-- 1) حالة الحساب
-- ---------------------------------------------------------------------
create table if not exists public.account_state (
  user_id         uuid primary key references auth.users(id) on delete cascade,
  generation      integer     not null default 0,
  reset_hlc       text        not null default '',
  reset_at        timestamptz,
  archive_batch   uuid,
  device_lock     boolean     not null default false,
  row_existed     boolean     not null default false,  -- هل كان الصف موجوداً قبل أول تصفير
  prev_state      jsonb,                               -- لقطة ما قبل أول تصفير (لا تُستبدل)
  rollback_token  uuid,                                -- يُفعّل استثناء فك الإلغاء
  last_request_id uuid,                                -- idempotency
  last_result     jsonb,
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

create table if not exists public.devices_prev_state (
  batch uuid not null, user_id uuid not null, device_id text not null,
  revoked boolean not null, revoked_at timestamptz,
  primary key (batch, device_id)
);
alter table public.devices_prev_state enable row level security;
drop policy if exists devices_prev_select_own on public.devices_prev_state;
create policy devices_prev_select_own on public.devices_prev_state
  for select to authenticated using (auth.uid() = user_id);
revoke all on public.devices_prev_state from anon;
revoke insert, update, delete, truncate, references, trigger
  on public.devices_prev_state from authenticated;

create table if not exists public.ops_archive (
  op_id text not null, user_id uuid not null, device_id text not null,
  hlc text not null, ciphertext text not null, created_at timestamptz,
  archived_at timestamptz not null default now(), batch uuid not null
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
-- 2) RLS — (1) مقارنة صريحة مع ops.device_id
-- ---------------------------------------------------------------------
drop policy if exists ops_own on public.ops;
drop policy if exists ops_select_own on public.ops;
create policy ops_select_own on public.ops for select to authenticated
  using (auth.uid() = ops.user_id);

drop policy if exists ops_insert_active_device on public.ops;
create policy ops_insert_active_device on public.ops for insert to authenticated
  with check (
        auth.uid() = ops.user_id
    and exists (
          select 1 from public.devices d
           where d.user_id = auth.uid()
             and d.device_id = ops.device_id      -- ← صريح (كان ملتبساً)
             and d.revoked = false)
    and coalesce((select s.device_lock from public.account_state s
                   where s.user_id = auth.uid()), false) = false
    and ops.hlc > coalesce((select s.reset_hlc from public.account_state s
                             where s.user_id = auth.uid()), '')
  );

-- ---------------------------------------------------------------------
-- 3) قفل الرفع (trigger بـ FOR SHARE) + إلغاء أحادي الاتجاه بترخيص
-- ---------------------------------------------------------------------
create or replace function public.ops_insert_guard()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
declare locked boolean;
begin
  select s.device_lock into locked from public.account_state s
   where s.user_id = new.user_id for share;
  if coalesce(locked, false) then
    raise exception 'account is locked for financial reset; uploads are refused';
  end if;
  return new;
end $$;
drop trigger if exists ops_insert_lock on public.ops;
create trigger ops_insert_lock before insert on public.ops
  for each row execute function public.ops_insert_guard();

-- (2) الاستثناء: فك الإلغاء مسموح فقط عندما يضبطه ops_reset_rollback
create or replace function public.devices_no_unrevoke()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
declare tok text; expected text;
begin
  if old.revoked and not new.revoked then
    tok := coalesce(current_setting('hesabati.rollback_token', true), '');
    select s.rollback_token::text into expected
      from public.account_state s where s.user_id = new.user_id;
    if tok = '' or expected is null or tok <> expected then
      raise exception 'device revocation is one-way (no authorized rollback token)';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists devices_revocation_one_way on public.devices;
create trigger devices_revocation_one_way before update on public.devices
  for each row execute function public.devices_no_unrevoke();

create or replace function public.devices_insert_guard()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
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
-- 4) العملية الذرّية + idempotency
-- ---------------------------------------------------------------------
create or replace function public.purge_my_ops(
  p_reset_hlc      text,
  p_current_device text,
  p_request_id     uuid,
  p_debug_sleep_ms integer default 0     -- للاختبار المتزامن فقط؛ 0 في الإنتاج
) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  uid uuid := auth.uid();
  pre record;
  st  record;
  b   uuid;
  prev jsonb;
  n_ops integer := 0;
  n_revoked integer := 0;
  existed boolean;
  result jsonb;
begin
  if uid is null then raise exception 'authenticated user required'; end if;
  if p_request_id is null then raise exception 'request id is required (idempotency)'; end if;
  if p_reset_hlc is null
     or p_reset_hlc !~ '^[0-9]{13}:[0-9]{6}:[A-Za-z0-9_-]{1,64}$' then
    raise exception 'reset_hlc must be a real HLC value produced by the app';
  end if;
  if not exists (select 1 from public.devices d
                 where d.user_id = uid and d.device_id = p_current_device and d.revoked = false) then
    raise exception 'current device is not registered for this account';
  end if;

  -- (0) الحالة قبل القفل (تُستخدم للقطة الأولى فقط)
  select * into pre from public.account_state s where s.user_id = uid;
  existed := found;

  -- (أ) القفل أولاً: upsert يأخذ قفل الصف
  insert into public.account_state (user_id, device_lock, row_existed)
  values (uid, true, false)
  on conflict (user_id) do update set device_lock = true;

  select * into st from public.account_state s where s.user_id = uid for update;

  if p_debug_sleep_ms > 0 then
    perform pg_sleep(p_debug_sleep_ms / 1000.0);
  end if;

  -- (3أ) نفس الطلب أُعيد بعد ضياع الرد ⇒ نفس النتيجة، لا دفعة جديدة
  if st.last_request_id is not null and st.last_request_id = p_request_id then
    return coalesce(st.last_result, '{}'::jsonb)
           || jsonb_build_object('idempotent', true);
  end if;

  -- (3ب) تصفير سابق لم يكتمل (قفل مفعّل ودفعة موجودة) ⇒ لا شيء يُغيَّر
  if coalesce(pre.device_lock, false) and st.archive_batch is not null then
    return coalesce(st.last_result, '{}'::jsonb)
           || jsonb_build_object('idempotent', true, 'unfinished', true);
  end if;

  b := gen_random_uuid();

  -- (5) اللقطة: تُكتب مرة واحدة فقط ولا تُستبدل أبداً
  prev := coalesce(
    st.prev_state,
    jsonb_build_object(
      'generation',   coalesce(pre.generation, 0),
      'reset_hlc',    coalesce(pre.reset_hlc, ''),
      'reset_at',     pre.reset_at,
      'archive_batch',pre.archive_batch,
      'device_lock',  coalesce(pre.device_lock, false),
      'existed',      existed
    )
  );

  insert into public.devices_prev_state (batch, user_id, device_id, revoked, revoked_at)
  select b, d.user_id, d.device_id, d.revoked, d.revoked_at
    from public.devices d where d.user_id = uid;

  insert into public.ops_archive (op_id, user_id, device_id, hlc, ciphertext, created_at, batch)
  select o.op_id, o.user_id, o.device_id, o.hlc, o.ciphertext, o.created_at, b
    from public.ops o where o.user_id = uid;
  delete from public.ops where user_id = uid;
  get diagnostics n_ops = row_count;

  update public.devices
     set revoked = true, revoked_at = now(), updated_at = now()
   where user_id = uid and device_id <> p_current_device and revoked = false;
  get diagnostics n_revoked = row_count;

  result := jsonb_build_object(
    'deleted', n_ops, 'revoked', n_revoked,
    'batch', b, 'reset_hlc', p_reset_hlc);

  update public.account_state
     set generation      = coalesce((prev->>'generation')::int, 0) + 1,
         reset_hlc       = p_reset_hlc,
         reset_at        = now(),
         archive_batch   = b,
         device_lock     = true,
         row_existed     = coalesce((prev->>'existed')::boolean, existed),
         prev_state      = prev,
         rollback_token  = gen_random_uuid(),
         last_request_id = p_request_id,
         last_result     = result
   where user_id = uid;

  return result;
end $$;

revoke all on function public.purge_my_ops(text, text, uuid, integer) from public, anon;
grant execute on function public.purge_my_ops(text, text, uuid, integer) to authenticated;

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
-- 5) التراجع الكامل (مع استثناء فك الإلغاء المصرّح)
-- ---------------------------------------------------------------------
create or replace function public.ops_reset_rollback(p_batch uuid default null)
returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare
  uid uuid := auth.uid();
  st record; prev jsonb; b uuid;
  n_ops integer := 0; n_dev integer := 0;
begin
  if uid is null then raise exception 'authenticated user required'; end if;

  select * into st from public.account_state s where s.user_id = uid for update;
  if not found or st.archive_batch is null then
    raise exception 'no reset recorded for this account';
  end if;
  b := st.archive_batch;
  if p_batch is not null and p_batch <> b then
    raise exception 'batch mismatch (latest batch is %)', b;
  end if;

  prev := coalesce(st.prev_state, '{}'::jsonb);

  -- (أ) الحالة أولاً: يفتح القفل ويُفرغ الأرضية، ويُفعّل token فك الإلغاء
  update public.account_state
     set generation      = coalesce((prev->>'generation')::int, 0),
         reset_hlc       = coalesce(prev->>'reset_hlc', ''),
         reset_at        = case when prev->>'reset_at' is null then null
                                else (prev->>'reset_at')::timestamptz end,
         archive_batch   = case when prev->>'archive_batch' is null then null
                                else (prev->>'archive_batch')::uuid end,
         device_lock     = coalesce((prev->>'device_lock')::boolean, false),
         prev_state      = null,
         last_request_id = null,
         last_result     = null
   where user_id = uid;

  perform set_config('hesabati.rollback_token', st.rollback_token::text, true);

  -- (ب) الأجهزة كما كانت
  update public.devices d
     set revoked = p.revoked, revoked_at = p.revoked_at, updated_at = now()
    from public.devices_prev_state p
   where p.batch = b and p.user_id = uid and d.user_id = uid and d.device_id = p.device_id
     and (d.revoked is distinct from p.revoked);
  get diagnostics n_dev = row_count;

  perform set_config('hesabati.rollback_token', '', true);

  -- (ج) العمليات (0 صف مسموح)
  insert into public.ops (op_id, user_id, device_id, hlc, ciphertext, created_at)
  select a.op_id, a.user_id, a.device_id, a.hlc, a.ciphertext, a.created_at
    from public.ops_archive a where a.user_id = uid and a.batch = b
  on conflict (op_id) do nothing;
  get diagnostics n_ops = row_count;

  -- (5) إن لم يكن الصف موجوداً قبل أول تصفير ⇒ يُحذف كي تعود الحالة الأصلية
  if coalesce((prev->>'existed')::boolean, true) = false then
    delete from public.account_state where user_id = uid;
  else
    update public.account_state set rollback_token = null where user_id = uid;
  end if;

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
