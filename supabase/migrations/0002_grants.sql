-- Hesabati 2027 — 0002) الصلاحيات الصريحة
--
-- RLS هو الحارس الفعلي للصفوف، لكن PostgREST لا يصل إلى الجدول أصلاً
-- إن لم يكن الدور `authenticated` يملك صلاحية الجدول (خطأ 42501).
-- هذا الملف يمنح المستخدم المسجّل صلاحياته، ويسحب كل شيء من الزائر.

grant usage on schema public to authenticated;

grant select, insert, update, delete on public.keyrings to authenticated;
grant select, insert, update, delete on public.devices  to authenticated;
grant select, insert, update, delete on public.ops      to authenticated;

-- الزائر لا يملك أي صلاحية على جداول الحساب (طبقة ثانية فوق RLS).
revoke all on public.keyrings from anon;
revoke all on public.devices  from anon;
revoke all on public.ops      from anon;

-- الجداول المستقبلية في public تحصل على نفس الصلاحيات تلقائياً.
alter default privileges in schema public
  grant select, insert, update, delete on tables to authenticated;
