/// خادم Supabase وهمي (على 127.0.0.1) لعقد REST/GoTrue — مشترك بين الاختبارات.
///
/// ليس بديلاً عن اختبار مشروع حقيقي، لكنه يمرّ عبر مقابس وHTTP فعليين.
library;

import 'dart:convert';
import 'dart:io';

/// خادم HTTP حقيقي (على 127.0.0.1) يحاكي عقد Supabase REST/GoTrue.
/// الاختبار يمرّ عبر مقابس فعلية — لا كائنات وهمية.
class FakeSupabase {
  late HttpServer _server;
  final List<Map<String, Object?>> ops = <Map<String, Object?>>[];
  final Map<String, Map<String, Object?>> keyrings = <String, Map<String, Object?>>{};
  final List<Map<String, Object?>> devices = <Map<String, Object?>>[];
  final List<String> requestLog = <String>[];
  String userId = 'seed-user';

  /// البُرد المسجّلة فعلياً — كي يُعيد التسجيل المكرر رداً صريحاً (422).
  final Map<String, String> usersByEmail = <String, String>{};

  /// كلمات المرور كما خزّنها الخادم — كي يُرفض الدخول بكلمة خاطئة (سلوك GoTrue).
  final Map<String, String> passwordsByEmail = <String, String>{};

  /// مسار يُغلق فيه المقبس **بعد** تنفيذ العملية وقبل إرسال أي رد.
  /// يحاكي «وصل الطلب، ونجح الخادم، وضاع الرد».
  String? dropAfterPath;

  /// يمنع أي رد على هذا المسار قبل تنفيذه — محاكاة انقطاع قبل الوصول.
  bool offline = false;

  /// آخر بريد فُتحت له جلسة — يستخدمه `PUT /auth/v1/user` ليعرف من يغيّر كلمته
  /// (الخادم الحقيقي يعرف ذلك من رمز الجلسة؛ هنا الرموز ثابتة للتبسيط).
  String? lastSessionEmail;

  /// صارم: لا يقبل تسجيل دخول لبريد غير مسجّل (السلوك الحقيقي).
  /// الافتراضي متسامح كي لا تتغيّر الاختبارات القديمة.
  bool strictUsers = false;

  String get url => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> stop() async => _server.close(force: true);

  /// معرّفات المستخدمين التي رُفعت لها مفاتيح (للتحقق من عدم التكرار).
  List<String> userIdsInKeyrings() => keyrings.keys.toList()..sort();

  Future<String> _readBody(HttpRequest request) =>
      utf8.decoder.bind(request).join();

  Future<void> _json(HttpRequest request, Object? body, {int status = 200}) async {
    request.response.statusCode = status;
    request.response.headers.contentType = ContentType.json;
    if (body != null) {
      request.response.write(jsonEncode(body));
    }
    await request.response.close();
  }

  Future<void> _drop(HttpRequest request) async {
    final socket = await request.response.detachSocket(writeHeaders: false);
    socket.destroy();
  }

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    final body = await _readBody(request);
    requestLog.add('${request.method} $path');

    if (offline) {
      await _drop(request);
      return;
    }

    if (path == '/auth/v1/signup') {
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;
      final email = ((data['email'] as String?) ?? 'user@example.com').toLowerCase();

      if (path == dropAfterPath) {
        // الخادم ينشئ الحساب فعلاً ثم يضيع الرد.
        usersByEmail.putIfAbsent(email, () => 'user-${usersByEmail.length + 1}');
        passwordsByEmail[email] = (data['password'] as String?) ?? '';
        await _drop(request);
        return;
      }

      final existing = usersByEmail[email];
      if (existing != null) {
        await _json(
          request,
          <String, Object?>{
            'code': 422,
            'error_code': 'user_already_exists',
            'msg': 'User already registered',
          },
          status: 422,
        );
        return;
      }
      usersByEmail[email] = userId;
      passwordsByEmail[email] = (data['password'] as String?) ?? '';
      lastSessionEmail = email;
      await _json(request, <String, Object?>{
        'access_token': 'token-abc',
        'refresh_token': 'refresh-abc',
        'user': <String, Object?>{'id': userId, 'email': email},
      });
      return;
    }

    if (path == '/auth/v1/token') {
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;

      // تجديد الرمز: لا بريد في الطلب — نُعيد آخر جلسة معروفة (مثل GoTrue).
      if (data['refresh_token'] != null) {
        final owner = lastSessionEmail ??
            (usersByEmail.isEmpty ? null : usersByEmail.keys.first);
        if (owner == null) {
          await _json(request, <String, Object?>{'error': 'invalid_grant'}, status: 400);
          return;
        }
        lastSessionEmail = owner;
        await _json(request, <String, Object?>{
          'access_token': 'token-abc',
          'refresh_token': 'refresh-abc',
          'user': <String, Object?>{
            'id': usersByEmail[owner] ?? userId,
            'email': owner,
          },
        });
        return;
      }

      final email = ((data['email'] as String?) ?? 'user@example.com').toLowerCase();
      final known = usersByEmail[email];
      final stored = passwordsByEmail[email];
      if (strictUsers &&
          stored != null &&
          stored != ((data['password'] as String?) ?? '')) {
        await _json(request, <String, Object?>{'error': 'invalid_grant'}, status: 400);
        return;
      }
      if (known == null && strictUsers) {
        await _json(request, <String, Object?>{'error': 'invalid_grant'}, status: 400);
        return;
      }
      lastSessionEmail = email;
      await _json(request, <String, Object?>{
        'access_token': 'token-abc',
        'refresh_token': 'refresh-abc',
        'user': <String, Object?>{'id': known ?? userId, 'email': email},
      });
      return;
    }

    // تغيير كلمة المرور — يتطلب رمز جلسة، ويُحدّث «كلمة المرور على الخادم» فقط.
    if (path == '/auth/v1/user' && request.method == 'PUT') {
      final bearer = request.headers.value('Authorization') ?? '';
      final target = lastSessionEmail;
      if (!bearer.startsWith('Bearer ') || target == null) {
        await _json(request, <String, Object?>{'message': 'unauthorized'}, status: 401);
        return;
      }
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;
      final next = (data['password'] as String?) ?? '';
      if (next.length < 8) {
        await _json(request, <String, Object?>{'message': 'weak_password'}, status: 422);
        return;
      }
      passwordsByEmail[target] = next;
      await _json(request, <String, Object?>{'user': <String, Object?>{'email': target}});
      return;
    }

    if (request.headers.value('apikey') == null) {
      await _json(request, <String, Object?>{'message': 'missing apikey'}, status: 401);
      return;
    }
    if (!(request.headers.value('authorization') ?? '').startsWith('Bearer ')) {
      await _json(request, <String, Object?>{'message': 'missing bearer'}, status: 401);
      return;
    }

    if (path == '/rest/v1/keyrings' && request.method == 'POST') {
      final data = (jsonDecode(body) as Map).cast<String, Object?>();
      keyrings[data['user_id'] as String] = data;
      if (path == dropAfterPath) {
        await _drop(request);
        return;
      }
      await _json(request, null, status: 201);
      return;
    }
    if (path == '/rest/v1/keyrings' && request.method == 'GET') {
      final wanted = request.uri.queryParameters['user_id']?.replaceFirst('eq.', '');
      final row = keyrings[wanted];
      await _json(request, row == null ? <Object?>[] : <Object?>[row]);
      return;
    }
    if (path == '/rest/v1/devices' && request.method == 'POST') {
      final data = (jsonDecode(body) as Map).cast<String, Object?>();
      devices.removeWhere((d) =>
          d['user_id'] == data['user_id'] && d['device_id'] == data['device_id']);
      devices.add(data);
      await _json(request, null, status: 201);
      return;
    }
    if (path == '/rest/v1/devices' && request.method == 'PATCH') {
      final id = request.uri.queryParameters['device_id']?.replaceFirst('eq.', '');
      for (final d in devices) {
        if (d['device_id'] == id) d['revoked'] = true;
      }
      await _json(request, null, status: 200);
      return;
    }
    if (path == '/rest/v1/devices' && request.method == 'GET') {
      await _json(request, devices);
      return;
    }
    if (path == '/rest/v1/ops' && request.method == 'POST') {
      final rows = jsonDecode(body) as List;
      for (final row in rows) {
        final map = (row as Map).cast<String, Object?>();
        if (!ops.any((o) => o['op_id'] == map['op_id'])) ops.add(map);
      }
      await _json(request, null, status: 201);
      return;
    }
    if (path == '/rest/v1/ops' && request.method == 'GET') {
      final since = request.uri.queryParameters['hlc']?.replaceFirst('gt.', '');
      final wanted = request.uri.queryParameters['user_id']?.replaceFirst('eq.', '');
      final rows = ops
          .where((o) => wanted == null || o['user_id'] == wanted)
          .where((o) => since == null || (o['hlc'] as String).compareTo(since) > 0)
          .toList();
      await _json(request, rows);
      return;
    }

    await _json(request, <String, Object?>{'message': 'not found'}, status: 404);
  }
}
