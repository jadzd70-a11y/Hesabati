# إثبات البند 6 — OPAQUE داخل Edge Function

> هذا المجلد لا يمسّ التطبيق ولا قاعدة البيانات ولا الحسابات. لا Migration، ولا APK.

## المعمارية المثبتة

```
        الهاتف (لاحقاً Flutter FFI)                Edge Function
   ┌──────────────────────────────┐        ┌──────────────────────────────┐
   │ wasm client instance         │        │ wasm server instance         │
   │  c_login_start → KE1 ────────┼───────►│  s_login_start → KE2         │
   │  c_login_finish(KE2) → KE3 ──┼───────►│  s_login_finish(KE3)         │
   │  export_key (لا يُرسل أبداً)  │        │  service_role (داخل الدالة)  │
   │  MK يُفكّ محلياً              │◄───────┤  توليد رابط جلسة فقط         │
   └──────────────────────────────┘        └──────────────────────────────┘
              نفس كود Rust (opaque-ke 4.0.1) — نسختان معزولتان في الذاكرة
```

## النتائج الفعلية (تشغيل `48196478737`)

الصورة الرسمية `supabase/edge-runtime:v1.81.0`، wasm حجمه **198,891 بايت**،
`sha256 f3b861e6…b5b2c32`.

```
25/25 PASS
health: memory_pages=17  flow_ttl_ms=1500
register step1/step2 → record=192 bytes
login step1 → KE2 + flow, login step2 → ticket
replay of KE3 → 409 · expired flow → 409 · dropped flow → next login fine
wrong password → no KE2 acceptance, no export key
device 2 & 3 → identical 64-byte export key, MK recovered, data row decrypts
same row under another user_id → fails (AAD)
ticket reuse → 409 · session endpoint without service_role → 501 (fail closed)
no MK / no export key / no secret field in any request body
```

## أثر تسرّب كل سرّ على حدة (لا سرّ واحد يحمي كل شيء)

| ما تسرّب | ما يستطيع المهاجم | ما لا يستطيعه |
|---|---|---|
| سجل OPAQUE فقط (192 بايت) | لا شيء عملياً | لا تخمين دون اتصال، لا انتحال، لا فكّ بيانات |
| سجل + **بذرة OPRF** (`ServerSetup`) | تخمين كلمة المرور دون اتصال بمعدل Argon2id (64MiB/t=3) | لا شيء بدون كلمة مرور قوية |
| سجل + بذرة + كلمة مرور | الوصول إلى `export_key` ⇒ فكّ غلاف MK، ثم كل البيانات | لا يلزمه شيء آخر — هنا تنتهي الحماية |
| `service_role` (داخل الدالة) | إصدار جلسات Supabase | لا يفكّ MK ولا يقرأ البيانات المشفّرة |
| قاعدة البيانات (صفوف مشفّرة) | لا شيء | لا MK، لا KEK |
| أسرار العميل (المفتاح العام للتطبيق) | لا شيء إضافي | لا صلة بالمصادقة |
| connection logs | ربط التوقيت/الحجم | لا محتوى |

**الخلاصة الصادقة:** الحماية الكاملة تتطلب **ثلاثة** أشياء معاً: قوة كلمة المرور، وحفظ **بذرة OPRF** خارج قاعدة البيانات (Vault/KMS)، وعدم تسريب `service_role`. ولا يمكن القول إن بذرة OPRF وحدها تكفي.

## منع إعادة الاستخدام (anti-replay)

1. `flow_id` عشوائي من داخل الـwasm، **يُحذف عند أول استخدام**، وصلاحية 60 ثانية (1.5ث في الاختبار).
2. `KE3` مقيّد بحالة الجلسة التي أنشأها الخادم في `KE2`؛ إعادة إرساله إلى flow آخر تفشل داخل البروتوكول نفسه.
3. `ticket` لمرة واحدة فقط، ويُحذف قبل محاولة إصدار الجلسة (فشل الإصدار لا يسمح بإعادة المحاولة).
4. لا يُعاد إرسال أي سرّ: `export_key` و MK لا يظهران في أي طلب (مُختبر نصياً).

## القيود المعروفة (PoC فقط)

- **لا قاعدة بيانات**: السجلات في ذاكرة الـisolate وتضيع عند إعادة التشغيل. الإنتاج يستخدم `credential_verifiers` مع RLS.
- **بذرة OPRF** تُولَّد داخل كل isolate. الإنتاج: `Vault` + مشاركة عبر نسخة واحدة.
- **إصدار جلسة Supabase الحقيقي غير مُختبر**: يحتاج `service_role` ومستخدماً تجريبياً في مشروعك — انظر «المتوقف».
- **لا rate limiting** على الدالة في هذه النسخة (الإنتاج: عدّاد في قاعدة البيانات + تأخير تدريجي).
- Argon2id بـ64MiB داخل wasm: زمن الهاتف غير مقيس بعد.
- في حالة النشر الفعلي تُحمَّل الـwasm من رابط مثبّت (`POC_WASM_URL`)؛ اختبار المسار المحلي هو ما تم، والمسار البعيد لم يُنفَّذ.

## المتوقف (يحتاج قرارك)

إصدار **جلسة Supabase حقيقية** والتحقق أن `user_id` نفسه قبل وبعد الدخول، مع اختبار «بريد غير موجود لا يُنشئ حساباً»: يتطلب مستخدماً تجريبياً في مشروعك ودالة منشورة تحمل `service_role`. لم أنفّذ ذلك لأنه يمسّ مشروعك الحقيقي.

---

# المرحلة 2 — الدالة المنشورة وجلسة Supabase حقيقية

## ما نُشر
- الدالة `hesabati-poc-opaque` في المشروع `wjtpbherkmlseyhsbaxz` («Hesab Demo Free»)، `verify_jwt=false`، version 2.
- ملف المصدر: `poc/edge-function/deployed_index.ts` — لا يستورد أي كود تطبيق، ولا عميل قاعدة بيانات، ولا SQL.
- لا لمس لـ`hesabati_profiles` / `ledger_entries` / `hesabati_otp_codes` / الدالة `whatsapp-otp`، ولا لتكوين المصادقة أو RLS.

## النتائج (تشغيل `48262536930`) — 23/23
- wasm يعمل **داخل الدالة المنشورة** (`memory_pages=17`, `service_role_present=true`).
- تسجيل/دخول KE1→KE2→KE3 ناجح؛ إعادة استخدام flow → 409؛ إعادة استخدام ticket → 409.
- `token_hash` ← جلسة Supabase حقيقية (`type=magiclink`, 200) و`sub` **يساوي** معرّف حساب الاختبار تماماً، والدور `authenticated`.
- عنوان غير موجود → **404 دون إنشاء حساب**، والعدد لم يتغيّر (4 → 4).
- استرجاع MK على جهازين افتراضيين: نفس `export_key` ونفس MK.

## ملاحظتان يجب أن تعرفهما
1. **`admin.generate_link` أنشأ مستخدمين فعلاً** في أول تشغيل عندما كان فحص الوجود غائباً. لذلك صار الفحص صريحاً **قبل** الاستدعاء (وإلا لَما صحّ ادعاء «لا إنشاء تلقائي»). الأثر: 3 حسابات اختبار متبقية الآن.
2. **`SUPABASE_URL` في أسرار GitHub يشير إلى مشروع آخر** (`ivdkenslvyvlzkggvpjq`) غير موجود في قائمة المشاريع المتاحة لحساب Supabase المتصل — أي أن التطبيق الحالي قد يكون مرتبطاً بمشروع لا يظهر لك هنا. هذه نقطة تحتاج تحقّقك.

## خطة الحذف (جاهزة، تُنفَّذ بموافقتك)
1. حذف الدالة: `delete_edge_function(project_ref=wjtpbherkmlseyhsbaxz, function_slug=hesabati-poc-opaque)`.
2. حذف حسابات الاختبار: `delete from auth.users where email like 'poc.opaque.%@hesabati.invalid';` (3 حالياً، والحساب الحقيقي الوحيد يبقى).
3. حذف الـworkflow المؤقت `poc-opaque-live.yml` (اختياري) وإبقاء `poc/` كوثيقة.
4. التحقق بعد الحذف: `select count(*) from auth.users;` = 1، و`list_edge_functions` تُظهر `whatsapp-otp` فقط.
5. لا شيء آخر أُنشئ: لا جدول، لا سرّ، لا migration، لا APK.
