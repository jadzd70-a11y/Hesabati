/// قناة المعاينة (Preview) — للاختبار فقط، معزولة تماماً عن النسخة الرسمية.
///
/// تُبنى بـ`--dart-define=PREVIEW_BUILD=true` مع حزمة مستقلة
/// `ma.hesabati.preview` وبلا أي إعداد سحابي (Supabase فارغ).
///
/// الأثر:
///  * لا شاشة دخول ولا Gmail ولا كلمة مرور ولا إنترنت: جلسة محلية تُفتح تلقائياً
///    بحساب معاينة محلي وهوية مالك محلية (`preview-owner-<accountId>`).
///  * لا مزامنة ولا اتصال بأي خادم: يُثبَّت حارس شبكة يمنع كل اتصال خارجي.
///  * لا تحديثات OTA.
///  * البناء الرسمي لا يتأثر (القيمة `false` فيه، وكل الفروع تُحقّق شرطاً ثابتاً).
library;

import 'dart:io';

/// هل هذه نسخة معاينة؟ (ثابت وقت البناء)
const bool kPreviewBuild = bool.fromEnvironment('PREVIEW_BUILD', defaultValue: false);

/// تجاوز للاختبارات فقط: يسمح بتشغيل مسار المعاينة في اختبارات الوحدة
/// على البناء العادي. **لا يُستخدم في التطبيق الحقيقي** (يبقى false).
class PreviewMode {
  PreviewMode._();
  static bool testOverride = false;
}

/// هل نعمل الآن في وضع المعاينة؟ (بناء معاينة أو اختبار صريح)
bool get previewActive => kPreviewBuild || PreviewMode.testOverride;

/// هوية المالك المحلية في المعاينة: مربوطة بالحساب المحلي كي تبقى صفوف
/// الترقيم والسلع معزولة بين الحسابات على نفس الجهاز.
String previewOwnerUid(String accountId) => 'preview-owner-$accountId';

/// بيانات حساب المعاينة المحلي (بلا بريد ولا شبكة).
const String previewAccountName = 'حساب المعاينة (محلي)';
const String previewAccountPhone = '0600000000';
const String previewAccountPin = '123456';

/// حارس شبكة: في المعاينة لا يُسمح بأي اتصال خارجي إطلاقاً.
///
/// يمنع حتى المحاولة (يرمي استثناءً واضحاً) كي لا يلمس التطبيق الإنتاج
/// ولو بالخطأ، ويبقى كل شيء محلياً على الجهاز.
class PreviewNetworkGuard extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw const SocketException(
      'وضع المعاينة: الاتصال بالشبكة معطّل — كل البيانات محلية.',
    );
  }
}

/// يُثبَّت مرة واحدة عند الإقلاع في نسخة المعاينة.
void installPreviewNetworkGuard() {
  HttpOverrides.global = PreviewNetworkGuard();
}
