-- Hesabati 2027 — 0002) الصلاحيات الدنيا
--
-- RLS هو الحارس الفعلي للصفوف، لكن PostgREST لا يصل إلى الجدول أصلاً
-- إن لم يكن الدور `authenticated` يملك صلاحية الجدول (خطأ 42501).
--
-- المشتقة من الكود الفعلي (lib/sync/http_transport.dart):
--   keyrings: upsert (INSERT+UPDATE) + SELECT
--   devices : upsert + PATCH + SELECT
--   ops     : إدراج فقط + SELECT   (سجل ملحق؛ الحذف tombstone كعملية جديدة)
--
-- لا DELETE: لا تستخدمه طبقة النقل إطلاقاً.
-- لا ALTER DEFAULT PRIVILEGES: زائد، ويمنح جداول مستقبلية بلا داعٍ.
-- لا GRANT USAGE ON SCHEMA: موجود أصلاً في Supabase (الخطأ المرصود كان بمستوى الجدول).

grant select, insert, update on public.keyrings to authenticated;
grant select, insert, update on public.devices  to authenticated;
grant select, insert         on public.ops      to authenticated;
