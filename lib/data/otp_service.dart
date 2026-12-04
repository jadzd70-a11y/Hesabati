import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'auth_repository.dart';

/// نتيجة عملية OTP — النجاح فقط عند استجابة الخادم الفعلية
class OtpResult {
  final bool ok;
  final String? error;
  final int? statusCode;
  const OtpResult._(this.ok, this.error, this.statusCode);
  factory OtpResult.success({int? statusCode}) => OtpResult._(true, null, statusCode);
  factory OtpResult.failure(String error, {int? statusCode}) => OtpResult._(false, error, statusCode);
}

/// إرسال والتحقق من رمز OTP عبر Supabase Auth (مزوّد الهاتف/واتساب مثل Twilio)
/// لا توجد «حالة نجاح وهمية» — أي فشل شبكة أو إعداد يُعرض كما هو
class OtpService {
  final AuthRepository _auth;
  OtpService(this._auth);

  /// تحويل الرقم إلى صيغة دولية — الافتراضي المغرب (+212) لأن السوق المستهدف
  static String toInternational(String input) {
    var digits = input.replaceAll(RegExp(r'\D'), '');
    if (digits.startsWith('00')) digits = digits.substring(2);
    if (digits.startsWith('0')) {
      // 06XXXXXXXX / 07XXXXXXXX → +2126XXXXXXXX
      return '+212${digits.substring(1)}';
    }
    if (digits.startsWith('212')) return '+$digits';
    return '+$digits';
  }

  Future<OtpResult> sendOtp(String phone) async {
    final cfg = await _auth.getOtpConfig();
    if (!await _auth.isOtpConfigured()) {
      return OtpResult.failure('not_configured');
    }
    final international = toInternational(phone);
    return _post(cfg, '/auth/v1/otp', {
      'phone': international,
      'channel': 'whatsapp',
      'create_user': false,
    });
  }

  Future<OtpResult> verifyOtp(String phone, String token) async {
    final cfg = await _auth.getOtpConfig();
    if (!await _auth.isOtpConfigured()) {
      return OtpResult.failure('not_configured');
    }
    final international = toInternational(phone);
    final cleanToken = token.trim();
    if (cleanToken.isEmpty) {
      return OtpResult.failure('empty_token');
    }
    return _post(cfg, '/auth/v1/verify', {
      'phone': international,
      'token': cleanToken,
      'type': 'sms',
    });
  }

  Future<OtpResult> _post(({String url, String anonKey}) cfg, String path, Map<String, Object?> body) async {
    final base = cfg.url.trim().replaceAll(RegExp(r'/+$'), '');
    final uri = Uri.parse('$base$path');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.postUrl(uri);
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
      request.headers.set('apikey', cfg.anonKey.trim());
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${cfg.anonKey.trim()}');
      request.write(jsonEncode(body));
      final response = await request.close().timeout(const Duration(seconds: 20));
      final text = await response.transform(utf8.decoder).join();
      final code = response.statusCode;
      if (code >= 200 && code < 300) {
        return OtpResult.success(statusCode: code);
      }
      String? serverMessage;
      try {
        final decoded = jsonDecode(text);
        if (decoded is Map) {
          serverMessage = (decoded['msg'] ?? decoded['error_description'] ?? decoded['message'] ?? decoded['error'])?.toString();
        }
      } catch (_) {
        serverMessage = text.isEmpty ? null : text;
      }
      return OtpResult.failure(serverMessage ?? 'http_$code', statusCode: code);
    } on SocketException catch (_) {
      return OtpResult.failure('network');
    } on TimeoutException catch (_) {
      return OtpResult.failure('timeout');
    } on FormatException catch (_) {
      return OtpResult.failure('invalid_url');
    } catch (e) {
      return OtpResult.failure(e.toString());
    } finally {
      client.close(force: true);
    }
  }
}
