# R50 — تقرير الجاهزية النهائي للمرحلة (أ) على Supabase الحقيقي

**التاريخ:** 2026-12-06 · **المشروع:** `ivdkenslvyvlzkggvpjq` · **الوضع:** قراءة فقط — لا كتابة، لا ترحيل، لا إلغاء جهاز، لا حذف صف.

---

## 1) الحكم

| السؤال | الجواب |
|---|---|
| هل المخطط الحقيقي يطابق افتراضات `PHASE_A_v5.sql`؟ | **نعم، مع 9 فروق موثّقة** (§6) لا يبطل أيٌّ منها الترحيل |
| هل توجد تعارضات أسماء (جدول/دالة/سياسة/trigger/فهرس)؟ | **لا — صفر تعارض** (`name_clashes = 0`) |
| هل يمكن للمرحلة (أ) أن تمسّ Hotmail؟ | **لا** (§4) |
| هل يبقى الجهاز الحالي وحده نشطاً؟ | **نعم** (§5) |
| هل تتغيّر Gmail/PIN/المفاتيح/keyring/`.hsbenc`؟ | **لا** (§5-ب) |
| **القرار** | **جاهز للتنفيذ** بشرط الالتزام بالشروط التشغيلية الأربعة (§8) |

---

## 2) الأرقام الفعلية (إحصاء حقيقي لا تقديري)

| العنصر | القيمة |
|---|---|
| `auth.users` | 2 |
| `public.ops` | **131** |
| `public.devices` | **8** |
| `public.keyrings` | 2 |
| RLS | مفعّل على **كل** جداول `public` (11 جدولاً) |
| `relforcerowsecurity` | `false` على الجميع (المالك `postgres` يتجاوز RLS — مطلوب لدوال `security definer`) |

> ملاحظة: `reltuples` يعرض 112 لـ`ops` — إحصاء قديم غير محدَّث، لا أثر له.

---

## 3) مطابقة البنية

### `ops`
| | الواقع |
|---|---|
| الأعمدة | `op_id text PK` · `user_id uuid NOT NULL` · `device_id text NOT NULL` · `hlc text NOT NULL` · `ciphertext text NOT NULL` · `created_at timestamptz NOT NULL default now()` |
| القيود | `ops_pkey(op_id)` · `ops_user_id_fkey → auth.users(id) ON DELETE CASCADE` |
| الفهارس | `ops_pkey` · `ops_user_hlc_idx (user_id, hlc)` |
| السياسات | `ops_own` — **ALL, to public** |
| Triggers | `ops_user_guard` BEFORE INSERT OR UPDATE → `ops_lock_user()` (invoker) |

### `devices`
| | الواقع |
|---|---|
| الأعمدة | `user_id` · `device_id` · `device_name` (nullable) · `wrapped_master_key NOT NULL` · `revoked bool default false` · `revoked_at` · `updated_at default now()` — **لا يوجد `created_at`** |
| المفتاح | `devices_pkey (user_id, device_id)` — مفتاح مركّب، لا عمود `id` |
| السياسات | `devices_own` — ALL, to public |

### `keyrings`
| | الواقع |
|---|---|
| الأعمدة | `user_id PK` · `password_salt` · `iterations` · `wrapped_by_password` · `wrapped_by_recovery` · `key_version default 1` · `updated_at` |
| السياسات | `keyrings_own` — ALL, to public |

**مطابقة مع ما تفترضه v5:** الدالة تنسخ `(user_id, device_id, revoked, revoked_at)` من `devices` — كلها موجودة بأنواع مطابقة ✔. وتقرأ `ops(op_id,user_id,device_id,hlc,ciphertext,created_at)` ✔. ولا تلمس `keyrings` إلا بسحب الصلاحيات ✔.

---

## 4) لماذا لا يمكن أن تمسّ المرحلة (أ) Hotmail

| الطبقة | الدليل من المخطط الحقيقي |
|---|---|
| كل دالة تبدأ بـ`uid := auth.uid()` وترفض إن كان `NULL` | `authenticator` يمرّر JWT؛ لا مسار لتنفيذ الدوال بلا مستخدم |
| `service_role` لا يملك `SELECT/INSERT` على `ops/devices/keyrings` (فقط `REFERENCES,TRIGGER,TRUNCATE`) | حتى لو استُدعيت الدالة بـ`service_role`، `auth.uid()` = NULL ⇒ استثناء |
| `postgres` يملك `bypassrls` | يمكنه القراءة، لكن الدالة تقيّد بـ`auth.uid()` لا بهوية المُنفِّذ ⇒ لا يستطيع الحذف لحساب آخر حتى من لوحة التحكم |
| `authenticated` لا يملك `DELETE` على `ops` | لا حذف مباشر أصلاً |
| الترحيل نفسه لا يحتوي أي `DELETE` على `ops` | فقط `create/drop/alter/grant` + `insert into account_state select id from auth.users` (لا يمسّ ops) |

**الخلاصة:** لا تُحذف عملية واحدة من الـ130 إلا إذا استُدعيت `purge_my_ops` بجلسة Hotmail — وهذا لن يحدث (الخيار 1: لا تسجيل دخول بـHotmail على هذا التثبيت).

---

## 5) الأجهزة والحساب والملفات

### أ) أجهزة Gmail (5) — الجهاز الحالي وحده سيبقى نشطاً
| device_id | revoked | آخر تحديث |
|---|---|---|
| `dev-a105cc61-4798-4eb1-aa36-2e8874c6ba66` ← **الحالي** | false | 2026-12-22 18:11 |
| `dev-fe935af5-76f3-4f6c-b44f-b6164aeb1f40` | false | 2026-12-21 23:29 |
| `dev-a83851f5-47a4-4183-8eeb-2acb46ffb641` | false | 2026-12-16 18:31 |
| `dev-6913f0c0-1298-432d-b5be-25c648b71c01` | false | 2026-12-14 23:58 |
| `dev-ae5f8f9a-0f09-4c69-99d5-3090a96586d7` | false | 2026-12-14 23:57 |

`updated_at` متقارب جداً (23:57 و23:58 في نفس الليلة) ⇒ **المرجَّح جهاز واحد أعيد تثبيته**، لا ثلاثة هواتف. التصفير سيُلغي 4 صفوف، والجهاز الفعلي يبقى هو `dev-a105cc61`.

أجهزة Hotmail (3، بلا تداخل مع Gmail): `dev-98262aa5…`, `dev-db499a63…`, `dev-3f82891a…` — **لن تُلغى** لأنها ليست في حساب Gmail.

### ب) ما لا يلمسه الترحيل إطلاقاً
- `keyrings`: 2 صفوف (Gmail + Hotmail) — لا `UPDATE`, لا `DELETE`. أثر الترحيل عليها: سحب `TRUNCATE/REFERENCES/TRIGGER` من `anon` و`authenticated` فقط.
- المصادقة: `auth.users` — لا تعديل. كلمة المرور و PIN محليان (PIN في SQLite) — لا يمسّهما SQL.
- `.hsbenc`: ملف محلي على الهاتف — **لا سطر واحد في أي ملف SQL يشير إليه**.

---

## 6) الفروق بين المخطط الحقيقي وملف `PHASE_A_v5.sql`

| # | الفرق | الأثر | المعالجة |
|---|---|---|---|
| D1 | السياسات القائمة `to public` لا `to authenticated` | لا أثر: `anon` بلا صلاحيات جداول | v5 تنشئ سياساتها `to authenticated`؛ مقبول. يمكن تغييرها إلى `to public` للتطابق التام |
| D2 | `devices` مفتاحه مركّب `(user_id, device_id)` | لا أثر | لا يحتاج تعديلاً |
| D3 | `keyrings` فيه `password_salt` و`updated_at` | لا أثر | v5 لا يلمس الجدول |
| D4 | يوجد trigger قائم `ops_user_guard → ops_lock_user()` (يفحص `new.user_id <> auth.uid()`) | **لا تعارض**: يبقى ويعمل مع `ops_insert_lock` (الترتيب الأبجدي: `ops_insert_lock` ثم `ops_user_guard`) | لا يُحذف. يجب التأكد أن أي `raise` منه يظهر للمستخدم كخطأ RLS لا كعطل |
| D5 | `authenticated` يملك `TRUNCATE, REFERENCES, TRIGGER` على الجداول الثلاثة | v5 تسحبها | لا يستخدمها التطبيق (تم فحص كل استعلاماته) |
| D6 | `anon` يملك `TRUNCATE/REFERENCES/TRIGGER` أيضاً | v5 تسحبها | آمن |
| D7 | `service_role` لا يملك `SELECT/INSERT` على الجداول الثلاثة، لكنه `bypassrls` | لا أثر على الترحيل | يعني: لا يمكن استعمال لوحة التحكم لتنفيذ دوال التصفير — وهذا **مطلوب** |
| D8 | جدول متروك `_test_backup_20261214` (0 صفوف، RLS مفعّل، بلا سياسات، منح `anon` فقط `REFERENCES/TRIGGER/TRUNCATE`) | لا خطر بيانات | **خارج نطاق الترحيل**؛ يُنصح بحذفه يدوياً لاحقاً |
| D9 | جداول OPAQUE (`credential_verifiers`, `keyring_wraps`, `opaque_flows`, `hesabati_opaque_*`) | لا علاقة | v5 لا يلمسها |

**لا فروق جوهرية تمنع التنفيذ.** صفر تعارض أسماء في: `account_state`, `ops_archive`, `reset_requests`, `devices_prev_state`, `ops_insert_lock`, `ops_insert_guard`, `devices_insert_guard`, `devices_no_unrevoke`, `account_state_bootstrap`, `ops_select_own`, `ops_insert_active_device`, `ops_archive_user_batch_idx`, `reset_requests_user_idx`.

---

## 7) الصلاحيات: قبل ⟶ بعد

| الكائن | `anon` قبل | `anon` بعد | `authenticated` قبل | `authenticated` بعد | `service_role` |
|---|---|---|---|---|---|
| `ops` | TRUNCATE, REFERENCES, TRIGGER | **لا شيء** | SELECT, INSERT, **TRUNCATE, REFERENCES, TRIGGER** | SELECT, INSERT | بلا تغيير |
| `devices` | TRUNCATE, REFERENCES, TRIGGER | **لا شيء** | SELECT, INSERT, UPDATE + TRUNC/REF/TRIG | SELECT, INSERT, UPDATE | بلا تغيير |
| `keyrings` | TRUNCATE, REFERENCES, TRIGGER | **لا شيء** | SELECT, INSERT, UPDATE + TRUNC/REF/TRIG | SELECT, INSERT, UPDATE | بلا تغيير |
| `account_state` | — | لا شيء | — | **SELECT** فقط (RLS: صفّه) | بلا منح |
| `ops_archive` | — | لا شيء | — | **SELECT** فقط (RLS: صفّه) | بلا منح |
| `reset_requests` | — | لا شيء | — | **SELECT** فقط | بلا منح |
| `devices_prev_state` | — | لا شيء | — | **SELECT** فقط | بلا منح |
| الدوال | — | `REVOKE ALL` | — | EXECUTE على 3 دوال فقط | بلا منح |
| Schema `public` CREATE لـ`authenticated` | **false** ✔ | false | | | |

`unlock_my_devices` تُحذف نهائياً ⇒ لا وصول عام لفتح القفل.

---

## 8) ترتيب التنفيذ والفشل في المنتصف والتراجع

### ترتيب مقترح (نافذة واحدة، تطبيق في وضع الخمول)
1. نسخة `.hsbenc` حديثة + التأكد من كلمة مرورها.
2. تنفيذ `PHASE_A_v5.sql` كاملاً (ملف واحد).
3. تحقق سريع بالقراءة: `select count(*) from account_state;` (يجب 2)، `select count(*) from ops;` (131)، بصمة Hotmail.
4. تشغيل `SELFTEST` إن أردت (اختياري، يحتاج جلسة مستخدم).
5. بعد ذلك فقط: بناء `v1.1.14` ثم تنفيذ التصفير من التطبيق.

### الفشل في المنتصف
الملف موضوع بين `BEGIN … COMMIT`، وكل عباراته **DDL/DML قابلة للتراجع** (لا `CREATE INDEX CONCURRENTLY`، لا `VACUUM`):

> أي خطأ ⇒ تُلغى كل العبارات ⇒ الحالة كما كانت تماماً. لا حالة جزئية.

**الاستثناء الوحيد:** انقطاع اتصال SQL Editor بعد `COMMIT` — هنا الترحيل يكون مكتملاً (وهذا مقبول لأنه لا يحذف شيئاً).

### التراجع بعد النجاح
- إذا **لم** تُنفَّذ أي تصفير: `MIGRATION_ROLLBACK_v5.sql` (مرفق) يعيد كل شيء (بما فيها `ops_own` والصلاحيات) ويحذف الجداول الجديدة الفارغة.
- إذا **نُفِّذ** تصفير: لا تستعمل ملف التراجع الكامل (سيُسقط الأرشيف) — استعمل `ops_reset_rollback` أولاً، أو احتفظ بـ`ops_archive`.

### مخاوف تشغيلية
- **DDL يأخذ ACCESS EXCLUSIVE** على `ops/devices/keyrings` لحظياً ⇒ أي رفع متزامن ينتظر أو يفشل بـ`deadlock timeout`. نفّذها والتطبيق مغلق.
- 131 صفاً فقط ⇒ زمن التنفيذ متوقع أقل من ثانية، لكن **لم أقِسه على المشروع** (لا كتابة).

---

## 9) ما لم يُتحقَّق منه (تصريح صريح)

| البند | السبب |
|---|---|
| زمن تنفيذ الترحيل الفعلي | يتطلب كتابة |
| سلوك دوال التصفير على هذا المشروع | لم تُنشأ بعد |
| كلفة `ops_insert_lock` على 131 صفاً | لا قياس |
| ملف `.hsbenc` | محلي، لا وصول له من هنا |

---

## 10) القرار

**جاهز للتنفيذ** — الشروط: نسخة احتياطية (1)، نافذة خمول (2)، نشر `v1.1.14` أولاً (3، موصى به)، وعدم تنفيذ تراجع كامل بعد تصفير (4).
