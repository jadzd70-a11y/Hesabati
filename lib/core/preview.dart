/// قناة المعاينة (Preview) — للاختبار فقط، معزولة تماماً عن النسخة الرسمية.
///
/// تُبنى بـ:
/// `flutter build apk --release -PhesabatiPreviewBuild=true`
/// مع `--dart-define=PREVIEW_BUILD=true` وبلا أي إعداد سحابي (Supabase فارغ).
///
/// الأثر:
///  * حزمة مستقلة `ma.hesabati.preview` ⇒ تُثبَّت بجانب الرسمي ولا تستبدله،
///    وبياناتها في صندوق تخزين خاص بها (لا تشارك قاعدة الإنتاج).
///  * لا مزامنة سحابية ولا اتصال بـSupabase ولا تحديثات OTA (Config فارغ).
///  * تبويبا المالك يُفتحان محلياً بهوية معاينة ثابتة (`preview-owner-<id>`)
///    لأن التحقق من المالك يجري على الخادم ولا خادم في المعاينة.
///  * هذه القيمة `const` من بيئة البناء ⇒ **لا أثر لها إطلاقاً** في البناء
///    الرسمي (تبقى false).
library;

/// هل هذه نسخة معاينة؟ (ثابت وقت البناء)
const bool kPreviewBuild = bool.fromEnvironment('PREVIEW_BUILD', defaultValue: false);

/// هوية مالك محلية لنسخة المعاينة فقط: مربوطة بالحساب المحلي كي تبقى صفوف
/// الترقيم والسلع معزولة بين الحسابات على نفس الجهاز.
String previewOwnerUid(String accountId) => 'preview-owner-$accountId';
