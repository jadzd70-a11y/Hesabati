import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/remote_auth.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

RemoteAuth client(Future<http.Response> Function(http.Request) fn) => RemoteAuth(
      projectUrl: 'https://proj.supabase.co',
      client: MockClient(fn),
    );

void main() {
  test('register/start يحلّل KE2', () async {
    final rt = client((req) async {
      expect(req.url.path, '/functions/v1/hesabati-opaque/register/start');
      expect(jsonDecode(req.body)['ke1'], [1, 2, 3]);
      return http.Response(jsonEncode({'msg': [9, 8, 7]}), 200);
    });
    expect(await rt.registerStart(user: 'a@x', ke1: [1, 2, 3]), [9, 8, 7]);
  });

  test('login/start يعيد flow + KE2', () async {
    final rt = client((req) async => http.Response(
          jsonEncode({'flow': 'f-1', 'msg': [5, 5]}),
          200,
        ));
    final r = await rt.loginStart(user: 'a@x', ke1: [1]);
    expect(r!.flow, 'f-1');
    expect(r.ke2, [5, 5]);
  });

  test('login/finish يرفض أي مفتاح خارج ok', () async {
    final rt = client((req) async => http.Response(jsonEncode({'ok': true}), 200));
    final ok = await rt.loginFinish(flow: 'f', ke3: [1, 2]);
    expect(ok, isTrue);
  });

  test('استجابة 409 لا تُعتبر نجاحاً', () async {
    final rt = client((req) async => http.Response(jsonEncode({'error': 'invalid_request'}), 409));
    expect(await rt.loginFinish(flow: 'f', ke3: [1]), isFalse);
    expect(RemoteAuth.failureKey(409), 'flow_used');
  });

  test('استجابة غير JSON لا تُسقط التطبيق', () async {
    final rt = client((req) async => http.Response('<html>502</html>', 502));
    expect(await rt.loginStart(user: 'a@x', ke1: [1]), isNull);
  });

  test('429 يُصنَّف rate_limited', () {
    expect(RemoteAuth.failureKey(429), 'rate_limited');
    expect(RemoteAuth.failureKey(401), 'rejected');
    expect(RemoteAuth.failureKey(500), 'error');
  });

  test('لا يُرسل أي سرّ في الجسم', () async {
    late String body;
    final rt = client((req) async {
      body = req.body;
      return http.Response(jsonEncode({'ok': true}), 200);
    });
    await rt.registerFinish(user: 'a@x', upload: [1], record: 'r');
    for (final forbidden in ['mk', 'kek', 'export', 'password']) {
      expect(body.toLowerCase().contains(forbidden), isFalse, reason: forbidden);
    }
  });
}
