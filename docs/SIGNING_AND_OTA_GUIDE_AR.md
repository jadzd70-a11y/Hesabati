# دليل التوقيع الرسمي الثابت ونظام التحديث المباشر (OTA) لتطبيق حساباتي

يضمن هذا النظام تحديث تطبيق **Hesabati (حساباتي)** من داخل التطبيق مباشرةً عبر **HTTPS + GitHub Releases** دون الحاجة إلى Google Play Store، مع **الحفاظ الكامل على قاعدة البيانات وبيانات المستخدم 100%** وعدم حدوث خطأ تعارض الحزم (`The package conflicts with an existing package`).

---

## 1. خطة الهوية والتوقيع الثابت الآمن
- **المعرّف الرسمي الدائم لقناة التحديثات المباشرة:** `ma.hesabati.app`
  - اختيار هذا المعرّف الرسمي النظيف يضمن عدم حدوث أي تعارض مع النسخ الأقدم المثبّتة حالياً على الهاتف (`ma.hesabati.hesabati` أو `ma.hesabati.hesabati.test`) دون الحاجة لحذف أي منها أو مسح بياناتها.
  - تم قفل `build.gradle.kts` برمجياً بحيث **يرفض بناء `ma.hesabati.app` بأي مفتاح Debug مؤقت**؛ لا يُبنى `ma.hesabati.app` إلا بمفتاح Release الرسمي الثابت.
- **معرّف المعاينة المعزول للاختبار فقط:** `ma.hesabati.preview` (`حساباتي (معاينة)`).

---

## 2. إنشاء مفتاح التوقيع الرسمي الثابت لمرة واحدة فقط (يكفي الهاتف — Termux)

> **الهاتف وحده يكفي** (بلا حاسوب): `pkg install -y openjdk-17 coreutils` ثم نفس أمر `keytool` أدناه.
> الخطوات التفصيلية بالعربية + البصمة + النسخ الاحتياطي في
> `docs/R47_OFFICIAL_RELEASE_PREP_AR.md` §3-أ.
> **تنبيه أمني مهم:** احتفظ بملف `hesabati-release.jks` وكلمات المرور في مكان آمن خاص بك إلى الأبد، ولا ترفع ملف `.jks` إلى Git ولا ترسل كلمات المرور في أي محادثة.

نفّذ الأمر التالي في الطرفية (Terminal / PowerShell مع تثبيت JDK 17):

```bash
keytool -genkeypair -v \
  -keystore hesabati-release.jks \
  -storetype JKS \
  -keyalg RSA -keysize 4096 -validity 10000 \
  -alias hesabati_release \
  -dname "CN=Hesabati Official, OU=Mobile, O=Hesabati, L=Fes, ST=Fes-Meknes, C=MA"
```

ثم حوّل ملف `hesabati-release.jks` إلى نص `Base64` في سطر واحد لإضافته في GitHub Secrets:

- **على Linux / macOS:**
  ```bash
  base64 -w 0 hesabati-release.jks 2>/dev/null || base64 < hesabati-release.jks | tr -d '\n'
  ```
- **على Windows PowerShell:**
  ```powershell
  [Convert]::ToBase64String([IO.File]::ReadAllBytes("hesabati-release.jks"))
  ```

---

## 3. إضافة أسرار التوقيع في GitHub Repository Secrets
افتح مستودع GitHub:
`Settings` -> `Secrets and variables` -> `Actions` -> `New repository secret`

وأضف الأسرار الأربعة التالية بالأسماء الدقيقة:
1. `KEYSTORE_BASE64`: النص الناتج من تحويل `hesabati-release.jks` إلى Base64.
2. `KEYSTORE_PASSWORD`: كلمة مرور مخزن المفاتيح (`storePassword`).
3. `KEY_ALIAS`: اسم المفتاح (`hesabati_release`).
4. `KEY_PASSWORD`: كلمة مرور المفتاح (`keyPassword`).
5. `EXPECTED_CERT_SHA256` (اختياري ومستحسن): بصمة SHA-256 للشهادة، فيرفض CI أي مفتاح آخر.

لأسرار السحابة (إلزامية الآن للبناء الرسمي): `SUPABASE_URL` و`SUPABASE_ANON_KEY`
(واختياري `GOOGLE_WEB_CLIENT_ID`). للتحقق من وجودها بلا كشف قيمها شغّل سير العمل
**Official release preflight (secret presence only)**.

---

## 4. نشر أي إصدار جديد مستقبلاً بضغطة واحدة
1. ارفع رقم الإصدار في `pubspec.yaml` (مثلاً `1.2.0+7`).
2. من تبويب **Actions** في GitHub شغّل Workflow:
   **`Build & Publish Hesabati Official Signed OTA Release`** (`build-android.yml`).
   الافتراضي الآن `publish_github_release = false` (الناتج قطعة أثرية فقط). لا تُفعّله إلا
   بعد أن تُثبت النسخة الرسمية على الهاتف ويُسترجع `.hsbenc` بنجاح.
3. سيقوم النظام تلقائياً بـ:
   - فحص الكود وتشغيل جميع الاختبارات الآلية.
   - توقيع `ma.hesabati.app` بمفتاحك الثابت نفسه والتحقق من شهادة `SHA-256`.
   - توليد ملف `version.json` محتوياً على رقم الإصدار، `versionCode`، رابط الـ APK عبر HTTPS، بصمة `SHA-256`، بصمة شهادة التوقيع، وتفاصيل التغييرات.
   - نشر الإصدار على **GitHub Releases** بحيث يكتشفه تطبيق `Hesabati` لدى جميع المستخدمين تلقائياً عند فتح التطبيق أو من **الإعدادات ← التحقق من وجود تحديث**.
