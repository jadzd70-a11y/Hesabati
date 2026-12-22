# R46 — تدقيق قراءة فقط: الجاهزية للإصدار الرسمي `ma.hesabati.app`

تاريخ: 2026-12-06 · الفرع: `arena/a2fb9b3b-hesabati` · **لا تغيير كود ولا إعدادات في هذه المرحلة**
النطاق: فحص فقط + تحديد المتطلبات الضرورية + أثر تغيير Package ID. لا مفاتيح جديدة، لا نشر، لا Migration، لا Backfill.

---

## 1. ما هو **جاهز** اليوم (لا يحتاج أي تغيير)

| البند | الدليل |
|---|---|
| معرّف الحزمة الرسمي موجود ومضبوط | `android/app/build.gradle.kts:48` → `ma.hesabati.app` عندما لا يكون `hesabatiPreviewBuild=true` |
| حماية من التوقيع المؤقت | `gradle.taskGraph.whenReady` يرمي `GradleException` لأي بناء Release رسمي بلا `android/key.properties` (`:89-101`) |
| تهيئة التوقيع تقرأ من `key.properties` | `signingConfigs.release` (alias/passwords/storeFile) — لا شيء مضمَّن في الكود |
| `namespace` لا يتبع معرّف الحزمة | `ma.hesabati.hesabati` ثابت ⇒ **لا يتأثر** بتغيير applicationId، والكود والموارد كما هي |
| الإصدار والتوقيت | `version: 1.1.13+19` في `pubspec.yaml` ⇒ versionCode/Name تلقائياً |
| Android | `compileSdk=36`, `targetSdk=36`, `minSdk=flutter.minSdkVersion`, Java 17 — متوافق مع متطلبات 2026 |
| مسار بناء رسمي موجود | `.github/workflows/build-android.yml` (workflow_dispatch) يبني arm64، يتحقق أن package = `ma.hesabati.app`، يتحقق أن التوقيع ليس Debug، يولّد `version.json` لـOTA |
| نظام التحديث | `lib/services/app_update_service.dart` يستخدم `kOfficialReleasePackageId = 'ma.hesabati.app'` و`releases/latest/download/version.json` |
| قاعدة البيانات/الحسابات/التشفير | لا تعتمد على اسم الحزمة في المنطق (المسارات داخل مساحة التطبيق + معرّف المستخدم) — لا تعديل مطلوب |
| الاختبارات | 79 ملف اختبار، آخر مصفوفة ✅ 81/81 مهمة |

## 2. ما هو **ناقص ويمنع** بناء نسخة رسمية (بالضبط)

| # | المتطلب | الحالة الآن | الحد الأدنى للإصلاح |
|---|---|---|---|
| **B1** | **مفتاح توقيع Release دائم + `android/key.properties`** | **غائب** (gitignored وصريح: `android/hesabati-release.jks` و`key.properties` غير موجودين)، والبناء الرسمي **يفشل قصداً** بدونه | أنت تُنشئ/توفّر المفتاح (أو تضع كلمة سره في GitHub Secrets ليُنشئه الـworkflow). **لن أنشئ مفتاحاً بلا موافقتك** |
| **B2** | **مفاتيح السحابة داخل البناء الرسمي** | `build-android.yml` ينفّذ `flutter build apk --release --target-platform android-arm64` **بلا أي `--dart-define`** ⇒ `SUPABASE_URL/ANON_KEY` فارغة ⇒ `isConfigured=false` ⇒ **لا تسجيل دخول ولا مزامنة** في APK الرسمي | إضافة `--dart-define` من Secrets (تحتاج اسمين وقيمتين + تعديل سطر البناء فقط) |
| **B3** | **روابط العودة (Deep links) للمعرّف الرسمي** | `uri_allow_list` في Supabase = `ma.hesabati.preview://auth-callback` + روابط github.io فقط (تحقّقت الآن، قراءة فقط) · المخطط في `AndroidManifest.xml:61` وفي 4 مواضع كود = `ma.hesabati.preview` | إمّا إبقاء المخطط الحالي (يعمل، لكن **يتعارض** لو ثُبّت التطبيقان معاً)، أو إضافة مخطط `ma.hesabati.app` + سطر في قائمة السماح (تغيير إعداد Supabase ⇒ **يحتاج موافقة منفصلة**) |
| **B4** | **App Links (روابط https)** | `docs/applinks/site/.well-known/assetlinks.json` يحتوي `ma.hesabati.preview` فقط، وبصمة شهادة Preview | إضافة كائن لـ`ma.hesabati.app` **ببصمة الشهادة الرسمية** (لا تُعرف قبل إنشاء المفتاح) |

> غير مانع للبناء، لكنه مانع للاستخدام المريح: **B5 — استمرارية البيانات** (القسم 3).

## 3. أثر تغيير Package ID (تدقيق كما طلبت)

| الأثر | التفصيل |
|---|---|
| **التثبيت** | `ma.hesabati.app` تطبيق **مختلف** عن `ma.hesabati.preview` ⇒ يُثبَّت **بجانبه** ولا يستبدله، ولا يحذف بياناته |
| **مساحة البيانات** | مجلد خاص جديد `/data/data/ma.hesabati.app` ⇒ قاعدة بيانات **جديدة فارغة** |
| **مفتاح التشفير** | `db_key.sealed` مربوط بمفتاح Android Keystore الخاص بحزمة التطبيق ⇒ **لا يُقرأ** من الحزمة الرسمية. لا تغيير ولا حذف للمفتاح القديم؛ فقط غير قابل للوصول من تطبيق آخر |
| **النسخ التلقائي** | `android:allowBackup=false` ⇒ لا نقل تلقائي للبيانات بين الحزمتين |
| **السحابة** | تسجيل الدخول يعمل بالحساب نفسه؛ لكن السحابة تحتوي حالياً **عملية واحدة فقط** (تدقيق سابق) ⇒ **لن تُعيد بياناتك المحلية** |
| **الطريق الوحيد لنقل البيانات** | **نسخة مشفّرة `.hsbenc`** + «استرجاع من ملف» على الحزمة الرسمية. (Backfill ممنوع، وMigration على الحساب الحقيقي ممنوعة) |
| **الروابط** | مخطط `ma.hesabati.preview://` مُعلن في الـmanifest؛ لو ثُبّت التطبيقان فقد يفتح أندرويد أحدهما عشوائياً للرابط نفسه (يخص تأكيد البريد/الاستعادة فقط) |
| **OTA** | تحديثات النسخة الرسمية تأتي من `version.json` (GitHub Releases)؛ نسخة Preview لا تتأثر |
| **الحذف** | إلغاء تثبيت Preview يحذف بياناته المحلية **نهائياً** ⇒ لا تفعل قبل نقل النسخة والتأكد من الاسترجاع |

## 4. الخطة الدنيا المقترحة (4 خطوات، بلا ميزات جديدة)

1. **المفتاح (B1):** تُنشئ مفتاح Release مرة واحدة، وتحفظه في مكانين. البديل: تضعه في Secrets ويُنشئه الـworkflow من قاعدة base64 عند البناء (يحتاج اسم السرّ).
2. **السحابة (B2):** إضافة `--dart-define=SUPABASE_URL/SECRET` إلى سطر البناء الرسمي فقط (سطر واحد) — من Secrets، بلا تغيير سلوك Preview.
3. **بناء تجريبي رسمي غير منشور:** `publish_github_release=false` ⇒ APK يُرفَع كـartifact فقط، **بلا نشر**.
4. **التحقق على الجهاز:** تثبيت بجانب Preview ← تسجيل الدخول ← استرجاع `.hsbenc` ← مقارنة الأرقام (بدون حذف Preview).

الروابط (B3/B4) تُؤجَّل حتى تُقرّر: إبقاء المخطط الحالي، أو تبنّي `ma.hesabati.app` (يتطلب موافقتك على تعديل قائمة السماح في Supabase وتحديث `assetlinks.json` ببصمة الشهادة الجديدة).

## 5. قرارات مطلوبة منك قبل أي تغيير

1. **المفتاح:** تُنشئه أنت محلياً وتُرسل اسم المسار فقط، أم أُضيف خطوة في الـworkflow تُنشئه من Secret (اسم السرّ + كونه base64)؟
2. **B2:** أُعدّل سطر البناء الرسمي ليمرّر `SUPABASE_URL` و`SUPABASE_ANON_KEY` و`GOOGLE_WEB_CLIENT_ID` من Secrets؟ (تحتاج التأكد أنها موجودة في المستودع — لا أستطيع قراءة قائمة الأسرار: `gh secret list` يرجع 403).
3. **الروابط:** نُبقي `ma.hesabati.preview://` مؤقتاً، أم نعتمد `ma.hesabati.app://` (يتطلب موافقة على تعديل `uri_allow_list` + `assetlinks.json`)؟
4. **النشر:** أُبقي `publish_github_release=false` (APK فقط) حتى موافقتك على النشر؟

## 6. ما لن أفعله بدون موافقة صريحة

- لن أُنشئ مفتاح توقيع ولن أستخدم مفتاح Preview للرسمي.
- لن أعدّل Supabase (لا `uri_allow_list` ولا أي إعداد).
- لن أُنفّذ Migration/Backfill ولن أحذف بيانات أو ملفات.
- لن أنشر Release ولا أُغيّر `version.json`.
- لن ألمس التشفير أو Master Key أو منطق الحسابات.
