import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// P6: سجل النشاط (`audit_log`) يحمل `uuid` ثابتاً ويُسجَّل كعملية مزامنة،
/// كي ينجو من إعادة التثبيت والاسترجاع على جهاز آخر. الأحداث المحلية البحتة
/// (نسخ احتياطي/استرجاع) لا تُرفع.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_audit_ops_');
    service = DatabaseService(p.join(dir.path, 'audit.db'));
    await service.database;
    // التطبيق يفعّله عند الربط بالسحابة (SyncCoordinator).
    service.syncAudit = true;
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('كل حدث تدقيق يُسجَّل بعملية مزامنة تحمل uuid الصف نفسه', () async {
    final db = await service.database;
    await service.audit(db, 'shop_days', 'create', 'date=2026-12-01');

    final auditRows = await db.query('audit_log');
    expect(auditRows, hasLength(1));
    final uid = auditRows.single['uuid'] as String?;
    expect(uid, isNotNull);
    expect(uid!.isNotEmpty, isTrue, reason: 'بلا uuid لا يمكن تطبيق الحدث مرة واحدة فقط');

    final ops = await db.query('_ops', where: "entity = 'audit_log'");
    expect(ops, hasLength(1));
    expect(ops.single['entity_key'], uid);
    final payload =
        (jsonDecode(ops.single['payload'] as String) as Map).cast<String, Object?>();
    expect(payload['entity'], 'shop_days');
    expect(payload['action'], 'create');
    expect(payload['uuid'], uid);
  });

  test('syncOp: false لا يُنتج عملية مزامنة (أحداث محلية بحتة)', () async {
    final db = await service.database;
    await service.audit(db, 'meta', 'restore', 'json restore', syncOp: false);

    expect(await db.query('audit_log'), hasLength(1));
    expect(await db.query('_ops', where: "entity = 'audit_log'"), isEmpty,
        reason: 'أحداث الاسترجاع المحلية يجب ألا تنتقل إلى أجهزة أخرى');
  });

  test('كل كتابة مالية تُنتج حدث تدقيق قابلاً للمزامنة تلقائياً', () async {
    final db = await service.database;
    // كتابة مباشرة تحاكي أي مستودع يستدعي audit داخل معاملته.
    await db.transaction((txn) async {
      await txn.insert('meta', <String, Object?>{
        'key': 'opening_start_date',
        'value': '2026-01-01',
      });
      await service.audit(txn, 'meta', 'set', 'opening_start_date=2026-01-01');
    });

    final ops = await db.query('_ops', where: "entity = 'audit_log'");
    expect(ops, hasLength(1));
    expect(
      (jsonDecode(ops.single['payload'] as String) as Map)['details'],
      'opening_start_date=2026-01-01',
    );
  });
}
