/// الدخول بـGoogle عبر ID Token — **بلا إنشاء حساب**.
library;

import 'package:google_sign_in/google_sign_in.dart';

class GoogleAuthException implements Exception {
  final String message;
  const GoogleAuthException(this.message);
  @override
  String toString() => message;
}

class GoogleAuth {
  const GoogleAuth._();

  /// معرّف عميل الويب (عام) — يُمرَّر وقت البناء من CI.
  static const String webClientId =
      String.fromEnvironment('GOOGLE_WEB_CLIENT_ID', defaultValue: '');

  static bool get configured => webClientId.isNotEmpty;

  static GoogleSignIn get _signIn => GoogleSignIn(
        serverClientId: configured ? webClientId : null,
      );

  /// يعيد id_token فقط. لا يُنشأ أي حساب هنا.
  static Future<String> idToken() async {
    if (!configured) {
      throw const GoogleAuthException(
        'إعداد Google غير مكتمل في هذا البناء (GOOGLE_WEB_CLIENT_ID).',
      );
    }
    final account = await _signIn.signIn();
    if (account == null) {
      throw const GoogleAuthException('أُلغيت العملية');
    }
    final auth = await account.authentication;
    final token = auth.idToken;
    if (token == null || token.isEmpty) {
      throw const GoogleAuthException('لم يصل id_token — تحقّق من إعداد العميل.');
    }
    return token;
  }

  static Future<void> signOut() => _signIn.signOut();
}
