/// مصدر واحد وحيد لعنوان إرجاع روابط الاسترجاع.
///
/// سبب وجود هذا الملف: كان العنوان مكرّراً في مكانين (`RecoveryGateway` و
/// `AccountService._recoveryRedirectUri`) — أي تعديل في أحدهما يجعل السيرفر
/// يوجّه إلى عنوان لا يعرفه التطبيق، فيصل المستخدم إلى صفحة ويب ولا يُفتح
/// التطبيق. الآن العنوان ثابت واحد يستهلكه الطرفان، ويُقارَن به ما يصل فعلًا.
library;

import 'auth_callback.dart';

class RecoveryRedirect {
  const RecoveryRedirect._();

  /// نطاق نملكه ويخدم `/.well-known/assetlinks.json` فقط — لا صفحة وسيط.
  static const String appLinkOrigin = 'https://jadzd70-a11y.github.io';

  /// مسار صفحة التسليم على النطاق المملوك.
  static const String appLinkPath = '/auth-callback';

  /// العنوان الذي نطلبه من Supabase حرفياً — بلا شرطة نهائية كي لا يحدث 301
  /// قبل أن يلتقط النظام الرابط. هذا المسار **ليس صفحة ويب**: لا يوجد ملف
  /// HTML يخدمه، فالطريق الوحيد هو التطبيق نفسه (Verified App Link).
  static const String appLinkUri = '$appLinkOrigin$appLinkPath';

  /// صفحة التسليم القديمة على نطاق Supabase (لم يعد ممكناً توثيقها كـApp Link).
  /// تبقى مقبولة في التطبيق فقط لروابط أُرسلت قبل التحويل.
  static const String legacyHandoffPath = '/functions/v1/hesabati-recovery';

  /// المخطط المخصّص — توافق فقط (Chrome يمنع فتحه من إعادة توجيه خادم).
  static const String customSchemeUri = kAuthCallbackUri;

  /// يحذف الشرطة النهائية كي تتطابق `/auth-callback` و`/auth-callback/`.
  static String normalizePath(String path) {
    var p = path;
    while (p.length > 1 && p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    return p;
  }

  /// هل هذا رابط تسليم على النطاق المملوك (App Link)؟
  static bool isAppLink(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host == 'jadzd70-a11y.github.io' &&
      normalizePath(uri.path) == appLinkPath;

  /// رابط صفحة التسليم القديمة على نطاق Supabase.
  static bool isLegacyHandoff(Uri uri) =>
      uri.scheme == 'https' &&
      uri.path.isNotEmpty &&
      uri.path.startsWith(legacyHandoffPath);

  /// مخطط التطبيق المخصّص.
  static bool isCustomScheme(Uri uri) =>
      isOurCallbackScheme(uri.scheme) && uri.host == kAuthCallbackHost;

  /// كل أشكال الروابط التي يستقبلها التطبيق — بلا شرط على الشرطة النهائية.
  static bool accepts(Uri uri) =>
      isAppLink(uri) || isLegacyHandoff(uri) || isCustomScheme(uri);
}
