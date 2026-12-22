# تفريغ مشروع Hesabati-Cloud بالكامل (بموافقة صريحة)

**التاريخ:** 2026-12-14 · **المشروع:** `ivdkenslvyvlzkggvpjq` · **المصدر:** استعلامات مباشرة على قاعدة المشروع
(لا CI، لا استنتاج). **الحذف نهائي ولا رجعة فيه.**

---

## 1) الجرد الكامل قبل الحذف

### الحسابات (13)

| uid | الحساب | أُنشئ | ops | devices | keyrings |
|---|---|---|---|---|---|
| `1c3e1052` | `jaouadkey66@…` | 12-08 | 2 | 1 | 1 |
| `3055c693` | `jadzd70@…` | 12-08 | 1 | 1 | 1 |
| `381fddc7` | `jawadzaied1988@…` | 12-08 | 0 | 1 | 1 |
| `212b33f0` | `jawed_444@…` | 12-12 | 0 | 2 | 1 |
| `2212beb1` | clean.reset… | 12-14 | 8 | 6 | 1 |
| `bb139c1a` | hesabati.a… | 12-14 | 7 | 1 | 1 |
| `f8fe1cd7` | hesabati.b… | 12-14 | 0 | 0 | **0** |
| `64110e81` | p3n6e… | 12-14 | 0 | 0 | 1 |
| `faa217c5` | p0hsp… | 12-14 | 0 | 0 | 1 |
| `679c7f1d` | p2126…9408 | 12-14 | 11 | 2 | 1 |
| `c9888eb7` | p2126…9842 | 12-14 | 0 | 4 | 1 |
| `60177a4c` | hesabati.c… | 12-14 | 0 | 3 | 1 |
| `e54b12b6` | hesabati.app… | 12-14 | 4 | 5 | 1 |

### الصفوف في كل جدول (قبل → بعد)

| الجدول | قبل | بعد |
|---|---|---|
| `auth.users` | 13 | **0** |
| `auth.identities` | 13 | **0** |
| `auth.sessions` | 34 | **0** |
| `auth.refresh_tokens` | 37 | **0** |
| `ops` | 33 | **0** |
| `devices` | 26 | **0** |
| `keyrings` | 12 | **0** |
| `keyring_wraps` | 0 | 0 |
| `credential_verifiers` | 0 | 0 |
| `auth_attempts` | 0 | 0 |
| `opaque_flows` | 0 | 0 |
| `hesabati_opaque_flows` | 0 | 0 |
| `hesabati_opaque_verifiers` | 0 | 0 |
| `hesabati_opaque_attempts` | 0 | 0 |
| `_test_backup_20261214` | 314 | **0** |
| `auth.mfa_factors` | 0 | 0 |
| `storage.objects` | 0 | 0 |

**المنفَّذ:** `delete from auth.users` (13) + `delete from public._test_backup_20261214` (314).
لا `DROP`، لا `TRUNCATE`، لا `ALTER`، ولا أي Migration.

## 2) البنية والسياسات: مطابقة حرفياً (بصمات)

| القياس | قبل | بعد |
|---|---|---|
| `policies_md5` (كل السياسات) | `08804efc20e2ccac0e8c029ddb1c4cf8` | **مطابق** |
| `columns_md5` (كل الأعمدة والأنواع والافتراضيات) | `f4b40ef9176828bdb9e2cab9c61edacc` | **مطابق** |
| الجداول | 11 | 11 |
| جداول عليها RLS | 11 | 11 |
| القيود (constraints) | 77 | 77 |
| الفهارس | 15 | 15 |
| دوال `public` | 2 | 2 |

السياسات الخمس كما هي: `ops_own` · `devices_own` · `keyrings_own` · `kw_select_own` · `cv_select_own`
— كلها `auth.uid() = user_id` (SELECT/ALL) ولم تُمسّ.

## 3) الإعدادات والمفاتيح والوظائف

| العنصر | قبل | بعد |
|---|---|---|
| `site_url` | `…/functions/v1/hesabati-recovery` | **مطابق** |
| `uri_allow_list` | 4 قيم (App Link + مخصص + function) | **مطابق** |
| `jwt_exp` / `disable_signup` / `mailer_autoconfirm` | 3600 / false / true | **مطابق** |
| مزودو الدخول | email + google | **مطابق** |
| `password_min_length` / `rate_limit_email_sent` | 6 / 2 | **مطابق** |
| مفاتيح API | 4 (anon, service_role, publishable, secret) | **4 كما هي** |
| Edge Functions | `hesabati-recovery` ACTIVE (v1, verify_jwt=false) | **ACTIVE كما هي** |
| Migrations مسجّلة | 0 | 0 (لم أُنشئ أي واحدة) |

## 4) خارج النطاق (لم يُمسّ)

- **ملفات الهاتف المحلية:** لا وصول لي إليها؛ لم يُنفَّذ أي أمر عليها.
- **الكود وAPK:** `git diff d013bbe..HEAD -- lib android pubspec.yaml` = **0 سطر**.
  هذه الجولة لم تعدّل أي برنامج؛ أُضيف مستند فقط.
- **مشروع Supabase والجداول وRLS والوظائف:** باقية كما هي.

## 5) ملاحظات صريحة

1. الحذف **نهائي**: لا نسخة احتياطية باقية (طُلب حذفها، وقد حُذفت).
2. جدول `_test_backup_20261214` **بقي فارغاً** (0 صف) حفظاً للبنية؛ يمكن حذفه لاحقاً بأمر واحد إن أردت.
3. الحسابات الأربعة الشخصية حُذفت أيضاً **بطلبك الصريح** — بياناتها السحابية غير قابلة للاستعادة.
4. أي تطبيق على الهاتف ما زال يحمل جلسة/بيانات محلية سيرى «الحساب غير موجود» عند أول مزامنة؛
   الملفات المحلية نفسها لم تُحذف.
