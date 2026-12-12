# مراجعة أمنية للقراءة فقط — سياسات RLS في حساباتي 2027

**التاريخ:** 2026-12-06
**المصدر:** `supabase/migrations/0001_hesabati_core.sql` (المطبّق) و`0002_grants.sql` (غير مطبّق)
**النطاق:** الجداول `public.keyrings`، `public.devices`، `public.ops`
**لم يُنفَّذ أي تغيير على أي مشروع Supabase.**

---

## 1) السياسات الموجودة فعلاً

الملف يُنشئ **ثلاث سياسات فقط**، واحدة لكل جدول، ولا يوجد أي سياسة أخرى
(تحقّق: `grep -n "create policy" 0001_hesabati_core.sql` ⇒ 3 نتائج، و`drop policy if exists`
قبل كل واحدة يمنع بقايا تشغيل سابق بنفس الاسم).

```sql
alter table public.keyrings enable row level security;
alter table public.devices  enable row level security;
alter table public.ops      enable row level security;

create policy keyrings_own on public.keyrings
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

create policy devices_own on public.devices
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);

create policy ops_own on public.ops
  for all using (auth.uid() = user_id) with check (auth.uid() = user_id);
```

ملاحظة إلزامية: هذا يصف **ملفات المستودع**. لا أملك صلاحية قراءة `pg_policies` من
المشروع، لذا لا أستطيع أن أشهد أن قاعدة البيانات لا تحوي سياسة قديمة إضافية
أُضيفت يدوياً. الإثبات العملي لذلك هو الاختبارات 3 و4 و5b و5c في CI.

---

## 2) تغطية العمليات الأربع

سياسة `FOR ALL` تنطبق على الأوامر الأربعة، لكن لكل أمر قاعدة مختلفة في Postgres:

| العملية | `USING` | `WITH CHECK` | الأثر الفعلي |
|---|---|---|---|
| `SELECT` | ✅ يُقيَّم | — | يرى صفوفه فقط |
| `INSERT` | — (يُهمَل) | ✅ يُقيَّم | لا يستطيع كتابة صف باسم مستخدم آخر |
| `UPDATE` | ✅ (أي صفوف يُسمح باستهدافها) | ✅ (الصف الناتج) | لا يستطيع تعديل صف غيره، ولا نقل صفه إلى غيره |
| `DELETE` | ✅ يُقيَّم | — | لا يستطيع حذف إلا صفوفه |

**الخلاصة:** `WITH CHECK` موجود على الجداول الثلاثة، فلا يوجد فتح من نوع
«USING فقط» الذي يسمح بكتابة صفوف مستخدم آخر. ✅

---

## 3) تحقّق «A لا يلمس بيانات B» — برهان من النص نفسه

كل مسند في كل سياسة هو `auth.uid() = user_id` بلا استثناء:

- `auth.uid()` مشتق من JWT الموقّع، وليس من جسم الطلب، فلا يمكن انتحاله بحقل في الـJSON.
- JWT الخاص بـA يعطي `uid_A`. صفوف B تحمل `user_id = uid_B ≠ uid_A`.
- لذا: `SELECT` لا يُرجعها، `UPDATE` لا يستهدفها، `DELETE` لا يحذفها،
  و`INSERT` بمعرّف B يُرفض بسبب `WITH CHECK`.

طبقة ثانية على `ops` فقط:

```sql
create trigger ops_user_guard before insert or update on public.ops
  for each row execute function public.ops_lock_user();
-- يرفع استثناءً إن كان new.user_id <> auth.uid()
```

**قيد معروف (لا أُخفيه):** إن كان `auth.uid()` فارغاً فإن `new.user_id <> auth.uid()`
يعطي `NULL` ولا يرفع استثناءً. أثره صفر عملياً لأن دور `anon` لا يملك أي صلاحية
جدول (مُثبت بالاختبارين 5b و5c)، ولأن `WITH CHECK` يرفض الصف في هذه الحالة أيضاً.
يبقى الـtrigger دفاعاً في العمق؛ لا حاجة لحذفه.

---

## 4) مراجعة `ALTER DEFAULT PRIVILEGES`

```sql
alter default privileges in schema public
  grant select, insert, update, delete on tables to authenticated;
```

| السؤال | الجواب |
|---|---|
| هل يمنح شيئاً اليوم؟ | **لا.** يخصّ الجداول التي تُنشأ **بعد** تنفيذه فقط. |
| هل التطبيق يحتاجه؟ | **لا.** لا يوجد جدول جديد مخطط له. |
| ما خطره؟ | يمنح كل مستخدم مسجّل صلاحيات كاملة تلقائياً على أي جدول يُنشأ مستقبلاً في `public`. لو أُنشئ جدول بلا RLS لاحقاً، صار مكشوفاً بصمت. |
| القرار | **يُحذف.** لا فائدة، ويخالف مبدأ الحد الأدنى. |

---

## 5) الصلاحيات الدنيا الفعلية — مشتقة من الكود لا من التخمين

من `lib/sync/http_transport.dart`، الأفعال المستخدمة هي **POST وGET وPATCH فقط**؛
لا يوجد أي `DELETE` في طبقة النقل أصلاً.

| الجدول | العمليات في الكود | الصلاحية الدنيا |
|---|---|---|
| `keyrings` | `POST ?on_conflict=user_id` (upsert) + `GET` | `SELECT, INSERT, UPDATE` |
| `devices` | `POST ?on_conflict=user_id,device_id` + `PATCH` + `GET` | `SELECT, INSERT, UPDATE` |
| `ops` | `POST ?on_conflict=op_id` (إدراج فقط، سجل ملحق) + `GET` | `SELECT, INSERT` |

`ops` **بلا UPDATE وبلا DELETE**: السجل ملحق، والحذف يُعبَّر عنه بـtombstone كعملية جديدة.

`grant usage on schema public` **غير لازم**: رسالة الخطأ الحقيقية من مشروعك كانت
`permission denied for table keyrings` (مستوى الجدول)، ولو كان `USAGE` مفقوداً
لظهرت `permission denied for schema public`. أي أن الصلاحية موجودة أصلاً. ✅

`revoke all ... from anon` **غير لازم أيضاً** كحد أدنى: الاختباران 5b و5c أثبتا أن
الزائر محجوب. لكنه سطر توثيقي غير مؤذٍ إن أردت تثبيت النية.

### SQL النهائي الأدنى (3 أسطر)

```sql
grant select, insert, update on public.keyrings to authenticated;
grant select, insert, update on public.devices  to authenticated;
grant select, insert         on public.ops      to authenticated;
```

---

## 6) ملاحظات إضافية من المراجعة

| # | الملاحظة | الخطورة | القرار |
|---|---|---|---|
| F1 | `ops.op_id` مفتاح أساسي **عالمي**: محاولة إدراج معرّف يملكه مستخدم آخر تعطي `23505` بدل نجاح ⇒ كشف وجود معرّف (oracle). ونظرياً «حرق» معرّف عبر الإدراج المسبق ثم `resolution=ignore-duplicates` يُسقط عملية الضحية. | منخفضة | المعرّفات تُولَّد بـ`uuidV4()` من `Random.secure()` (122 بت عشوائية) ⇒ التخمين مستحيل عملياً. التحصين الاختياري: `primary key (user_id, op_id)` في هجرة مستقلة مع اختبار. |
| F2 | مشغّل الخادم (مفتاح `service_role`/`BYPASSRLS`) يقرأ كل الصفوف. | معلوماتي | يرى: `user_id`, `device_id`, `hlc`, `created_at`, طول النص المشفّر، وتكرار العمليات زمنياً. لا يرى: المبالغ، أسماء العمليات، الملاحظات — كلها داخل `ciphertext` بـAEAD. هذا حدّ تصميم E2EE وليس ثغرة. |
| F3 | السياسات مكتوبة `FOR ALL` بدل تفصيلها لكل أمر. | معلوماتي | صحيحة وظيفياً. التفصيل يحسّن قابلية التدقيق فقط، بلا مكسب أمني. |
| F4 | لا `FORCE ROW LEVEL SECURITY`. | لا ينطبق | مالك الجداول `postgres`، وPostgREST لا يتصل بهوية المالك. |
| F5 | لا صلاحية `DELETE` على أي جدول بعد التصحيح. | — | يمنع الحذف العرضي من طبقة الـAPI كلياً. |

---

## 7) الحكم

- التغطية: SELECT / INSERT / UPDATE / DELETE — **مغطّاة كلها**، و`WITH CHECK` موجود. ✅
- العزل A↔B: **مضمون نصياً** بمسند واحد موحّد، ومدعوم بـtrigger على `ops`. ✅
- `ALTER DEFAULT PRIVILEGES`: **يُحذف** — زائد وواسع. ❌
- SQL الأدنى: **3 أسطر** أعلاه، بلا `USAGE` وبلا `REVOKE` وبلا `DELETE`.

**لم أُجرِ أي تعديل على المشروع، ولم أطلب تشغيل شيء قبل إتمام هذا الإثبات.**
الإثبات العملي النهائي سيأتي من الاختبارات 3 (عزل)، 4 (انتحال)، 5 (مزامنة)،
6 (استرجاع) بعد تطبيق الصلاحيات.
