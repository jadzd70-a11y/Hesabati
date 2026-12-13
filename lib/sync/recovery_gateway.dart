import 'account_service.dart';
import 'http_transport.dart';
import 'recovery_link.dart';

/// شبكة مسار الاسترجاع: إرسال الرابط، ثم تحويل ما يلصقه المستخدم إلى جلسة.
///
/// مفصولة كي تُختبر الواجهة بقناة مزيفة بلا أي شبكة حقيقية.
class RecoveryGateway {
  RecoveryGateway({required this.config});

  final SupabaseConfig config;

  static const String redirectUri = 'ma.hesabati.preview://auth-callback';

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
