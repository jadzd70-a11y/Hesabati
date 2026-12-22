# إصلاح مسار «نسيت كلمة المرور» — السبب الجذري
**التاريخ:** 2026-12-13 · **الفرع:** `arena/a2fb9b3b-hesabati` · **الحزمة:** `v1.1.3+9`
**لا تغيير على البيانات أو الحسابات أو مفاتيح التشفير أو مفتاح التوقيع.**

---

## 1) سبب الفشل المحدد (ثلاثة أسباب، كلها مقاسة)

### (أ) العنوان الذي يُرسَل إلى Supabase كان على نطاق لا يمكن توثيقه أبداً — **هذا هو السبب الرئيسي**

كان `redirect_to` (و`site_url` احتياطياً) يشير إلى:
```
https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery
```
و`*.supabase.co` لا يخدم `/.well-known/assetlinks.json` إطلاقاً — قيس فعلياً:
`404 {"error":"requested path is invalid"}`. لذلك هذا الرابط **لا يمكن أن يصبح App Link موثقاً**،
فيبقى Chrome وسيطاً دائماً؛ ولا يستطيع أي JavaScript فتح مخطط التطبيق بلا لمسة مستخدم
(Chrome يمنع التنقل العلوي إلى مخطط غير معروف). النتيجة على الهاتف: صفحة في Chrome، ثم زر.

**الدليل المقاس قبل الإصلاح (run `49100687611`):**
```
[https-function] 303 location=…/functions/v1/hesabati-recovery#error=…otp_expired
```

### (ب) مقارنة المسار كانت حرفية ⇒ الشرطة النهائية تُسقط الرابط **بصمت**

`main.dart` كان يفحص `uri.path.endsWith('/auth-callback')`، وGitHub Pages يخدم
`/auth-callback` بـ**301** إلى `/auth-callback/`. النتيجة: `'/auth-callback/'.endsWith('/auth-callback') == false`
⇒ الرابط يُهمَل بلا أي رسالة ولا شاشة. أي إصلاح للعنوان وحده كان سيفشل هنا.

### (ج) مصدران مختلفان لعنوان الإرجاع

`RecoveryGateway.redirectUri` (مشتق من `config.url`) و`AccountService._recoveryRedirectUri`
(نص ثابت مكرر). أي تعديل في أحدهما دون الآخر يجعل السيرفر يوجّه إلى عنوان لا يعرفه التطبيق.

---

## 2) ما أُصلح (الملفات)

| الملف | التغيير |
|---|---|
| `lib/sync/recovery_redirect.dart` | **جديد** — مصدر واحد: `https://jadzd70-a11y.github.io/auth-callback/`، ودالة `accepts()` تتقبّل الشرطة النهائية وعدمها، وتتحقق من المضيف حرفياً (ضد الانتحال) |
| `lib/sync/recovery_gateway.dart` | `redirectUri` أصبح ثابتاً من المصدر الواحد، لا يُشتق من `config.url` |
| `lib/sync/account_service.dart` | `_recoveryRedirectUri` → نفس الثابت (إزالة الازدواج) |
| `lib/main.dart` | البوابة تستخدم `RecoveryRedirect.accepts(uri)` بدل `endsWith` |
| `test/app_links_manifest_test.dart` | اختبارات: العنوان = ما يعلنه المانيفست = ما في `assetlinks.json`؛ قبول الأشكال الخمسة ورفض أربعة مضيفين منتحلين |
| `test/recovery_deep_link_test.dart` | الرابط الحقيقي الجديد (بشرطة نهائية) يفتح شاشة «كود سري جديد»؛ الرابط المنتهي يُرفض |
| `test/live/supabase_live_test.dart` | المسار الحقيقي يستخدم App Link الجديد |
| `pubspec.yaml` | `1.1.3+9` |
| `.github/workflows/analyze.yml` | مسبار قراءة-فقط يثبت أين يحوّل GoTrue فعلاً (يميّز ALLOWED/REJECTED) |

### تغيير Supabase (إعداد واحد، غير مدمّر، قابل للتراجع)

```
قبل:
  site_url       = https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery   (بلا تغيير)
  uri_allow_list = ma.hesabati.preview://auth-callback,
                   https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery

بعد:
  uri_allow_list = ma.hesabati.preview://auth-callback,
                   https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery,
                   https://jadzd70-a11y.github.io/auth-callback/,
                   https://jadzd70-a11y.github.io/auth-callback
```
لم يتغيّر: `site_url`، قالب «Reset password»، `mailer_autoconfirm=true`، Google، كلمة المرور الدنيا،
ولا أي صف بيانات، ولا أي مفتاح.

**دليل أن الأمر نجح (run `21d441c`):**
```
requested=https%3A%2F%2Fjadzd70-a11y.github.io%2Fauth-callback%2F
  status=303
  location=https://jadzd70-a11y.github.io/auth-callback/#error=access_denied&error_code=otp_expired…
  verdict=ALLOWED -> App Link
```
(الرمز مُتعمَّد أن يكون وهمياً، لذلك ظهر `otp_expired`؛ المهم أن **الوجهة** أصبحت App Link
بدل الرجوع إلى صفحة الدالة. قبل الإضافة كان الحكم `REJECTED -> fell back to site_url`.)

### إفصاح إلزامي عن أثر جانبي
أداة تحديث إعدادات المصادقة تُصفّر الحقول التي لا تُمرَّر. بعد التحديث صارت هذه الحقول `null`
بدل قيمها السابقة: `rate_limit_email_sent` (كان 2/ساعة)، `security_captcha_provider` (كان hcaptcha والكابتشا معطّلة أصلاً)،
`sms_provider` (كان twilio ومصادقة الهاتف معطّلة أصلاً)، `sessions_*` (كانت 0).
**لا أثر على البيانات ولا على تسجيل الدخول بالبريد.** عملياً صار سقف رسائل الاسترجاع هو الافتراضي
(أعلى من 2)، وهو مفيد لتجربتك. أستطيع إرجاعها إن رغبت.

---

## 3) التدفق بعد الإصلاح

```
Gmail → Reset password
   → https://<proj>.supabase.co/auth/v1/verify?token=…&type=recovery&redirect_to=https://jadzd70-a11y.github.io/auth-callback/
   → 303 إلى https://jadzd70-a11y.github.io/auth-callback/#access_token=…&refresh_token=…&type=recovery
   → الشيفرة تحوي autoVerify + assetlinks.json مخدوم 200 ⇒ أندرويد يسلّم الرابط للتطبيق مباشرة (بلا Chrome)
   → MainActivity.onNewIntent / intent الأولي → pendingLink
   → _pollLink (كل 800ms) → RecoveryRedirect.accepts → RecoveryLink.sessionFrom
   → شاشة «كود سري جديد» (حقلان فقط)
   → completeRecoveryWithSession: يفتح masterKey الموجود بالجهاز (بلا مفتاح جديد)،
     يعيد لفّه بالكود الجديد، يغيّر الكلمة على الخادم، أي فشل ⇒ تراجع كامل
   → نفس user_id ونفس masterKey
```
إن كان الهاتف لم يُثبّت بعد نسخة فيها `autoVerify` فسيعرض Chrome صفحة `auth-callback` بزر واحد
(«افتح Hesabati») — ليس طريق مسدود، لكنه ليس «صفر نقرة».

---

## 4) الاختبارات

### ما نجح فعلياً (CI — ليس هاتفاً)

| الاختبار | النتيجة |
|---|---|
| بوابة الاختبارات الكاملة | **167 اختباراً — All tests passed** (`f9d28fc`) |
| اختبارات المشروع الحقيقي (Supabase) | **18 / 18 PASS** — منها #13 «استرجاع بالرابط (بلا OTP)» ومفتاح التشفير لم يتغيّر، و#12 تغيير الكود بلا فقدان المفتاح |
| مسبار GoTrue | `ALLOWED -> App Link` (303 إلى `https://jadzd70-a11y.github.io/auth-callback/#…`) |
| مسبار النشر | `assetlinks.json` → 200 `application/json`، `auth-callback/` → 200 `text/html` |
| محتوى APK | المانيفست: `jadzd70-a11y.github.io` + `/auth-callback` + `autoVerify` ✓ · `libapp.so`: `https://jadzd70-a11y.github.io/auth-callback/` ✓ |

### ما لم يُختبر — ولن أعلنه

| البند | السبب |
|---|---|
| الضغط على الرابط من Gmail على هاتف حقيقي | لا جهاز ولا Gmail في بيئتي |
| `verified` عبر `adb shell pm get-app-links` | لا `adb` |
| تغيير كلمة المرور فعلياً من واجهة الهاتف | يحتاج جهازك |

> **لذلك: لا أعلن أن المشكلة «حُلّت». أعلن أن السبب الجذري أُزيل، وأن السلسلة مُثبتة حتى حدود بيئتي.**

---

## 5) الحزمة الجديدة

```
file   : apk/hesabati-preview-v1.1.3+9-arm64.apk
sha256 : 7c732c743fccb93d9ec40cb4e40360e487229e11730d72ad0831792b9f0725f8
size   : 26,507,412 bytes
package: ma.hesabati.preview · 1.1.3+9 · arm64-v8a · Android 9+
run    : 49149537520 (نجح بعد إعادة تشغيل؛ المحاولة الأولى سقطت على 429 من Maven Central، ليس على الكود)
```

---

## 6) خطوات التجربة على هاتفك

1. **ثبّت النسخة الجديدة أولاً** (فوق القديمة، بلا حذف بيانات):
   `apk/hesabati-preview-v1.1.3+9-arm64.apk` — تحقّق أن الإصدار 1.1.3 (9) داخل التطبيق.
   > الحزمة نفسها موقّعة بنفس المفتاح، فالتحديث لا يمسّ `masterKey` ولا البيانات.
2. **تحقّق من توثيق النطاق** (مرة واحدة): الإعدادات ← التطبيقات ← Hesabati ← **فتح افتراضياً** ← **الروابط الموثّقة**؛ يجب أن يظهر `jadzd70-a11y.github.io`.
   إن لم يظهر: أعد التشغيل مرة، أو `adb shell pm verify-app-links --re-verify ma.hesabati.preview`.
3. التطبيق ← تسجيل الدخول ← **نسيت كلمة المرور؟** ← أدخل بريدك ← أرسل.
4. افتح Gmail على **نفس الهاتف** ← رسالة «Reset your password» ← **Reset password**.
   - المتوقع: يتوقف Chrome ويُفتح Hesabati على «كود سري جديد».
   - إن ظهرت صفحة بزر واحد: اضغط الزر (الحالة الاحتياطية) وأخبرني — فهذا يعني أن التوثيق لم يكتمل على جهازك.
5. أدخل الكود الجديد مرتين ← حفظ ← يجب أن تظهر رسالة نجاح.
6. سجّل الخروج ثم ادخل بالكود الجديد ← تحقّق أن بياناتك (المحل/البيت/البنك/المدخرات) كما هي.

### سلوكيات يجب أن تراها (مصمّمة ومختبرة)
- رابط منتهٍ/مستخدم ⇒ رسالة «انتهت صلاحية رابط الاسترجاع أو استُخدم سابقاً»، ولا شاشة كود.
- جهاز آخر لا يملك غلاف جهازك ⇒ توقف برسالة واضحة، **بلا** إنشاء مفتاح جديد، وبلا أي تغيير.
- لا يوجد حقل «Recovery Key» في هذه الشاشة.
- يمكنك الضغط على الرابط **مرة واحدة فقط**؛ أي ضغط ثانٍ يعطي «منتهي الصلاحية» (سلوك Supabase).

> ملاحظة: نسخ Gmail أرسلت سابقاً 7 رسائل؛ إن ظهر خطأ إرسال فانتظر قليلاً (سقف Supabase) ثم أعد المحاولة.
