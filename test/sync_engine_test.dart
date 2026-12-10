import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/hlc.dart';
import 'package:hesabati/core/ids.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// مزامنة بين جهازين حقيقيين (قاعدتان منفصلتان) عبر نقل في الذاكرة:
/// بلا إنترنت، منع التكرار، التعارض، الحذف والاسترجاع، وعزل المستخدمين.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const log = OpLog();
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_sync_');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  /// جهاز = قاعدة مستقلة + كاتب سجل بهوية خاصة.
  Future<({DatabaseService service, OpRecorder recorder})> device(
    String name, {
    HlcClock? clock,
  }) async {
    final service = DatabaseService(p.join(dir.path, '$name.db'));
    await service.database;
    final recorder = OpRecorder(clock: clock, deviceId: clock?.deviceId);
    return (service: service, recorder: recorder);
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
    final now = DateTime.now().toIso8601String();
    final row = <String, Object?>{
      'uuid': uid,
      'date': date,
      'amount': amount,
      'note': null,
      'created_at': now,
    };
    await db.insert('home_income', row);
    await recorder.record(
      db,
      entity: 'home_income',
      entityKey: uid,
      type: OpType.insert,
      after: row,
    );
    return row;
  }

  OpRecord opFrom(
    Map<String, Object?> row, {
    required String hlc,
    required OpType type,
    String deviceId = 'dev-other',
    String entity = 'home_income',
  }) =>
      OpRecord(
        opId: uuidV4(),
        deviceId: deviceId,
        hlc: hlc,
        entity: entity,
        entityKey: row['uuid'] as String,
        type: type,
        payload: row,
        createdAt: DateTime.now().toIso8601String(),
      );

  test('مزامنة كاملة بين جهازين: المبلغ يصل مرة واحدة فقط', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.service.close);
    addTearDown(b.service.close);

    final transport = InMemorySyncTransport();
    final engineA = SyncEngine(service: a.service, transport: transport);
    final engineB = SyncEngine(service: b.service, transport: transport);

    await addIncome(a.service, a.recorder, 120.0);

    final push = await engineA.syncNow(userId: 'user-1');
    expect(push.ok, isTrue);
    expect(push.pushed, 1);

    final pull = await engineB.syncNow(userId: 'user-1');
    expect(pull.ok, isTrue);
    expect(pull.applied, 1);
    expect(await LedgerRepository(b.service).homeBalance(), 120.0);

    // إعادة المزامنة لا تحتسب المبلغ مرتين
    final again = await engineB.syncNow(userId: 'user-1');
    expect(again.applied, 0);
    expect(again.skipped, greaterThanOrEqualTo(0));
    expect(await LedgerRepository(b.service).homeBalance(), 120.0);
  });

  test('بلا إنترنت: العملية تُحفظ محلياً وتُرفع عند العودة', () async {
    final a = await device('a');
    addTearDown(a.service.close);

    final transport = InMemorySyncTransport()..online = false;
    final engine = SyncEngine(service: a.service, transport: transport);

    await addIncome(a.service, a.recorder, 75.0);

    final offline = await engine.syncNow(userId: 'user-1');
    expect(offline.ok, isFalse);
    expect(offline.offline, isTrue);

    final db = await a.service.database;
    expect(await log.pendingCount(db), 1, reason: 'العملية يجب أن تبقى في الطابور');
    expect(await LedgerRepository(a.service).homeBalance(), 75.0,
        reason: 'العمل محلياً لا يتوقف على الشبكة');

    transport.online = true;
    final online = await engine.syncNow(userId: 'user-1');
    expect(online.ok, isTrue);
    expect(online.pushed, 1);
    expect(await log.pendingCount(db), 0);
  });

  test('عملية مكررة (نفس op_id) لا تُطبَّق مرتين', () async {
    final a = await device('a');
    addTearDown(a.service.close);
    final db = await a.service.database;

    final transport = InMemorySyncTransport();
    final engine = SyncEngine(service: a.service, transport: transport);

    final row = <String, Object?>{'uuid': uuidV4(), 'date': '2026-12-01', 'amount': 50.0, 'created_at': 'x'};
    final op = opFrom(row, hlc: '0000000000001:000000:dev-other', type: OpType.insert);

    final first = await engine.applyIncoming(db, <OpRecord>[op]);
    final second = await engine.applyIncoming(db, <OpRecord>[op]);

    expect(first.applied, 1);
    expect(second.applied, 0);
    expect(await LedgerRepository(a.service).homeBalance(), 50.0);
  });

  test('تعارض: تعديل محلي أحدث لا يُطمس، والوارد يُركن للمراجعة', () async {
    final a = await device('a');
    addTearDown(a.service.close);
    final db = await a.service.database;

    final engine = SyncEngine(service: a.service, transport: InMemorySyncTransport());
    final row = await addIncome(a.service, a.recorder, 100.0);

    // تعديل محلي غير مرفوع
    final updated = Map<String, Object?>.from(row)..['amount'] = 150.0;
    await db.update('home_income', <String, Object?>{'amount': 150.0},
        where: 'uuid = ?', whereArgs: <Object?>[row['uuid']]);
    await a.recorder.record(db,
        entity: 'home_income',
        entityKey: row['uuid'] as String,
        type: OpType.update,
        before: row,
        after: updated);

    // وارد من جهاز آخر بتوقيت أقدم
    final incoming = opFrom(updated, hlc: '0000000000001:000000:dev-other', type: OpType.update);
    final outcome = await engine.applyIncoming(db, <OpRecord>[incoming]);

    expect(outcome.conflicts, 1);
    expect(outcome.applied, 0);
    expect(await LedgerRepository(a.service).homeBalance(), 150.0,
        reason: 'التعديل المحلي الأحدث لم يُطمس');

    final parked = await db.query('_ops', where: 'state = ?', whereArgs: <Object?>['conflict']);
    expect(parked, hasLength(1), reason: 'الوارد محفوظ للمراجعة لا محذوف');

    final history = await db.query('_history', where: 'change = ?', whereArgs: <Object?>['conflict_parked']);
    expect(history, isNotEmpty);
  });

  test('تعديل أحدث من الجهاز الآخر يُطبَّق (ترتيب حتمي)', () async {
    final a = await device('a');
    addTearDown(a.service.close);
    final db = await a.service.database;

    final engine = SyncEngine(service: a.service, transport: InMemorySyncTransport());
    final row = await addIncome(a.service, a.recorder, 100.0);

    final incoming = Map<String, Object?>.from(row)..['amount'] = 250.0;
    final outcome = await engine.applyIncoming(
      db,
      <OpRecord>[opFrom(incoming, hlc: '9999999999999:000000:dev-other', type: OpType.update)],
    );

    expect(outcome.applied, 1);
    expect(outcome.conflicts, 0);
    expect(await LedgerRepository(a.service).homeBalance(), 250.0);
  });

  test('الحذف ينتشر ويُحفظ كأثر، والاسترجاع يعيد المبلغ', () async {
    final a = await device('a');
    addTearDown(a.service.close);
    final db = await a.service.database;

    final engine = SyncEngine(service: a.service, transport: InMemorySyncTransport());
    final row = await addIncome(a.service, a.recorder, 80.0);
    expect(await LedgerRepository(a.service).homeBalance(), 80.0);

    final deleteOp = opFrom(row, hlc: '9999999999998:000000:dev-other', type: OpType.delete);
    await engine.applyIncoming(db, <OpRecord>[deleteOp]);

    expect(await LedgerRepository(a.service).homeBalance(), 0.0);

    // الأثر باقٍ حتى بعد الحذف
    final tombstone = await db.query('_ops', where: 'op_id = ?', whereArgs: <Object?>[deleteOp.opId]);
    expect(tombstone, hasLength(1), reason: 'الحذف يجب أن يترك أثراً');
    expect(tombstone.single['op_type'], 'delete');

    // استرجاع صريح
    final undelete = opFrom(row, hlc: '9999999999999:000001:dev-other', type: OpType.undelete);
    await engine.applyIncoming(db, <OpRecord>[undelete]);

    expect(await LedgerRepository(a.service).homeBalance(), 80.0);
    final history = await db.query('_history', where: 'change = ?', whereArgs: <Object?>['remote_undelete']);
    expect(history, isNotEmpty);
  });

  test('مرآة shop_to_home الواردة تُتجاهل صراحةً (لا احتساب مزدوج)', () async {
    final a = await device('a');
    addTearDown(a.service.close);
    final db = await a.service.database;

    final engine = SyncEngine(service: a.service, transport: InMemorySyncTransport());
    final mirror = <String, Object?>{
      'uuid': uuidV4(),
      'kind': 'shop_to_home',
      'date': '2026-12-01',
      'amount': 500.0,
      'created_at': 'x',
    };
    final op = opFrom(mirror,
        hlc: '9999999999999:000000:dev-other', type: OpType.insert, entity: 'transfers');

    final outcome = await engine.applyIncoming(db, <OpRecord>[op]);

    expect(outcome.applied, 0);
    expect(outcome.skipped, 1);
    expect(await LedgerRepository(a.service).homeBalance(), 0.0);

    final rows = await db.query('transfers');
    expect(rows, isEmpty, reason: 'المرآة تُشتق محلياً ولا تُستورد');
  });

  test('كاتب السجل لا يسجّل مرآة shop_to_home كعملية مستقلة', () async {
    final a = await device('a');
    addTearDown(a.service.close);
    final db = await a.service.database;

    final recorded = await a.recorder.record(
      db,
      entity: 'transfers',
      entityKey: uuidV4(),
      type: OpType.insert,
      after: <String, Object?>{'kind': 'shop_to_home', 'amount': 10.0},
    );

    expect(recorded, isNull);
    expect(await log.pendingCount(db), 0);
  });

  test('عزل المستخدمين: عمليات مستخدم لا تظهر لمستخدم آخر', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.service.close);
    addTearDown(b.service.close);

    final transport = InMemorySyncTransport();
    final engineA = SyncEngine(service: a.service, transport: transport);
    final engineB = SyncEngine(service: b.service, transport: transport);

    await addIncome(a.service, a.recorder, 300.0);
    await engineA.syncNow(userId: 'user-1');

    // مستخدم آخر لا يرى شيئاً
    final other = await engineB.syncNow(userId: 'user-2');
    expect(other.applied, 0);
    expect(await LedgerRepository(b.service).homeBalance(), 0.0);

    // وصاحب البيانات يراها
    await engineB.syncNow(userId: 'user-1');
    expect(await LedgerRepository(b.service).homeBalance(), 300.0);
  });

  test('جداول مالية محمية: كيان غير معروف لا يُكتب', () async {
    final a = await device('a');
    addTearDown(a.service.close);
    final db = await a.service.database;

    final engine = SyncEngine(service: a.service, transport: InMemorySyncTransport());
    final bogus = OpRecord(
      opId: uuidV4(),
      deviceId: 'dev-x',
      hlc: '9999999999999:000000:dev-x',
      entity: 'sqlite_master',
      entityKey: 'x',
      type: OpType.insert,
      payload: <String, Object?>{'x': 1},
      createdAt: 'x',
    );

    final outcome = await engine.applyIncoming(db, <OpRecord>[bogus]);
    expect(outcome.applied, 0);
    expect(outcome.skipped, 1);
  });
}
