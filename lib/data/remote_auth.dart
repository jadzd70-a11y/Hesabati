import 'dart:convert';

import 'package:http/http.dart' as http;

/// عميل دالة `hesabati-opaque` — بروتوكول فقط، بلا أسرار.
///
/// يعمل مع نواة العميل (Rust عبر dart:ffi) في التطبيق، ويرسل فقط:
///   KE1 (تسجيل/دخول) · KE3 · upload · flow id
/// ولا يرسل أبداً: MK · KEK · export key · كلمة المرور.
class RemoteAuth {
  final Uri base;
  final http.Client _client;

  RemoteAuth({required String projectUrl, http.Client? client})
      : base = Uri.parse('$projectUrl/functions/v1/hesabati-opaque'),
        _client = client ?? http.Client();

  Map<String, String> _headers() => const {
        'content-type': 'application/json',
        'cache-control': 'no-store',
      };

  Future<Map<String, dynamic>> _post(String path, Map<String, Object?> body) async {
    final res = await _client.post(
      base.replace(path: '${base.path}$path'),
      headers: _headers(),
      body: jsonEncode(body),
    );
    Map<String, dynamic> json;
    try {
      json = jsonDecode(res.body) as Map<String, dynamic>;
    } catch (_) {
      json = <String, dynamic>{'error': 'bad_response'};
    }
    return <String, dynamic>{...json, '_status': res.statusCode};
  }

  /// الخطوة 1 من التسجيل: يُرسل KE1 ويعيد KE2.
  Future<List<int>?> registerStart({required String user, required List<int> ke1}) async {
    final r = await _post('/register/start', {'user': user, 'ke1': ke1});
    final msg = r['msg'];
    return msg is List ? msg.cast<int>() : null;
  }

  /// الخطوة 2: يرفع upload ليُخزَّن المُثبِّت على الخادم.
  Future<bool> registerFinish({
    required String user,
    required List<int> upload,
    String record = '',
  }) async {
    final r = await _post('/register/finish', {
      'user': user,
      'upload': upload,
      'record': record,
    });
    return r['ok'] == true;
  }

  /// بدء الدخول: يعيد (flow, KE2).
  Future<({String flow, List<int> ke2})?> loginStart({
    required String user,
    required List<int> ke1,
  }) async {
    final r = await _post('/login/start', {'user': user, 'ke1': ke1});
    final flow = r['flow'];
    final msg = r['msg'];
    if (flow is! String || msg is! List) return null;
    return (flow: flow, ke2: msg.cast<int>());
  }

  /// إنهاء الدخول: KE3 مقابل `{ok:true}` فقط — لا مفاتيح من الخادم.
  Future<bool> loginFinish({required String flow, required List<int> ke3}) async {
    final r = await _post('/login/finish', {'flow': flow, 'ke3': ke3});
    return r['ok'] == true;
  }

  /// تصنيف الفشل للواجهة: 429 = محدود، 409 = تدفق مستعمل/منتهي، 401 = رفض.
  static String failureKey(int status) {
    switch (status) {
      case 429:
        return 'rate_limited';
      case 409:
        return 'flow_used';
      case 401:
        return 'rejected';
      default:
        return 'error';
    }
  }
}
