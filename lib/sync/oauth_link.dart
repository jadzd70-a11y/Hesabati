/// ربط Gmail بالحساب الحالي عبر OAuth + PKCE (تدفّق المتصفح).
///
/// الربط لا يُنشئ مستخدماً جديداً: الخادم يضيف الهوية إلى `user_id` الحالي.
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'auth_callback.dart';

class PkcePair {
  final String verifier;
  final String challenge;
  const PkcePair(this.verifier, this.challenge);
}

class OAuthLink {
  const OAuthLink._();

  /// المخطط الذي يجب أن يعود إليه المتصفح (مصدر واحد: auth_callback.dart).
  static const String redirectUri = kAuthCallbackUri;

  static const String provider = 'google';

  static PkcePair generatePkce({Random? random}) {
    final r = random ?? Random.secure();
    final bytes = List<int>.generate(32, (_) => r.nextInt(256));
    final verifier = base64Url.encode(bytes).replaceAll('=', '');
    final digest = sha256.convert(utf8.encode(verifier)).bytes;
    final challenge = base64Url.encode(digest).replaceAll('=', '');
    return PkcePair(verifier, challenge);
  }

  static Uri authorizeUri({required String supabaseUrl, required PkcePair pkce}) {
    final base = supabaseUrl.replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base/auth/v1/authorize').replace(
      queryParameters: <String, String>{
        'provider': provider,
        'redirect_to': redirectUri,
        'code_challenge': pkce.challenge,
        'code_challenge_method': 's256',
        'flow_type': 'pkce',
      },
    );
  }

  /// يستخرج `code` من رابط العودة. `null` إن أُلغي أو فشل.
  static String? codeFrom(Uri callback) {
    if (!callback.toString().startsWith(redirectUri)) return null;
    final error = callback.queryParameters['error'];
    if (error != null && error.isNotEmpty) return null;
    final code = callback.queryParameters['code'];
    return (code == null || code.isEmpty) ? null : code;
  }
}
