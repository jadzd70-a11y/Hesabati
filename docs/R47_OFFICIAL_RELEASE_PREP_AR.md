# R47 — تحضير الإصدار الرسمي `ma.hesabati.app` (تحضير فقط، بلا بناء وبلا نشر)

**الفرع:** `arena/a2fb9b3b-hesabati` · **التاريخ:** 2026-12-06
**الحالة:** لم يُبنَ أي APK، ولم يُنشر أي شيء، ولم يُلمس Supabase ولا المفاتيح ولا البيانات ولا التشفير.
كل ما في هذا الملف **تحضير داخل المستودع** قابل للمراجعة والإلغاء.

استناداً إلى قراراتك السبعة: مفتاح Release دائم، أسرار Supabase من GitHub Secrets (بعد فحص
وجودها)، اعتماد `ma.hesabati.app://auth-callback`، `publish_github_release=false`، عدم المساس
بـ Preview، لا Backfill/Migration/MasterKey، ولا بناء قبل اكتمال B1–B4.

---

## 1. ما نُفِّذ الآن (داخل المستودع فقط)

| # | التغيير | الملف | الأثر |
|---|---|---|---|
| 1 | مصدر واحد لمخطط العودة: الافتراضي `ma.hesabati.app` مع إمكان تجاوزه في بناء المعاينة عبر `--dart-define=AUTH_CALLBACK_SCHEME` | `lib/sync/auth_callback.dart` (جديد) | لا نص مكرّر في 4 مواضع بعد اليوم |
| 2 | استهلاك المصدر الواحد بدل النص الحرفي | `lib/sync/oauth_link.dart`، `lib/sync/recovery_redirect.dart`، `lib/ui/auth/email_register_screen.dart`، `lib/sync/recovery_link.dart` | نفس السلوك، مخطط رسمي |
| 3 | المخطط في المانيفست يأتي من Gradle: رسمي = `ma.hesabati.app`، معاينة = `ma.hesabati.preview` | `android/app/src/main/AndroidManifest.xml` + `android/app/build.gradle.kts` | قناتان بمخططين صحيحين تلقائياً |
| 4 | **B2:** قراءة `SUPABASE_URL`/`SUPABASE_ANON_KEY` من الأسرار إلى `supabase_env.json` بلا طباعة قيم، وفشل صريح إن كانت ناقصة أو إن كان المفتاح `sb_secret_` | `.github/workflows/build-android.yml` | يستحيل بناء APK بلا دخول/مزامنة |
| 5 | البناء الرسمي يمرّر `--dart-define-from-file=supabase_env.json` + `GOOGLE_WEB_CLIENT_ID` + `AUTH_CALLBACK_SCHEME` | نفس الملف، خطوة البناء | إغلاق B2 فعلياً |
| 6 | `publish_github_release` صار **false** افتراضياً | نفس الملف | لا نشر تلقائي؛ الناتج قطعة أثرية فقط |
| 7 | سير عمل فحص جديد يطبع **وجود** الأسرار فقط (موجود/ناقص) بلا أي قيمة | `.github/workflows/release-preflight.yml` (جديد) | إجابة سؤالك: هل أسرار Supabase موجودة؟ |
| 8 | أداة تحضير/فحص `assetlinks.json` للحزمتين | `tools/make_assetlinks.py` (جديد) | تُخرج الملف النهائي أو تفحصه، ولا تنشر |
| 9 | استثناء `supabase_env.json` من Git | `.gitignore` | لا يمكن أن يُرفع سهواً |
| 10 | اختبارات المخطط/المانيفست/روابط المعاينة محدَّثة | `test/app_links_manifest_test.dart`، `test/email_account_flow_test.dart`، `test/recovery_deep_link_test.dart` | التأكيد أن المعاينة تبقى مقبولة، والرسمي يُعلن صراحة |

**لم يُلمس:** `lib/data/*`، `backup_crypto.dart`، `db_key_store.dart`، أي حساب أو معادلة مالية،
أي جدول في Supabase، أي ملف على الهاتف، ومفتاح التوقيع لم يُنشأ.

---

## 2. حالة البوابات بعد التحضير

| البوابة | جاهز في الكود | ينتظر | من ينفّذ |
|---|---|---|---|
| **B1** مفتاح Release دائم | ✅ decode + `key.properties` + رفض مفاتيح Debug + بصمة في `version.json` (كان جاهزاً) | الأسرار الأربعة (+ بصمة) | **أنت** (خطوات §3) |
| **B2** مفاتيح Supabase | ✅ صار مفروضاً ويفشل بلا أسرار | التأكد من وجود السرّين | **فحص §3-ب** ثم أنت إن كانت ناقصة |
| **B3** مخطط `ma.hesabati.app` | ✅ الكود + المانيفست | إضافة المخطط إلى `uri_allow_list` | **موافقتك** ثم تنفيذ واحد |
| **B4** assetlinks للرسمي | ✅ أداة جاهزة | بصمة الشهادة الحقيقية (تأتي من B1) + موافقتك | بعد B1 |

---

## 3. المطلوب منك (من الهاتف فقط، بلا حاسوب)

### أ) B1 — إنشاء مفتاح Release الدائم (مرة واحدة، ثم لا يتغيّر أبداً)

في Termux:

```bash
pkg update
pkg install -y openjdk-17 coreutils
cd ~
keytool -genkeypair -v -keystore hesabati-release.jks -storetype JKS \
  -keyalg RSA -keysize 4096 -validity 10000 -alias hesabati_release \
  -dname "CN=Hesabati Official, OU=Mobile, O=Hesabati, L=Fes, ST=Fes-Meknes, C=MA"
```

- سيطلب كلمة مرور المخزن (مرتين) ثم كلمة مرور المفتاح. **لن تظهر على الشاشة.**
- يمكن أن تكون كلمتان مختلفتان أو واحدة. سجّلهما خارج الهاتف (ورقة/مدير كلمات مرور).

بصمة الشهادة (ليست سراً، ستُستخدم في `assetlinks.json` وفي تثبيت البصمة داخل CI):

```bash
keytool -list -v -keystore hesabati-release.jks -alias hesabati_release | grep -i "SHA256:"
```

نسخة احتياطية — **فقدان هذا الملف يعني عدم القدرة على تحديث التطبيق مستقبلاً**:

```bash
cp hesabati-release.jks /sdcard/Download/
# ثم انسخ الملف من Download إلى مكانين منفصلين (تخزين سحابي خاص + ذاكرة خارجية)
```

تحويله إلى Base64 للرفع إلى GitHub:

```bash
base64 -w0 hesabati-release.jks > hesabati-release.b64
wc -c hesabati-release.b64      # الحجم فقط، لا تطبع المحتوى
```

ثم من متصفح الهاتف: `github.com/jadzd70-a11y/Hesabati` → **Settings → Secrets and variables →
Actions → New repository secret**، وأضف بالأسماء الدقيقة:

| اسم السر | القيمة |
|---|---|
| `KEYSTORE_BASE64` | محتوى ملف `hesabati-release.b64` كاملاً (سطر واحد) |
| `KEYSTORE_PASSWORD` | كلمة مرور المخزن |
| `KEY_ALIAS` | `hesabati_release` |
| `KEY_PASSWORD` | كلمة مرور المفتاح |
| `EXPECTED_CERT_SHA256` | بصمة SHA-256 من الأمر أعلاه (اختياري لكن مستحسن: يمنع أي مفتاح آخر من البناء) |

بعد الإضافة: `rm hesabati-release.b64` وامسح الحافظة (Clipboard) في الهاتف.
**لا ترسل أي كلمة مرور أو الملف في المحادثة.** الملف `.jks` محجوب عن Git مسبقاً.

### ب) B2 — هل أسرار Supabase موجودة؟

لا أستطيع قراءة قائمة الأسرار برمجياً (صلاحية الرمز الآلي لا تسمح: 403)، ولا يجوز اختراع قيم.
الطريقة الآمنة التي أضفتها:

1. GitHub → **Actions** → **«Official release preflight (secret presence only)»** → **Run workflow**.
2. يطبع جدولاً: `SUPABASE_URL: موجود/ناقص`، `SUPABASE_ANON_KEY: موجود/ناقص`، وكذا مفاتيح
   B1 — **بلا أي قيمة**. هذه هي الإجابة الموثوقة الوحيدة.

إن كانت ناقصة: Supabase Dashboard → مشروع `ivdkenslvyvlzkggvpjq` → **Project Settings → API** →
`Project URL` و`publishable`/`anon` key → أضفهما في GitHub Secrets بالأسماء `SUPABASE_URL`
و`SUPABASE_ANON_KEY` (اختياري لدخول Google: `GOOGLE_WEB_CLIENT_ID`).
البناء الرسمي الآن **يفشل** إن كانا ناقصين، ويرفض `sb_secret_` (المفتاح السري لا يُوضع في تطبيق).

### ج) B3 — مخطط `ma.hesabati.app` (يحتاج موافقتك قبل التنفيذ)

**الحالي في Supabase (`uri_allow_list`) — بلا تغيير حتى الآن:**

```
ma.hesabati.preview://auth-callback,https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery,https://jadzd70-a11y.github.io/auth-callback/,https://jadzd70-a11y.github.io/auth-callback
```

**المطلوب (سطر واحد يُضاف، والقديم يبقى كما هو):**

```
ma.hesabati.preview://auth-callback,ma.hesabati.app://auth-callback,https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery,https://jadzd70-a11y.github.io/auth-callback/,https://jadzd70-a11y.github.io/auth-callback
```

الأثر: روابط تأكيد البريد وربط Google تعود إلى التطبيق الرسمي. إبقاء مخطط المعاينة يضمن أن
النسخة المثبتة عندك اليوم لا تنكسر. لا نغيّر `site_url` ولا أي إعداد آخر.
ملاحظة: `mailer_autoconfirm = true` حالياً، أي أن تأكيد البريد لا يعطّل التسجيل.

### د) B4 — assetlinks للحزمة الرسمية (بعد B1 فقط)

الملف المنشور فعلياً يُخدَم من مستودع مستقل (`jadzd70-a11y.github.io`، Pages من `main`) ويحتوي
حزمة المعاينة وحدها. المطلوب إضافة حزمة ثانية — ببصمة الشهادة الحقيقية، ولا تُخترع قيمة:

```bash
# عرض الناتج للمراجعة فقط (لا يكتب ولا ينشر شيئاً)
python3 tools/make_assetlinks.py --fingerprint "<SHA256 من الأمر keytool -list -v>"

# بعد الموافقة: كتابة النسختين المحليتين + إعادة بناء الـZIP
python3 tools/make_assetlinks.py --fingerprint "<SHA256>" --write
python3 tools/make_assetlinks.py --check
```

الشكل النهائي للملف:

```json
[
  { "relation": ["delegate_permission/common.handle_all_urls"],
    "target": { "namespace": "android_app", "package_name": "ma.hesabati.preview",
                "sha256_cert_fingerprints": ["89:25:DC:…:04:51"] } },
  { "relation": ["delegate_permission/common.handle_all_urls"],
    "target": { "namespace": "android_app", "package_name": "ma.hesabati.app",
                "sha256_cert_fingerprints": ["<OFFICIAL_SHA256>"] } }
]
```

التحقق بعد النشر (من الهاتف):

```bash
curl -s https://jadzd70-a11y.github.io/.well-known/assetlinks.json | grep -c ma.hesabati.app
```

---

## 4. قرارات تحتاج موافقتك قبل أي تنفيذ نهائي

1. **B3:** إضافة `ma.hesabati.app://auth-callback` إلى `uri_allow_list` بالنص أعلاه. (نعم/لا)
2. **B4:** نشر `assetlinks.json` المحدّث (حزمتان) إلى مستودع `jadzd70-a11y.github.io`. (نعم/لا، بعد B1)
3. **البناء الأول:** تشغيل `build-android.yml` مع `publish_github_release=false` — الناتج **قطعة أثرية
   فقط** (لا Release، لا OTA، لا `version.json` منشور). (نعم/لا)
4. **نشر OTA:** يبقى مؤجلاً حتى تثبت النسخة الرسمية على هاتفك ويُسترجع `.hsbenc` بنجاح. (منفصل تماماً)

---

## 5. تعهّدات ثابتة في هذه المرحلة

- **Preview:** لا حذف، لا تغيير بيانات أو حساب، ولا إعادة تثبيت. لا تزيله قبل نجاح الاسترجاع في الرسمي.
- لا Backfill، لا Migration، لا تغيير `MasterKey` ولا التشفير ولا أي معادلة مالية.
- لا كتابة على بيانات Supabase الحقيقية.
- لا بناء APK قبل أن تصبح B1 وB2 وB3 وB4 خضراء.
- لا تظهر أي قيمة سرية في السجلات ولا في المحادثة: الفحص يطبع «موجود/ناقص» فقط.

---

## 6. كيف نتحقق من كل بوابة (الدليل، لا الادّعاء)

| البوابة | الدليل المطلوب | ملاحظة |
|---|---|---|
| B1 | جدول preflight: الأسرار الخمسة «موجود» + سجل البناء يطبع بصمة الشهادة + `apksigner` يطابقها | CI وحده ليس دليلاً على أن الملف صحيح 100% حتى يبني فعلاً |
| B2 | سطر السجل: `url set: True | key set: True | key type: jwt/publishable` | ولا يُطبع أي حرف من المفتاح |
| B3 | السجل يمرّ + `redirect_to` يفتح التطبيق على الهاتف | يتطلب APK رسمي مثبّت |
| B4 | `curl` يعيد الحزمتين + فتح رابط `https://jadzd70-a11y.github.io/auth-callback` يفتح التطبيق بلا اختيار | يحتاج نشر assetlinks أولاً |

---

## 7. بالتسلسل بعد موافقتك

1. **أنت:** أسرار B1 (+ B2 إن كانت ناقصة) → شغّل «preflight» وأرسل لي الجدول (أسماء وحالات فقط).
2. **أنا:** تنفيذ B3 بعد موافقتك (سطر واحد في `uri_allow_list`)، والتحقق منه.
3. **أنا:** B4 بالأداة بعد وصول بصمة الشهادة، ثم النشر بعد موافقتك.
4. **أنا:** توليد أثر البناء الرسمي `publish=false` (بلا نشر) → تنزيل APK من Artifacts → تثبيت
   جانبي → **استرجاع `.hsbenc`** → مطابقة الأرقام → عندها فقط نناقش OTA.

---

## 8. نتيجة الفحص الفعلي للأسرار (سير عمل preflight) — دليل موثّق

شُغِّل سير العمل `Official release preflight (secret presence only)` على الفرع، وقرأنا ملاحظاته
عبر واجهة GitHub (annotations). **لم تُطبع أي قيمة سرية** — فقط أسماء وحالات وبيانات عامة.

**التشغيلات:** `50550780909` (وجود) · `50551203649` (فتح المخازن) · `50551543576` (تشخيص مُجمّع)
· `50551722982` (شكل القيم + التشخيص) — وكلها ناجحة.

### 8.1 النتائج

| السر | موجود؟ | الفحص العميق (بيانات عامة) |
|---|---|---|
| `SUPABASE_URL` | ✅ | شكله صحيح: `https://<ref>.supabase.co` |
| `SUPABASE_ANON_KEY` | ✅ | مفتاح **publishable** (`sb_publishable_…`) وليس `sb_secret_` — صحيح للتطبيق |
| `GOOGLE_WEB_CLIENT_ID` | ✅ | شكله صحيح `….apps.googleusercontent.com` |
| `KEYSTORE_BASE64` | ✅ موجود | **لكنه غير صالح للتوقيع:** PKCS12 بحجم 2748 بايت، يُفتح بكلمة مرور **فارغة**، يحتوي مُدخلاً باسم `hesabati` **بلا شهادة**، ومفتاحه الخاص **مقفل** أمام كل كلمات المرور المعروفة |
| `KEYSTORE_PASSWORD` / `KEY_PASSWORD` / `KEY_ALIAS` | ✅ موجودة | لا تفتح مفتاح المخزن أعلاه (`KEY_ALIAS` ليس `hesabati`) ⇒ قيم بديلة/تجريبية من محاولة سابقة |
| `EXPECTED_CERT_SHA256` | ❌ ناقص | اختياري (يُمرَّر أيضاً كمدخل عند التشغيل) |
| `PREVIEW_KEYSTORE_BASE64` + أسراره | ✅ | سليم تماماً: PKCS12، يُفتح بكلمته، الشهادة `89:25:DC:…:04:51`، `CN=Hesabati Preview`، صالحة حتى 2054، RSA‑2048 |

### 8.2 الاستنتاج الصريح

- **B1 غير مكتملة.** لا يوجد حتى الآن مفتاح Release رسمي صالح: الموجود في الأسرار **هيكل فارغ**
  (مفتاح مقفل بلا شهادة) لا يمكن أن يوقّع APK. البناء الرسمي يفشل الآن مبكراً في خطوة فحص
  المفتاح — وهذا سلوك صحيح ومقصود، لا خطأ.
- **استبدال هذه الأسرار الأربعة آمن ولا يكسر شيئاً:** لم يُبنَ ولم يُنشَر أي APK رسمي بها أبداً،
  والنسخة المثبتة على هاتفك هي Preview بمفتاحها المستقل. أي: **هذا ليس «تغيير مفتاح دائم»**،
  بل إنشاء المفتاح الدائم الأول. وبعد إنشائه لن يتغيّر أبداً.
- **B2 مكتملة على مستوى الأسرار** (وجود + شكل صحيح + نوع المفتاح صحيح). الدليل النهائي يبقى
  إجراء دخول/مزامنة حقيقية على الهاتف بعد أول بناء — لا يُعتبر نجاح CI دليلاً على ذلك.
- **B4 ما زالت محجوبة** حتى تصبح B1 مكتملة (البصمة تُشتق من الشهادة الحقيقية).

### 8.3 أثر ذلك على الخطوات

خطوات §3-أ تبقى كما هي مع فرق واحد: **استبدال** الأسرار الخمسة الموجودة بدل إضافتها
(Secrets → اختر السر → Update). لا يحتاج المستودع أي تعديل آخر.
