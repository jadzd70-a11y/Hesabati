-- تراجع يدوي (لا يُنفَّذ تلقائياً): يزيل ما أضافه ترحيل صفحات المالك.
-- لا يحذف أي بيانات مالية، ولا يمسّ auth.users.
-- ملاحظة: حذف العمود domain يُسقط عمليات الصفحتين من `ops` إن وُجدت.
begin;

drop trigger if exists ops_owner_domain_guard on public.ops;
drop function if exists public.ops_owner_domain_guard();
delete from public.ops where domain is not null;
alter table public.ops drop column if exists domain;

drop function if exists public.is_owner();
drop policy if exists owner_identities_read_own on public.owner_identities;
drop table if exists public.owner_identities;

commit;
