import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/activity_repository.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// سجل التعديلات والتعارضات: كل تغيير مالي يُعرض، ولا يُحذف شيء بصمت.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;
  const repo = ActivityRepository();

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_activity_');
    service = DatabaseService(p.join(dir.path, 'a.db'));
    await service.database;
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('كل عملية مسجّلة تظهر في السجل بوصف عربي ووقت', () async {
    final db = await service.database;
    await OpRecorder().record(
      db,
      entity: 'shop_expenses',
      entityKey: 'exp-1',
      type: OpType.insert,
      after: <String, Object?>{'uuid': 'exp-1', 'amount': 20.0},
    );

    final entries = await repo.recent(db);
    expect(entries, isNotEmpty);
    expect(entries.first.entity, 'shop_expenses');
    expect(entries.first.label, contains('مصروف المحل'));
    expect(entries.first.needsAttention, isFalse);
  });

  test('العملية الموقوفة كتعارض تُعرض منفصلة ولا تُحذف', () async {
    final db = await service.database;
    final op = await OpRecorder().record(
      db,
      entity: 'home_income',
      entityKey: 'inc-9',
      type: OpType.update,
      after: <String, Object?>{'uuid': 'inc-9', 'amount': 5.0},
    );
    expect(op, isNotNull);
    await db.update(
      '_ops',
      <String, Object?>{'state': OpState.conflict.name},
      where: 'op_id = ?',
      whereArgs: <Object?>[op!.opId],
    );

    final conflicts = await repo.conflicts(db);
    expect(conflicts.length, 1);
    expect(conflicts.first.opId, op.opId);
    expect(conflicts.first.entity, 'home_income');

    final summary = await repo.summary(db);
    expect(summary.conflicts, 1);
    // العملية ما زالت في الجدول — لم تُحذف.
    final still = await db.query('_ops', where: 'op_id = ?', whereArgs: <Object?>[op.opId]);
    expect(still.length, 1);
  });
}
