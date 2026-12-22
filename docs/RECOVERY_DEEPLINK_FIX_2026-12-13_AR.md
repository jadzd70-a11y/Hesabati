# إصلاح جذري لرابط استعادة كلمة المرور (Deep Links + HTTPS Handoff)

**التاريخ:** 2026-12-13 · **الفرع:** `arena/a2fb9b3b-hesabati`

---

## 1) التدقيق (قراءة فقط) — ما كان يحدث فعلاً

| ما فحصته | النتيجة |
|---|---|
| `AndroidManifest.xml` | intent-filter واحد فقط: `ma.hesabati.preview://auth-callback`، و`launchMode=singleTop` ✓ |
| إعدادات Supabase | `site_url = http://localhost:3000` ← **لا وجود لخادم**، و`uri_allow_list = ma.hesabati.preview://auth-callback` فقط |
| قالب Reset password | افتراضي: `<a href="{{ .ConfirmationURL }}">Reset password</a>` |
| ماذا يعيد GoTrue فعلاً؟ (قياس حقيقي بـcurl على المشروع) | `303` و`Location: ma.hesabati.preview://auth-callback#…` ⇒ **Supabase تعمل صح** |
| أي رابط HTTPS غير مسجّل في القائمة | `303` إلى `http://localhost:3000#…` ⇒ صفحة خطأ في المتصفح |
| شهادة توقيع الـAPK (لـassetlinks) | `SHA-256 = 89:25:DC:7E:10:BA:55:74:43:E6:5C:1F:94:EA:47:CB:D6:F8:2B:D2:EB:55:9E:4B:61:AB:51:F1:FE:8F:04:51` (CN=Hesabati Preview) |

**السبب الجذري (مُثبت بالقياس، لا تخميناً):** السلسلة هي Gmail → `supabase.co/auth/v1/verify` → **303** → مخطط التطبيق. إعادة توجيه الخادم إلى مخطط مخصّص تُفقد «إيماءة المستخدم»، وChrome يرفض فتح التطبيق عندها. لذلك لا يُفتح التطبيق، وتظهر صفحة خطأ/لا شيء. المشكلة **ليست** في Supabase ولا في الرمز، بل في خطوة المتصفح ← التطبيق.

**لماذا Android App Links («تحقق النطاق») غير ممكنة هنا؟** التحقق يتطلب `https://<host>/.well-known/assetlinks.json` على **جذر نطاق نملكه**. لا يملك المشروع نطاقاً، وحساب GitHub المتصل (تطبيق Arena) لا يملك صلاحية إنشاء مستودع `<user>.github.io` ولا تفعيل Pages: جرّبت الاثنين فعلياً وأعادا `403 Resource not accessible by integration`. لم أستطع أيضاً نشر صفحة على Pages لهذا السبب.

---

## 2) الإصلاح المنفَّذ

### أ) صفحة تسليم على HTTPS (Supabase Edge Function)

`https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery`

- صفحة عربية بسيطة بهوية التطبيق (أخضر/ذهبي) تُقرأ رموزها من الـ**fragment** — أي أنها **لا تُرسل إلى أي خادم ولا تُسجَّل**.
- تحاول فوراً `location.replace('ma.hesabati.preview://auth-callback#' + tokens)`، وتمسح الرموز من شريط العنوان بـ`history.replaceState` بعد ذلك.
- إن منع المتصفح الانتقال التلقائي، يبقى زر واحد كبير «افتح Hesabati» (نقرة واحدة).
- رابط منتهٍ/مستخدم ⇒ رسالة عربية واضحة وزر رجوع، بلا محاولة تغيير كلمة المرور.
- ترويسات: `Cache-Control: no-store` · `Referrer-Policy: no-referrer` · `X-Robots-Tag: noindex` · `nosniff`.

### ب) التطبيق يعلن استقبال صفحة HTTPS (intent filter جديد)

```xml
<intent-filter>
  <action android:name="android.intent.action.VIEW" />
  <category android:name="android.intent.category.DEFAULT" />
  <category android:name="android.intent.category.BROWSABLE" />
  <data android:scheme="https"
        android:host="ivdkenslvyvlzkggvpjq.supabase.co"
        android:pathPrefix="/functions/v1/hesabati-recovery" />
</intent-filter>
```

النتيجة: عند الضغط على الرابط، المتصفح يرى أن Hesabati يعالج هذا العنوان فيعرض **«فتح في Hesabati»** (أو يسلّمه مباشرة). اختيار التطبيق مرة واحدة يجعل الضغطات التالية تفتح التطبيق مباشرة. بقي المخطط المخصّص مدعوماً للأجهزة التي تسلّمه.

### ج) التوجيه من التطبيق

- `RecoveryGateway.redirectUri` = `<SUPABASE_URL>/functions/v1/hesabati-recovery` (يُشتق من إعدادات المشروع، ولا رابط مكتوب يدوياً في مكانين).
- `sendPasswordRecovery` يستخدم نفس المسار عبر `_recoveryRedirectUri`.
- بوابة التطبيق تقبل الرابطين (https أو المخطط المخصّص) وتفتح **شاشة كلمة المرور الجديدة** مباشرة: خانتان + «حفظ كلمة المرور»، بلا OTP وبلا مفتاح استرداد.

### د) إعدادات Supabase (عبر Connector)

| قبل | بعد |
|---|---|
| `site_url = http://localhost:3000` | `site_url = https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery` |
| `uri_allow_list = ma.hesabati.preview://auth-callback` | `ma.hesabati.preview://auth-callback,https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery` |

لم يُلمس: `mailer_autoconfirm=true` · `external_email_enabled=true` · `disable_signup=false` · `jwt_exp=3600` · قالب الرسالة (افتراضي كما هو). لا SMTP مخصص، ولا OTP رقمي.

---

## 3) التحقق — ما نُفِّذ فعلاً (بالأدلة)

| الاختبار | النوع | الدليل |
|---|---|---|
| GoTrue يعيد 303 إلى صفحة التسليم الجديدة (رمز غير صالح) | **حقيقي** (curl على المشروع) | `[https-function] status=303 location=…/functions/v1/hesabati-recovery#error=…` |
| صفحة التسليم تعمل وتعيد HTML | **حقيقي** | `[handoff-page] status=200` + HTML عربي |
| التطبيق يعلن https + المخطط المخصّص + `singleTop` | ثابت (تحليل المانيفست) | `test/app_links_manifest_test.dart` ✅ |
| مسار التسليم المُعلن = المسار المطلوب من Supabase | وحدة | ✅ |
| رابط الاسترجاع https يفتح شاشة «كود سري جديد» (حقلان فقط) | واجهة (قناة Deep Link محاكاة) | ✅ |
| المخطط المخصّص ما زال يفتح الشاشة (توافق) | واجهة | ✅ |
| رابط منتهٍ لا يفتح الشاشة ويعرض رسالة | واجهة | ✅ |
| جلسة من رابط https حقيقي ⇒ تغيير الكود ⇒ نفس `masterKey` ونفس البيانات | **مشروع Supabase حقيقي** | 18/18 (run `49101272718`) |
| بوابة CI كاملة | CI | `10b4b67` — **164 اختباراً «All tests passed»** |

**ما لم يُنفَّذ (ولا أدّعيه):** ضغط الرابط من Gmail على هاتفك الحقيقي. لا يوجد جهاز Android في بيئتي، ولا أستطيع قراءة بريدك. أُدرج بروتوكول الاختبار أدناه.

---

## 4) بروتوكول اختبار الهاتف (3 دقائق) — نتيجته تحدّد الخطوة التالية

1. ثبّت الحزمة: `apk/hesabati-preview-v1.1.2+8-arm64.apk` (SHA-256 في `apk/LATEST.txt`).
2. «نسيت كلمة المرور؟» ← بريدك ← «إرسال رابط الاستعادة».
3. افتح Gmail ← رسالة **Reset your password** ← اضغط **Reset password**.
4. سجّل ما يحدث بالضبط:

| ما تراه | المعنى | الخطوة التالية |
|---|---|---|
| قائمة «فتح في Hesabati / Chrome» | ✅ الإصلاح يعمل؛ اختر Hesabati ثم «دائماً» | الضغطات القادمة تفتح التطبيق مباشرة |
| صفحة خضراء فيها زر «افتح Hesabati» | ✅ الإصلاح يعمل؛ اضغط الزر | التطبيق يفتح على شاشة الكود الجديد |
| شاشة «كود سري جديد» فوراً | ✅ الأفضل | لا شيء |
| صفحة خطأ `localhost:3000` | الإعدادات لم تُطبَّق | أرسل لي صورة؛ أعيد ضبط Supabase |
| لا شيء يحدث | الرابط قديم/منتهٍ أو التطبيق غير مثبّت | اطلب رابطاً جديداً وأعد المحاولة |

بعد أي من الحالات الناجحة: اكتب الكود مرتين ← «حفظ كلمة المرور» ← تحقّق من المحل/البنك/المدخرات ومن نجاح المزامنة.

---

## 4b) Android App Links — الحالة الصريحة (لا ادعاء)

| التحقق | النتيجة الفعلية (2026-12-13، قياس من CI) |
|---|---|
| `https://ivdkenslvyvlzkggvpjq.supabase.co/.well-known/assetlinks.json` | **404** · `{"error":"requested path is invalid"}` |
| `https://jadzd70-a11y.github.io/.well-known/assetlinks.json` | **404** (لا مستودع `<user>.github.io`) |
| `adb … pm get-app-links` على جهاز حقيقي | **لم يُنفَّذ** — لا يوجد جهاز Android ولا adb في بيئة العمل، ولن أدّعي نجاحه |

⇒ **App Links غير موثّقة**، وما يعمل الآن هو: intent-filter لـhttps (يعرض «فتح في Hesabati») + صفحة تسليم + المخطط المخصّص.

**الاقتراح الملموس:** نطاق مجاني نملكه: `https://jadzd70-a11y.github.io` (مستودع `<user>.github.io` + Pages). الجهاز جاهز للتوقيع: `docs/applinks/assetlinks.json` (بصمة APK الحقيقية) + `docs/applinks/auth-callback/index.html` + خطوات النشر وأوامر `adb` في `docs/applinks/README_AR.md`. حساب GitHub المتصل لا يملك صلاحية إنشاء ذلك المستودع (403)، فهي الخطوة الوحيدة المطلوبة منك. وبعد نشر الملف: أضبط `redirect_to` إلى `https://jadzd70-a11y.github.io/auth-callback` وأضيفه إلى `uri_allow_list` (بلا مساس بالبيانات أو المفاتيح)، ومع أول APK لاحق يصبح النطاق Verified ويُفتح التطبيق بصفر نقرات.

## 5) ملاحظات أمان

- لا OTP رقمي، ولا مفتاح استرداد، ولا تغيير لـ`masterKey`، ولا إعادة إنشاء الحساب.
- الرموز لا تُسجَّل: الصفحة تقرأها من الـfragment (لا يصل للخادم أصلاً) وتمسحها من شريط العنوان.
- أي فشل في فتح مفتاح الجهاز ⇒ توقف كامل بلا تغيير (كما في الجولة السابقة)، مع حارس بصمة صفوف الجداول.
