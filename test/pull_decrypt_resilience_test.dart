import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/ids.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// P1: سحب فيه عملية واحدة لا تُفتح لا يُسقط الجولة كلها، ولا يُتجاوزها المؤشّر.
///
/// هنا النقل حقيقي (`SupabaseSyncTransport`) فوق خادم وهمي يقلّد PostgREST،
/// فالمسار المُختبر هو مسار الإنتاج نفسه: `open(ciphertext)` لكل صف.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;
  late SupabaseRestClient client;
  late SupabaseSession session;

  final masterKey = Uint8List.fromList(List<int>.generate(32, (i) => (i * 7 + 11) % 256));
  final wrongKey = Uint8List.fromList(List<int>.generate(32, (i) => (i * 13 + 5) % 256));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_pull_');
    server = FakeSupabase();
    await server.start();
    client = SupabaseRestClient(config: SupabaseConfig(url: server.url, anonKey: 'anon-key'));
    session = await client.signIn(email: 'a@b.com', password: 'pw');
  });

  tearDown(() async {
    await server.stop();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  SupabaseSyncTransport transportWith(Uint8List key) => SupabaseSyncTransport(
        client: client,
        session: session,
        seal: (payload) => Keyring.sealOp(
          masterKey: key,
          userId: session.userId,
          payload: payload,
        ),
        open: (cipher) => Keyring.openOp(
          masterKey: key,
          userId: session.userId,
          sealedBase64: cipher,
        ),
      );

  Future<DatabaseService> openDevice(String name) async {
    final service = DatabaseService(p.join(dir.path, '$name.db'));
    await service.database;
    return service;
  }

  /// يزرع على الخادم عملية سليمة وأخرى مشوّشة (hlc أعلى).
  Future<({String goodHlc, String badHlc})> seedOps() async {
    final goodHlc = '1700000000000:000000:dev-a';
    final badHlc = '1700000000001:000000:dev-a';
    final uid = uuidV4();
    final payload = <String, Object?>{
      'op_id': uuidV4(),
      'device_id': 'dev-a',
      'hlc': goodHlc,
      'entity': 'home_income',
      'entity_key': uid,
      'op_type': 'insert',
      'op_group': null,
      'payload': <String, Object?>{
        'uuid': uid,
        'date': '2026-12-01',
        'amount': 42.0,
        'note': null,
        'created_at': '2026-12-01T00:00:00.000',
      },
      'created_at': '2026-12-01T00:00:00.000',
    };

    await client.pushOps(session: session, rows: <Map<String, Object?>>[
      <String, Object?>{
        'op_id': payload['op_id'],
        'device_id': 'dev-a',
        'hlc': goodHlc,
        'ciphertext': Keyring.sealOp(
          masterKey: masterKey,
          userId: session.userId,
          payload: payload,
        ),
        'created_at': '2026-12-01T00:00:00.000',
      },
      // blob صالح كـbase64 لكنه ليس غلافاً حقيقياً: يفشل في غير-AEAD أيضاً.
      <String, Object?>{
        'op_id': uuidV4(),
        'device_id': 'dev-a',
        'hlc': badHlc,
        'ciphertext': base64Encode(List<int>.generate(64, (i) => i)),
        'created_at': '2026-12-01T00:00:01.000',
      },
    ]);
    return (goodHlc: goodHlc, badHlc: badHlc);
  }

  test('1) pull لا يرمي: الصفّ المشوّش يُعاد محجوباً والباقي يُقرأ', () async {
    final hlcs = await seedOps();

    final result = await transportWith(masterKey).pull(userId: session.userId);

    expect(result.rows, hasLength(1), reason: 'العملية السليمة فقط');
    expect(result.unreadableHlcs, <String>[hlcs.badHlc]);
    expect(result.hasUnreadable, isTrue);
  });

  test('2) مفتاح خاطئ: كل الصفوف محجوبة بلا استثناء وبلا فقدان', () async {
    final hlcs = await seedOps();

    final result = await transportWith(wrongKey).pull(userId: session.userId);

    expect(result.rows, isEmpty);
    expect(result.unreadableHlcs.toSet(), <String>{hlcs.goodHlc, hlcs.badHlc});
  });

  test('3) الجولة كاملة: تُطبَّق السليمة، والموشّر يتوقّف قبل المشوّشة', () async {
    final hlcs = await seedOps();
    final device = await openDevice('b');
    addTearDown(device.close);

    final engine = SyncEngine(service: device, transport: transportWith(masterKey));
    final report = await engine.syncNow(userId: session.userId);

    expect(report.ok, isTrue, reason: 'الجولة لا تُسقَط بسبب صف واحد');
    expect(report.applied, 1);
    expect(report.unreadable, 1);

    final db = await device.database;
    expect(await const OpLog().getState(db, OpLog.lastPulledKey), hlcs.goodHlc,
        reason: 'لم يتجاوز المشوّشة');
    expect(await LedgerRepository(device).homeBalance(), 42.0);

    // جولة ثانية: لا تكرار ولا تقدّم فوق المحجوب.
    final again = await engine.syncNow(userId: session.userId);
    expect(again.applied, 0);
    expect(again.unreadable, 1);
    expect(await LedgerRepository(device).homeBalance(), 42.0);
    expect(await db.query('home_income'), hasLength(1));
  });

  test('4) بعد إصلاح الصف المشوّش تُطبَّق العملية الناقصة وحدها', () async {
    final hlcs = await seedOps();
    final device = await openDevice('c');
    addTearDown(device.close);

    final engine = SyncEngine(service: device, transport: transportWith(masterKey));
    await engine.syncNow(userId: session.userId);

    // "إصلاح الخادم": إعادة كتابة الصف المشوّش بغلاف سليم.
    final uid = uuidV4();
    final repaired = <String, Object?>{
      'op_id': uuidV4(),
      'device_id': 'dev-a',
      'hlc': hlcs.badHlc,
      'entity': 'home_expenses',
      'entity_key': uid,
      'op_type': 'insert',
      'op_group': null,
      'payload': <String, Object?>{
        'uuid': uid,
        'date': '2026-12-02',
        'amount': 8.0,
        'note': null,
        'created_at': '2026-12-02T00:00:00.000',
      },
      'created_at': '2026-12-02T00:00:00.000',
    };
    server.ops.clear();
    await client.pushOps(session: session, rows: <Map<String, Object?>>[
      <String, Object?>{
        'op_id': repaired['op_id'],
        'device_id': 'dev-a',
        'hlc': hlcs.badHlc,
        'ciphertext': Keyring.sealOp(
          masterKey: masterKey,
          userId: session.userId,
          payload: repaired,
        ),
        'created_at': '2026-12-02T00:00:00.000',
      },
    ]);

    final report = await engine.syncNow(userId: session.userId);
    expect(report.applied, 1);
    expect(report.unreadable, 0);

    final db = await device.database;
    expect(await const OpLog().getState(db, OpLog.lastPulledKey), hlcs.badHlc);
    expect(jsonEncode(await db.query('home_expenses')), contains('8.0'));
  });
}
