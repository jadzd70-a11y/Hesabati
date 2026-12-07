import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;
  late SupabaseRestClient client;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_http_');
    server = FakeSupabase();
    await server.start();
    client = SupabaseRestClient(
      config: SupabaseConfig(url: server.url, anonKey: 'anon-key'),
    );
  });

  tearDown(() async {
    await server.stop();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<DatabaseService> device(String name) async {
    final service = DatabaseService(p.join(dir.path, '$name.db'));
    await service.database;
    return service;
  }

  test('تسجيل و دخول: يُعاد معرّف المستخدم والتوكن', () async {
    final session = await client.signIn(email: 'a@b.com', password: 'pw');
    expect(session.userId, 'seed-user');
    expect(session.accessToken, 'token-abc');
    expect(session.email, 'a@b.com');
    expect(server.requestLog, contains('POST /auth/v1/token'));
  });

  test('كل طلب بيانات يحمل apikey و Bearer', () async {
    final session = await client.signIn(email: 'a@b.com', password: 'pw');
    await client.listDevices(session);
    expect(server.requestLog, contains('GET /rest/v1/devices'));
    // الخادم يرفض الطلبات بلا ترويسة — وصولنا إلى البيانات يعني أنها وُجدت
    expect((await client.listDevices(session)), isEmpty);
  });

  test('حزمة المفاتيح تُخزَّن على الخادم وتُجلب كما هي', () async {
    final session = await client.signIn(email: 'a@b.com', password: 'pw');
    final keys = Keyring.createAccountKeys(
      password: 'pw',
      recoveryKeyText: Keyring.generateRecoveryKey().$1,
      userId: session.userId,
      iterations: 100,
    );

    await client.upsertKeyring(session: session, keyring: keys.keys.toJson());
    final fetched = await client.fetchKeyring(session);

    expect(fetched, isNotNull);
    expect(fetched!['wrapped_by_password'], keys.keys.wrappedByPassword);
    expect(fetched['key_version'], 1);
  });

  test('التسجيل والإلغاء لجهاز يعملان عبر HTTP', () async {
    final session = await client.signIn(email: 'a@b.com', password: 'pw');
    await client.registerDevice(
      session: session,
      deviceId: 'dev-a',
      deviceName: 'هاتف 1',
      wrappedMasterKey: 'blob-a',
    );
    expect((await client.listDevices(session)), hasLength(1));

    await client.revokeDevice(session: session, deviceId: 'dev-a');
    expect(server.requestLog, contains('PATCH /rest/v1/devices'));
    expect(server.devices.single['revoked'], isTrue);
    expect(await client.fetchDeviceKeyBlob(session: session, deviceId: 'dev-a'), isNull,
        reason: 'الجهاز الملغى لا يستلم مفتاحاً');
  });

  test('جهازان يتبادلان عملية مشفّرة عبر HTTP: المبلغ يصل، والخادم لا يراه', () async {
    final mk = Keyring.newMasterKey();
    const userId = 'seed-user';

    String seal(Map<String, Object?> payload) =>
        Keyring.sealOp(masterKey: mk, userId: userId, payload: payload);
    Map<String, Object?> open(String cipher) =>
        Keyring.openOp(masterKey: mk, userId: userId, sealedBase64: cipher);

    final session = await client.signIn(email: 'a@b.com', password: 'pw');
    final transport = SupabaseSyncTransport(
      client: client,
      session: session,
      seal: seal,
      open: open,
    );

    final a = await device('a');
    final b = await device('b');
    addTearDown(a.close);
    addTearDown(b.close);

    // جهاز أ: إدخال مالي حقيقي + سجل عملية
    final recorder = OpRecorder();
    final dbA = await a.database;
    final row = <String, Object?>{
      'uuid': 'uuid-1111',
      'date': '2026-12-06',
      'amount': 125.5,
      'note': 'راتب',
      'created_at': '2026-12-06T10:00:00.000',
    };
    await dbA.insert('home_income', row);
    await recorder.record(dbA,
        entity: 'home_income',
        entityKey: 'uuid-1111',
        type: OpType.insert,
        after: row);

    final engineA = SyncEngine(service: a, transport: transport);
    final pushed = await engineA.syncNow(userId: userId);
    expect(pushed.ok, isTrue);
    expect(pushed.pushed, 1);

    // الخادم لا يرى النص الصريح إطلاقاً
    final stored = jsonEncode(server.ops);
    expect(stored, isNot(contains('راتب')));
    expect(stored, isNot(contains('home_income')));
    expect(stored, isNot(contains('125.5')));
    expect(server.ops.single['ciphertext'], isA<String>());

    // جهاز ب يستقبل ويفك ويعرض الرصيد
    final engineB = SyncEngine(service: b, transport: transport);
    final pulled = await engineB.syncNow(userId: userId);
    expect(pulled.ok, isTrue);
    expect(pulled.applied, 1);
    expect(await LedgerRepository(b).homeBalance(), 125.5);

    // إعادة المزامنة لا تحتسب مرتين
    await engineB.syncNow(userId: userId);
    expect(await LedgerRepository(b).homeBalance(), 125.5);
  });

  test('انقطاع الشبكة: لا فقدان ولا استثناء خارجي', () async {
    final mk = Keyring.newMasterKey();
    final session = await client.signIn(email: 'a@b.com', password: 'pw');
    final transport = SupabaseSyncTransport(
      client: client,
      session: session,
      seal: (payload) => Keyring.sealOp(masterKey: mk, userId: 'seed-user', payload: payload),
      open: (cipher) => Keyring.openOp(masterKey: mk, userId: 'seed-user', sealedBase64: cipher),
    );

    final a = await device('a');
    addTearDown(a.close);
    final dbA = await a.database;
    final row = <String, Object?>{
      'uuid': 'uuid-2222',
      'date': '2026-12-06',
      'amount': 60.0,
      'created_at': '2026-12-06T10:00:00.000',
    };
    await dbA.insert('home_income', row);
    await OpRecorder().record(dbA,
        entity: 'home_income', entityKey: 'uuid-2222', type: OpType.insert, after: row);

    await server.stop();

    final engine = SyncEngine(service: a, transport: transport);
    final report = await engine.syncNow(userId: 'seed-user');

    expect(report.ok, isFalse);
    expect(report.offline, isTrue);
    expect(await LedgerRepository(a).homeBalance(), 60.0, reason: 'العمل المحلي لم يتأثر');
    expect(await const OpLog().pendingCount(dbA), 1, reason: 'العملية محفوظة للرفع لاحقاً');
  });
}
