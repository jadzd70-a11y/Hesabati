import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/ids.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/sync/e2ee_payload.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// مزامنة مشفّرة طرفياً بين جهازين حقيقيين (قاعدتان) على نقل يلعب دور الخادم.
/// الخادم في هذه الاختبارات يرى ما يراه خادم حقيقي: ميتاداتا + نص مشفّر فقط.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const log = OpLog();
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('hesabati_e2ee_'));
  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<({DatabaseService service, OpRecorder recorder})> device(String name) async {
    final service = DatabaseService(p.join(dir.path, '$name.db'));
    await service.database;
    return (service: service, recorder: OpRecorder());
  }

  Future<Map<String, Object?>> addIncome(
    DatabaseService service,
    OpRecorder recorder,
    double amount, {
    String date = '2026-12-01',
    String? uuid,
  }) async {
    final db = await service.database;
    final uid = uuid ?? uuidV4();
    final row = <String, Object?>{
      'uuid': uid,
      'date': date,
      'amount': amount,
      'note': null,
      'created_at': DateTime.now().toIso8601String(),
    };
    await db.insert('home_income', row);
    await recorder.record(db, entity: 'home_income', entityKey: uid, type: OpType.insert, after: row);
    return row;
  }

  Map<String, Object?> opFrom(
    Map<String, Object?> row, {
    required String hlc,
    required OpType type,
    String deviceId = 'dev-other',
  }) =>
      OpRecord(
        opId: uuidV4(),
        deviceId: deviceId,
        hlc: hlc,
        entity: 'home_income',
        entityKey: row['uuid'] as String,
        type: type,
        payload: row,
        createdAt: DateTime.now().toIso8601String(),
      ).toJson();

  final mkA = Uint8List.fromList(List<int>.generate(32, (i) => i + 7));
  final mkB = Uint8List.fromList(List<int>.generate(32, (i) => i + 77));

  test('1) الخادم لا يستقبل أي مبلغ بنص واضح', () async {
    final a = await device('a');
    addTearDown(a.service.close);
    final transport = InMemorySyncTransport();
    final engine = SyncEngine(service: a.service, transport: transport, masterKey: mkA);

    await addIncome(a.service, a.recorder, 1234.5);
    final report = await engine.syncNow(userId: 'user-1');
    expect(report.pushed, 1);

    final stored = await transport.pull(userId: 'user-1');
    final raw = jsonEncode(stored);
    expect(raw.contains('1234.5'), isFalse, reason: 'لا مبلغ صريح على الخادم');
    expect(raw.contains('home_income'), isTrue, reason: 'الميتاداتا وحدها مرئية');
    expect(raw.contains('e2ee'), isTrue);
  });

  test('2) الجهاز الثاني يستعيد البيانات كاملة (وليس المفتاح فقط)', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.service.close);
    addTearDown(b.service.close);
    final transport = InMemorySyncTransport();
    final ea = SyncEngine(service: a.service, transport: transport, masterKey: mkA);
    final eb = SyncEngine(service: b.service, transport: transport, masterKey: mkA);

    await addIncome(a.service, a.recorder, 120.0);
    await addIncome(a.service, a.recorder, 30.0);
    await ea.syncNow(userId: 'user-1');

    final pull = await eb.syncNow(userId: 'user-1');
    expect(pull.applied, 2);
    expect(await LedgerRepository(b.service).homeBalance(), 150.0);

    final rows = await (await b.service.database).query('home_income');
    expect(rows, hasLength(2));
    expect(rows.map((r) => r['amount']).toSet(), <Object?>{30.0, 120.0});
  });

  test('3) تعديلان متوازيان على سجلين مختلفين يندمجان', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.service.close);
    addTearDown(b.service.close);
    final transport = InMemorySyncTransport();
    final ea = SyncEngine(service: a.service, transport: transport, masterKey: mkA);
    final eb = SyncEngine(service: b.service, transport: transport, masterKey: mkA);

    await addIncome(a.service, a.recorder, 100.0);
    await ea.syncNow(userId: 'user-1');
    await eb.syncNow(userId: 'user-1');

    await addIncome(a.service, a.recorder, 50.0);
    await addIncome(b.service, b.recorder, 25.0);
    await ea.syncNow(userId: 'user-1');
    await eb.syncNow(userId: 'user-1');
    await ea.syncNow(userId: 'user-1');

    expect(await LedgerRepository(a.service).homeBalance(), 175.0);
    expect(await LedgerRepository(b.service).homeBalance(), 175.0);
  });

  test('4) حذف (tombstone) مشفّر يُطبَّق ولا يُحيا', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.service.close);
    addTearDown(b.service.close);
    final transport = InMemorySyncTransport();
    final ea = SyncEngine(service: a.service, transport: transport, masterKey: mkA);
    final eb = SyncEngine(service: b.service, transport: transport, masterKey: mkA);

    final row = await addIncome(a.service, a.recorder, 80.0);
    await ea.syncNow(userId: 'user-1');
    await eb.syncNow(userId: 'user-1');
    expect(await LedgerRepository(b.service).homeBalance(), 80.0);

    // عملية حذف مشفّرة من جهاز آخر، تُخزَّن على الخادم كما هي.
    final codecRow = opFrom(row, hlc: '9999999999998:000000', type: OpType.delete);
    transport.seed('user-1', _seal(codecRow, mkA));
    await eb.syncNow(userId: 'user-1');

    expect(await LedgerRepository(b.service).homeBalance(), 0.0);
    final tomb = await (await b.service.database).query('_ops', where: 'op_type = ?', whereArgs: ['delete']);
    expect(tomb, hasLength(1), reason: 'الأثر باقٍ بعد الحذف');
  });

  test('5) تعارض على السجل نفسه: لا احتساب مزدوج ويُحفظ للمراجعة', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.service.close);
    addTearDown(b.service.close);
    final transport = InMemorySyncTransport();
    final ea = SyncEngine(service: a.service, transport: transport, masterKey: mkA);
    final eb = SyncEngine(service: b.service, transport: transport, masterKey: mkA);

    final row = await addIncome(a.service, a.recorder, 10.0);
    await ea.syncNow(userId: 'user-1');
    await eb.syncNow(userId: 'user-1');

    // تعديلان متزامنان على نفس الصف من الجهازين
    final dbA = await a.service.database;
    final dbB = await b.service.database;
    await dbA.update('home_income', <String, Object?>{'amount': 400.0}, where: 'uuid = ?', whereArgs: [row['uuid']]);
    await a.recorder.record(dbA, entity: 'home_income', entityKey: row['uuid'] as String,
        type: OpType.update, before: row, after: <String, Object?>{...row, 'amount': 400.0});
    await dbB.update('home_income', <String, Object?>{'amount': 7.0}, where: 'uuid = ?', whereArgs: [row['uuid']]);
    await b.recorder.record(dbB, entity: 'home_income', entityKey: row['uuid'] as String,
        type: OpType.update, before: row, after: <String, Object?>{...row, 'amount': 7.0});

    await ea.syncNow(userId: 'user-1');
    final pullB = await eb.syncNow(userId: 'user-1');
    await ea.syncNow(userId: 'user-1');

    expect(pullB.conflicts, greaterThanOrEqualTo(1), reason: 'التعارض يُرصد ولا يُطمس');
    // لا مضاعفة: كل جهاز يحمل مبلغاً واحداً للسجل
    final rowsA = await dbA.query('home_income', where: 'uuid = ?', whereArgs: [row['uuid']]);
    final rowsB = await dbB.query('home_income', where: 'uuid = ?', whereArgs: [row['uuid']]);
    expect(rowsA, hasLength(1));
    expect(rowsB, hasLength(1));
    expect(rowsA.single['amount'], 400.0, reason: 'لا يُطمس التعديل المحلي الأحدث');
  });

  test('6) بلا إنترنت: تُحفظ العمليات مشفّرة وتُرفع عند العودة', () async {
    final a = await device('a');
    addTearDown(a.service.close);
    final transport = InMemorySyncTransport()..online = false;
    final engine = SyncEngine(service: a.service, transport: transport, masterKey: mkA);
    final db = await a.service.database;

    await addIncome(a.service, a.recorder, 75.0);
    final offline = await engine.syncNow(userId: 'user-1');
    expect(offline.ok, isFalse);
    expect(offline.offline, isTrue);
    expect(await log.pendingCount(db), 1);
    expect(await LedgerRepository(a.service).homeBalance(), 75.0);

    transport.online = true;
    final online = await engine.syncNow(userId: 'user-1');
    expect(online.ok, isTrue);
    expect(online.pushed, 1);
    expect(await log.pendingCount(db), 0);
  });

  test('7) حساب آخر لا يستطيع تطبيق بيانات الحساب الأول', () async {
    final a = await device('a');
    final c = await device('c');
    addTearDown(a.service.close);
    addTearDown(c.service.close);
    final transport = InMemorySyncTransport();
    final ea = SyncEngine(service: a.service, transport: transport, masterKey: mkA);

    await addIncome(a.service, a.recorder, 500.0);
    await ea.syncNow(userId: 'user-1');

    // نفس الصفوف تصل إلى حساب آخر (خلل خادم مفترض): لا تُطبَّق ولا تُفكّ.
    final stolen = await transport.pull(userId: 'user-1');
    for (final row in stolen) {
      transport.seed('user-2', row);
    }
    final ec = SyncEngine(service: c.service, transport: transport, masterKey: mkB);
    final report = await ec.syncNow(userId: 'user-2');

    expect(report.applied, 0, reason: 'لا بيانات مستخدم آخر على هذا الجهاز');
    expect(report.skipped, stolen.length, reason: 'تُعدّ متجاهَلة لا مطبَّقة');
    expect(await LedgerRepository(c.service).homeBalance(), 0.0);
  });
}

/// تشفير صف عملية بنفس الطريقة التي يستخدمها المحرّك.
Map<String, Object?> _seal(Map<String, Object?> op, Uint8List mk) =>
    E2eePayload(masterKey: mk).sealOp(op, userId: 'user-1');
