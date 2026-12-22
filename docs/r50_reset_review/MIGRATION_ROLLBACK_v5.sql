-- =====================================================================
-- R50 — تراجع عن المرحلة (أ) وحدها (لا عن التصفير)
-- للمراجعة فقط — **لم يُنفَّذ**.
--
-- ⚠️ لا تستعمل هذا الملف إذا نُفِّذ تصفير واحد على الأقل:
--    يُسقط ops_archive ⇒ تفقد أرشيف العمليات المحذوفة نهائياً.
--    في تلك الحالة: استعمل ops_reset_rollback() أولاً، أو احتفظ بالجداول.
--
-- الاستعمال الصحيح: قبل أي تصفير، للعودة بالكامل إلى ما قبل PHASE_A_v5.sql.
-- =====================================================================
begin;

-- 1) الدوال
drop function if exists public.purge_my_ops(text, text, uuid);
drop function if exists public.complete_my_reset(uuid);
drop function if exists public.ops_reset_rollback(uuid);
drop function if exists public.ops_insert_guard();
drop function if exists public.devices_insert_guard();
drop function if exists public.devices_no_unrevoke();
drop function if exists public.account_state_bootstrap();

-- 2) الـTriggers
drop trigger if exists ops_insert_lock on public.ops;
drop trigger if exists devices_revocation_one_way on public.devices;
drop trigger if exists devices_insert_lock on public.devices;
drop trigger if exists account_state_bootstrap on auth.users;

-- 3) سياسة ops الأصلية (كما كانت: ALL, to public)
drop policy if exists ops_select_own on public.ops;
drop policy if exists ops_insert_active_device on public.ops;
create policy ops_own on public.ops for all to public
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- 4) الصلاحيات الأصلية كما رُصدت في 2026-12-06
grant truncate, references, trigger on public.ops, public.devices, public.keyrings
  to anon, authenticated;

-- 5) الجداول الجديدة (فارغة قبل أي تصفير)
drop table if exists public.devices_prev_state;
drop table if exists public.reset_requests;
drop table if exists public.ops_archive;
drop table if exists public.account_state;

commit;

-- التحقق بعد التراجع (قراءة فقط):
--   select tablename, policyname, cmd, roles::text from pg_policies
--    where schemaname='public' and tablename='ops';          -- ops_own / ALL / {public}
--   select count(*) from public.ops;                          -- 131
