import 'account_service.dart';
import 'http_transport.dart';
import 'recovery_link.dart';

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
  static const String handoffPath = '/functions/v1/hesabati-recovery';

  /// مسار صفحة التسليم عند نطاق مملوك (App Links verified) — يُفعّل لاحقاً.
  static const String appLinkPath = '/auth-callback';

  /// المخطط المخصّص — يبقى مدعوماً للتوافق وللأجهزة القديمة.
  static const String customSchemeUri = 'ma.hesabati.preview://auth-callback';

  String get redirectUri {
    final base = config.url.trim().replaceAll(RegExp(r'/+$'), '');
    if (base.isEmpty) return customSchemeUri;
    return '$base$handoffPath';
  }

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
