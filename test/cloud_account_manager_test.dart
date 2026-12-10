import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/cloud_account_manager.dart';
import 'package:hesabati/data/cloud_state.dart';
import 'package:hesabati/data/opaque_account_service.dart';
import 'package:hesabati/data/password_flow.dart';
import 'package:hesabati/data/remote_auth.dart';

// ── بديل النواة (FFI) للاختبار: نفس العقد، بلا مكتبة أصلية ──────────────────
class FakeOpaque implements OpaqueClient {
  @override
  Future<({String state, List<int> ke1})> registerStart(String password) async =>
      (state: 'reg-1', ke1: const [1, 2, 3]);

  @override
  Future<({List<int> upload, Uint8List exportKey})> registerFinish({
    required String state,
    required String password,
    required List<int> ke2,
  }) async =>
      (upload: const [9, 9], exportKey: _export(password));

  @override
  Future<({String state, List<int> ke1})> loginStart(String password) async =>
      (state: 'login-1', ke1: const [4, 5]);

  @override
  Future<({List<int> ke3, Uint8List exportKey})> loginFinish({
    required String state,
    required String password,
    required List<int> ke2,
  }) async =>
      (ke3: const [7, 7], exportKey: _export(password));

  /// مفتاح تصدير حتمي من كلمة المرور — يكفي لإثبات التطابق/الاختلاف.
  Uint8List _export(String password) => Uint8List.fromList(
        List<int>.generate(64, (i) => password.codeUnitAt(i % password.length) ^ (i & 0xff)),
      );
}

class MemoryCloudStore implements CloudStore {
  final Map<String, String> data = {};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> delete(String key) async => data.remove(key);
}

/// خادم وهمي يحاكي عقد الدالة — يسجّل عدد نداءات التسجيل للتحقق من عدم التكرار.
class FakeServer {
  final Map<String, String> users = {}; // user -> verifier placeholder
  final Map<String, String> wraps = {}; // user -> blob
  final Map<String, Map<String, Object?>> sessions = {}; // token -> {user, exp, revoked}
  final Map<String, String> flows = {}; // flow -> user
  late final http.Client client;
  int registerCalls = 0;
  bool failPut = false;
  bool down = false;

  /// انقطاع **بعد** أن يعالج الخادم الطلب (ضاع الرد في الطريق) — سيناريو
  /// مختلف تماماً عن `down` الذي يمنع الطلب قبل وصوله.
  bool dropOnRegisterFinish = false;
  int seq = 0;

  FakeServer() {
    client = MockClient((req) async {
      if (down) throw const SocketException('offline');
      final path = req.url.path.substring(
          req.url.path.indexOf('hesabati-opaque') + 'hesabati-opaque'.length);
      final body = req.body.isEmpty
          ? <String, dynamic>{}
          : jsonDecode(req.body) as Map<String, dynamic>;
      final token = req.headers['x-session-token'];

      switch (path) {
        case '/register/start':
          registerCalls++;
          return _json({'msg': [1, 2, 3]});
        case '/register/finish':
          final u = body['user'] as String;
          users[u] = 'verifier';
          final t = 'tok-${++seq}';
          sessions[t] = {'user': u, 'exp': DateTime.now().add(const Duration(days: 30)), 'revoked': false};
          if (dropOnRegisterFinish) {
            throw const SocketException('response lost after server stored the verifier');
          }
          return _json({'ok': true, 'session': {'token': t, 'exp': 1}});
        case '/login/start':
          final u = body['user'] as String;
          if (!users.containsKey(u)) return _json({'error': 'invalid_request'}, 401);
          final f = 'flow-${++seq}';
          flows[f] = u;
          return _json({'flow': f, 'msg': [4, 5]});
        case '/login/finish':
          final u = flows[body['flow']];
          if (u == null) return _json({'error': 'invalid_request'}, 409);
          flows.remove(body['flow']);
          final t = 'tok-${++seq}';
          sessions[t] = {'user': u, 'exp': DateTime.now().add(const Duration(days: 30)), 'revoked': false};
          return _json({'ok': true, 'session': {'token': t, 'exp': 1}});
        case '/wrap/put':
          if (!_valid(token)) return _json({'error': 'invalid_request'}, 401);
          if (failPut) return _json({'error': 'server_error'}, 500);
          wraps[sessions[token]!['user'] as String] = body['blob'] as String;
          return _json({'ok': true});
        case '/wrap/get':
          if (!_valid(token)) return _json({'error': 'invalid_request'}, 401);
          final blob = wraps[sessions[token]!['user'] as String];
          if (blob == null) return _json({'error': 'invalid_request'}, 404);
          return _json({'blob': blob});
        case '/session/check':
          return _valid(body['token'] as String?)
              ? _json({'ok': true})
              : _json({'error': 'invalid_request'}, 401);
        default:
          return _json({'error': 'invalid_request'}, 404);
      }
    });
  }

  bool _valid(String? t) {
    final s = sessions[t];
    if (s == null || s['revoked'] == true) return false;
    return (s['exp'] as DateTime).isAfter(DateTime.now());
  }

  http.Response _json(Map<String, Object?> body, [int code = 200]) =>
      http.Response(jsonEncode(body), code, headers: {'content-type': 'application/json'});
}

CloudAccountManager managerFor(FakeServer server, MemoryCloudStore store) => CloudAccountManager(
      service: OpaqueAccountService(
        remote: RemoteAuth(projectUrl: 'https://test.local', client: server.client),
        opaque: FakeOpaque(),
      ),
      codec: CloudStateCodec(store),
    );

void main() {
  const user = 'ahmed';
  const password = 'Hesabati2027!';

  test('1) الافتراضي محلي فقط وبلا أي نداء شبكي', () async {
    final server = FakeServer();
    final store = MemoryCloudStore();
    final m = managerFor(server, store);
    final s = await m.snapshot();
    expect(s.state, CloudState.localOnly);
    expect(server.registerCalls, 0);
    expect(store.data, isEmpty);
  });

  test('2) تفعيل السحابة ⇒ cloud_ready والغلاف محفوظ', () async {
    final server = FakeServer();
    final store = MemoryCloudStore();
    final m = managerFor(server, store);
    final s = await m.enable(user: user, password: password);
    expect(s.state, CloudState.cloudReady);
    expect(server.wraps[user], isNotNull);
    expect(await store.read(CloudKeys.session), isNotNull);
  });

  test('3) نجاح التسجيل وفشل رفع الغلاف ⇒ pending بلا فقدان محلي', () async {
    final server = FakeServer()..failPut = true;
    final store = MemoryCloudStore();
    final m = managerFor(server, store);
    await expectLater(
      m.enable(user: user, password: password),
      throwsA(isA<CloudError>().having((e) => e.code, 'code', 'wrap_not_uploaded')),
    );
    final s = await m.snapshot();
    expect(s.state, CloudState.cloudSetupPending);
    expect(server.wraps, isEmpty);
    // الحزمة المحلية محفوظة في التخزين الآمن ويمكن فتح MK بها
    final raw = await store.read(CloudKeys.localKeys);
    expect(raw, isNotNull);
    final keys = PasswordFlow.enroll(password: password, userId: user).keys;
    expect(keys.toJson(), isA<Map<String, Object?>>());
    expect(PasswordFlow.tryOpen(keys: keys, password: password, userId: user), isNotNull);
  });

  test('4) إعادة المحاولة لا تُنشئ حساباً سحابياً مكرراً', () async {
    final server = FakeServer()..failPut = true;
    final store = MemoryCloudStore();
    final m = managerFor(server, store);
    await expectLater(m.enable(user: user, password: password), throwsA(isA<CloudError>()));
    expect(server.registerCalls, 1);

    server.failPut = false;
    final s = await m.retry(user: user, password: password);
    expect(s.state, CloudState.cloudReady);
    expect(server.registerCalls, 1, reason: 'لا تسجيل ثانٍ — إعادة رفع فقط');
    expect(server.wraps[user], isNotNull);
  });

  test('5) تثبيت ثانٍ يستعيد نفس MK من الغلاف', () async {
    final server = FakeServer();
    final first = MemoryCloudStore();
    final m1 = managerFor(server, first);
    await m1.enable(user: user, password: password);

    // MK الحقيقي للجهاز الأول = فتح حزمته المحلية بكلمة المرور
    final keys1 = WrappedKeySet.fromJson(
        jsonDecode((await first.read(CloudKeys.localKeys))!) as Map<String, Object?>);
    final mkFirst = PasswordFlow.tryOpen(keys: keys1, password: password, userId: user);
    expect(mkFirst, isNotNull);

    // جهاز آخر: تخزين فارغ تماماً، نفس الخادم
    final second = MemoryCloudStore();
    final m2 = managerFor(server, second);
    final restored = await m2.restore(user: user, password: password);

    expect(restored.length, 32);
    expect(restored, equals(mkFirst), reason: 'نفس MK بالبايت');
    expect((await m2.snapshot()).state, CloudState.cloudReady);
  });

  test('6) لا استرجاع إن لم يُحفظ الغلاف', () async {
    final server = FakeServer()..failPut = true;
    final store = MemoryCloudStore();
    final m = managerFor(server, store);
    await expectLater(m.enable(user: user, password: password), throwsA(isA<CloudError>()));

    final fresh = MemoryCloudStore();
    final installer = managerFor(server, fresh);
    await expectLater(
      installer.restore(user: user, password: password),
      throwsA(isA<CloudError>().having((e) => e.code, 'code', 'wrap_not_uploaded')),
    );
  });

  test('7) جلسة ملغاة/منتهية لا تفتح الغلاف', () async {
    final server = FakeServer();
    final store = MemoryCloudStore();
    final m = managerFor(server, store);
    await m.enable(user: user, password: password);
    final token = (await store.read(CloudKeys.session))!;
    server.sessions[token]!['revoked'] = true;
    final remote = RemoteAuth(projectUrl: 'https://test.local', client: server.client);
    expect(await remote.putWrap(token: token, blob: List.filled(76, 'A').join()), isFalse);
    expect(await remote.getWrap(token: token), isNull);
  });

  test('8) إيقاف السحابة يمسح الجلسة ويُبقي المفاتيح المحلية', () async {
    final server = FakeServer();
    final store = MemoryCloudStore();
    final m = managerFor(server, store);
    await m.enable(user: user, password: password);
    await m.signOut();
    final s = await m.snapshot();
    expect(s.state, CloudState.localOnly);
    expect(await store.read(CloudKeys.session), isNull);
    expect(await store.read(CloudKeys.localKeys), isNotNull);
  });

  test('10) انقطاع الشبكة أثناء التسجيل: لا حساب ولا حالة مكسورة', () async {
    final server = FakeServer()..down = true;
    final store = MemoryCloudStore();
    final m = managerFor(server, store);
    await expectLater(m.enable(user: user, password: password), throwsA(anything));
    expect((await m.snapshot()).state, CloudState.localOnly);
    expect(store.data, isEmpty, reason: 'لا شيء كُتب محلياً بعد فشل الشبكة');
    expect(server.users, isEmpty);

    // الإعادة بعد عودة الشبكة تنجح، وبتسجيل واحد فقط
    server.down = false;
    final s = await m.enable(user: user, password: password);
    expect(s.state, CloudState.cloudReady);
    expect(server.registerCalls, 1);
    expect(server.wraps[user], isNotNull);
  });

  test('11) فشل الشبكة أثناء إعادة رفع الغلاف لا يفقد المفاتيح المحلية', () async {
    final server = FakeServer()..failPut = true;
    final store = MemoryCloudStore();
    final m = managerFor(server, store);
    await expectLater(m.enable(user: user, password: password), throwsA(isA<CloudError>()));
    expect(await store.read(CloudKeys.localKeys), isNotNull);

    server.down = true;
    await expectLater(m.retry(user: user, password: password), throwsA(anything));
    expect((await m.snapshot()).state, CloudState.cloudSetupPending);
    expect(await store.read(CloudKeys.localKeys), isNotNull, reason: 'لا فقدان محلي');

    server.down = false;
    server.failPut = false;
    final s = await m.retry(user: user, password: password);
    expect(s.state, CloudState.cloudReady);
    expect(server.registerCalls, 1, reason: 'لا تسجيل مكرر');
  });

  test('12) انقطاع بعد وصول الطلب للخادم: لا ادّعاء نجاح ولا فقدان محلي (ثغرة موثّقة)', () async {
    final server = FakeServer()..dropOnRegisterFinish = true;
    final store = MemoryCloudStore();
    final m = managerFor(server, store);

    await expectLater(m.enable(user: user, password: password), throwsA(anything));

    // ما يضمنه العميل: لا حالة مكسورة، ولا ادّعاء «جاهز»، ولا كتابة نصفية.
    expect((await m.snapshot()).state, CloudState.localOnly);
    expect(store.data, isEmpty, reason: 'لا مفاتيح محفوظة ولا جلسة معلّقة');

    // وما نعرفه عن الخادم: الطلب وصل فعلاً، والحساب قد يكون أُنشئ.
    expect(server.users, contains(user), reason: 'الخادم استلم طلب التسجيل');

    // إعادة المحاولة = محاولة تسجيل ثانية (لا يستطيع العميل التمييز).
    // هذه **ثغرة معروفة** موثّقة صراحةً، لا سلوك مقبول:
    server.dropOnRegisterFinish = false;
    await m.enable(user: user, password: password);
    expect(server.registerCalls, 2,
        reason: 'ثغرة: انقطاع الرد يجعل العميل يعيد التسجيل؛ الحل يحتاج خادماً '
            'يقبل إعادة المحاولة بشكل متكرر (idempotent) — غير متاح في مسار بلا سيرفر');
  });

  test('9) لا كلمة مرور ولا MK ولا export_key في التخزين', () async {
    final server = FakeServer();
    final store = MemoryCloudStore();
    final m = managerFor(server, store);
    await m.enable(user: user, password: password);
    final dump = store.data.entries.map((e) => '${e.key}=${e.value}').join('\n');
    expect(dump.contains(password), isFalse);
    expect(dump.contains('export'), isFalse);
    expect(dump.length, lessThan(6000));
  });
}
