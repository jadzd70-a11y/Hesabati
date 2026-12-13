import 'account_service.dart';
import 'http_transport.dart';
import 'recovery_link.dart';
import 'recovery_redirect.dart';

/// شبكة مسار الاسترجاع: إرسال الرابط، ثم تحويل ما يلصقه المستخدم إلى جلسة.
///
/// مفصولة كي تُختبر الواجهة بقناة مزيفة بلا أي شبكة حقيقية.
class RecoveryGateway {
  RecoveryGateway({required this.config});

  final SupabaseConfig config;

  /// مسار صفحة التسليم على HTTPS (تُنشأ من Supabase Functions).
  ///
  /// لماذا لا نستخدم مخطط التطبيق فقط؟ Supabase تعيد 303 إلى المخطط المخصّص،
  /// لكن Chrome يمنع فتح مخطط تطبيق من إعادة توجيه خادم. لذلك نوجّه إلى صفحة
  /// HTTPS: المتصفح إما يسلّمها إلى التطبيق مباشرة (intent filter https)،
  /// أو يعرض صفحة تنقل فوراً إلى التطبيق مع الرموز.
  static const String handoffPath = RecoveryRedirect.legacyHandoffPath;

  /// مسار صفحة التسليم على النطاق المملوك (App Links موثّقة).
  static const String appLinkPath = RecoveryRedirect.appLinkPath;

  /// المخطط المخصّص — يبقى مدعوماً للتوافق وللأجهزة القديمة.
  static const String customSchemeUri = RecoveryRedirect.customSchemeUri;

  /// العنوان الذي يُرسل إلى Supabase — ثابت واحد لا يُشتق من إعدادات المشروع،
  /// كي لا يختلف أبداً عن المضيف المعلن في المانيفست والموثّق في assetlinks.
  String get redirectUri => RecoveryRedirect.appLinkUri;

  SupabaseRestClient client() => SupabaseRestClient(config: config);

  /// يطلب من Supabase إرسال رسالة «Reset password».
  Future<void> sendRecoveryLink(String email) async {
    await client().sendPasswordRecovery(email: email, redirectTo: redirectUri);
  }

  /// يحوّل رابطاً (رابط عودة للتطبيق أو رابط رسالة Supabase) إلى جلسة.
  Future<SupabaseSession> sessionFromLink(Uri uri) async {
    if (RecoveryLink.isRecovery(uri)) {
      // رابط يعود للتطبيق مباشرة: الرموز في الـfragment.
      return RecoveryLink.sessionFrom(uri);
    }
    final token = RecoveryLink.verifyToken(uri);
    if (token == null) {
      throw const AccountException(
        'هذا ليس رابط استرجاع من رسالة «Reset password». انسخ الرابط '
        'كاملاً من الرسالة والصقه هنا.',
      );
    }
    return client().verifyTokenHash(tokenHash: token, type: 'recovery');
  }
}
