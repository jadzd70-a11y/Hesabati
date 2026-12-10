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

import 'support/fake_supabase.dart';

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
