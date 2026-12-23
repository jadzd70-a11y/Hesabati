-- Hesabati — صفحات المالك (لوحة الترقيم + السلع): إضافي محض.
--
-- المبدأ: لا حذف، لا تعديل لأي جدول مالي، لا تغيير في حسابات المستخدمين أو
-- نظام الدخول، لا مفاتيح جديدة. كل ما هنا إضافي ويمكن تشغيله مرتين بأمان.
--
-- 1) هوية المالك على الخادم (مصدر الحقيقة الوحيد).
-- 2) دالة is_owner() محصّنة (SECURITY DEFINER) لا يمكن للمستخدم تعديلها.
-- 3) عمود domain على ops + حرس يمنع أي حساب غير مالك من رفع عمليات
--    الصفحتين (42501) حتى لو عدّل التطبيق أو استخدم REST مباشرة.
-- 4) تعيين المالك الحالي بالإدراج فقط — بلا أي مساس بـ auth.users.

begin;

-- 1) جدول هوية المالك
create table if not exists public.owner_identities (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  label      text,
  created_at timestamptz not null default now()
);

alter table public.owner_identities enable row level security;

drop policy if exists owner_identities_read_own on public.owner_identities;
create policy owner_identities_read_own on public.owner_identities
  for select using (auth.uid() = user_id);

-- لا سياسة insert/update/delete إطلاقاً: أي محاولة من مستخدم عادي تُرفض.
-- الإدارة عبر service_role فقط (يتجاوز RLS)، أو بترحيل SQL كالذي هنا.
revoke all on public.owner_identities from anon, authenticated;
grant select on public.owner_identities to authenticated;

-- مالك واحد فقط (صف واحد كحدّ أقصى)
create unique index if not exists owner_identities_single_idx
  on public.owner_identities ((true));

-- 2) دالة التحقق
create or replace function public.is_owner()
returns boolean
language sql
stable
security definer
set search_path = public, pg_temp
as $$
  select exists (
    select 1 from public.owner_identities where user_id = auth.uid()
  );
$$;

revoke all on function public.is_owner() from public;
grant execute on function public.is_owner() to authenticated;

-- 3) نطاق العملية على ops (إضافي؛ القيم القديمة تبقى null = عمليات مالية)
alter table public.ops add column if not exists domain text;

create or replace function public.ops_owner_domain_guard()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.domain is null then
    return new;
  end if;
  if new.domain not in ('owner_plates', 'owner_goods') then
    raise exception 'domain غير معروف: %', new.domain using errcode = '22023';
  end if;
  if not public.is_owner() then
    raise exception 'هذه البيانات خاصّة بمالك التطبيق فقط' using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists ops_owner_domain_guard on public.ops;
create trigger ops_owner_domain_guard
  before insert or update on public.ops
  for each row execute function public.ops_owner_domain_guard();

-- 4) تعيين المالك (إدراج فقط، idempotent)
insert into public.owner_identities (user_id, label)
values ('df401832-98cc-4bdd-a065-a106aed94645', 'app owner')
on conflict (user_id) do nothing;

commit;
