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

  String get url => 'http://127.0.0.1:${_server.port}';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_handle);
  }

  Future<void> stop() async => _server.close(force: true);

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

  Future<void> _handle(HttpRequest request) async {
    final path = request.uri.path;
    final body = await _readBody(request);
    requestLog.add('${request.method} $path');

    if (path == '/auth/v1/signup' || path == '/auth/v1/token') {
      final data = body.isEmpty ? <String, Object?>{} : jsonDecode(body) as Map;
      final email = (data['email'] as String?) ?? 'user@example.com';
      await _json(request, <String, Object?>{
        'access_token': 'token-abc',
        'refresh_token': 'refresh-abc',
        'user': <String, Object?>{'id': userId, 'email': email},
      });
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
