/// قراءة رابط استرجاع كلمة المرور القادم من بريد Supabase (Deep Link).
///
/// الرابط يعود إلى التطبيق عبر `ma.hesabati.app://auth-callback` (المخطط
/// الرسمي؛ والمعاينة القديمة تبقى مقبولة للقراءة) ويحمل
/// رموز الجلسة في الـfragment (Implicit flow)، مثل:
/// `.../auth-callback#access_token=...&refresh_token=...&type=recovery`.
///
/// لا يُطبع أي رمز ولا يُخزَّن؛ تُبنى منه جلسة في الذاكرة فقط.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'account_service.dart';
import 'http_transport.dart';

@immutable
class RecoveryLink {
  const RecoveryLink._();

  /// معاملات الرابط من الـfragment ثم الـquery (الـfragment أولاً).
  static Map<String, String> params(Uri uri) {
    final out = <String, String>{};
    void parse(String raw) {
      if (raw.isEmpty) return;
      for (final part in raw.split('&')) {
        if (part.isEmpty) continue;
        final eq = part.indexOf('=');
        if (eq <= 0) continue;
        final key = Uri.decodeComponent(part.substring(0, eq));
        final value = Uri.decodeComponent(part.substring(eq + 1));
        out.putIfAbsent(key, () => value);
      }
    }

    parse(uri.fragment);
    parse(uri.query);
    return out;
  }

  /// هل هذا رابط استرجاع كلمة مرور يعنينا؟
  static bool isRecovery(Uri uri) {
    final p = params(uri);
    return p['type'] == 'recovery' &&
        (p.containsKey('access_token') || p.containsKey('error'));
  }

  /// رمز رابط البريد كما يظهر في رسالة Supabase:
  /// `https://<project>.supabase.co/auth/v1/verify?token=<hash>&type=recovery`.
  ///
  /// يُستعمل فقط عندما لا يفتح الرابط التطبيق (متصفح Gmail يمنع أحياناً
  /// مخططات التطبيقات)، فيلصق المستخدم الرابط بنفسه. ليس رمزاً رقمياً:
  /// نرفض أي قيمة قصيرة أو رقمية بحتة.
  static String? verifyToken(Uri uri) {
    final p = params(uri);
    if (p['type'] != 'recovery') return null;
    final token = p['token'] ?? p['token_hash'];
    if (token == null || token.length < 20) return null;
    if (RegExp(r'^[0-9]+$').hasMatch(token)) return null;
    return token;
  }

  /// يبني جلسة من رموز الرابط. يرمي [AccountException] برسالة عربية عند الفشل.
  static SupabaseSession sessionFrom(Uri uri) {
    final p = params(uri);

    final errorCode = p['error_code'] ?? p['error'];
    if (errorCode != null && errorCode.isNotEmpty) {
      final description = p['error_description'] ?? '';
      final expired = errorCode.contains('expired') ||
          description.toLowerCase().contains('expired');
      throw AccountException(
        expired
            ? 'انتهت صلاحية رابط الاسترجاع أو استُخدم سابقاً. اطلب رابطاً '
                'جديداً من شاشة «نسيت الكود السري؟».'
            : 'رابط الاسترجاع غير صالح ($errorCode). اطلب رابطاً جديداً.',
      );
    }

    final accessToken = p['access_token'];
    final refreshToken = p['refresh_token'] ?? '';
    if (accessToken == null || accessToken.isEmpty) {
      if (p.containsKey('code')) {
        throw const AccountException(
          'هذا الرابط بنمط PKCE وغير مدعوم في التطبيق. اطلب رابطاً جديداً '
          'من شاشة «نسيت الكود السري؟».',
        );
      }
      throw const AccountException(
        'الرابط لا يحتوي جلسة استرجاع صالحة. اطلب رابطاً جديداً.',
      );
    }

    final claims = _claims(accessToken);
    final userId = claims['sub'] as String?;
    final email = (claims['email'] as String?) ??
        (p['email'] ?? '');
    if (userId == null || userId.isEmpty) {
      throw const AccountException(
        'تعذّر قراءة هوية الحساب من الرابط. اطلب رابطاً جديداً.',
      );
    }

    return SupabaseSession(
      accessToken: accessToken,
      refreshToken: refreshToken,
      userId: userId,
      email: email,
    );
  }

  /// يفكّ حِمل JWT بلا تحقق توقيع (التوقيع يتحقّق منه الخادم عند الاستخدام).
  static Map<String, Object?> _claims(String jwt) {
    try {
      final parts = jwt.split('.');
      if (parts.length < 2) return const <String, Object?>{};
      var payload = parts[1].replaceAll('-', '+').replaceAll('_', '/');
      final pad = payload.length % 4;
      if (pad != 0) payload = payload.padRight(payload.length + (4 - pad), '=');
      final decoded = jsonDecode(utf8.decode(base64Decode(payload)));
      if (decoded is Map) return decoded.cast<String, Object?>();
    } catch (_) {
      // رمز مشوّه — سيُرفض عند الخادم برسالة واضحة.
    }
    return const <String, Object?>{};
  }
}
