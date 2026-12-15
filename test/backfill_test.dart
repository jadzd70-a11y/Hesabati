import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/backfill.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// P7: التعبئة الأولى (Backfill v1) — الصفوف القديمة التي أُنشئت قبل وجود
/// نظام العمليات تصبح عمليات قابلة للرفع، بمعرّفات حتمية وبلا أي تكرار.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_backfill_');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<DatabaseService> newService(String name) async {
    final service = DatabaseService(p.join(dir.path, '$name.db'));
    await service.database;
    return service;
  }

  /// بيانات "قديمة": صفوف موجودة بلا أي سجل عمليات.
  Future<void> seedLegacyRows(DatabaseService service) async {
    final db = await service.database;
    await db.insert('shop_expenses', <String, Object?>{
      'uuid': null,
      'date': '2026-12-01',
      'amount': 25.0,
      'note': 'خضر',
      'created_at': '2026-12-01T10:00:00.000Z',
    });
    await db.insert('shop_goods', <String, Object?>{
      'uuid': 'g-1',
      'date': '2026-12-01',
      'amount': 40.0,
      'note': 'سلع',
      'created_at': '2026-12-01T11:00:00.000Z',
    });
    await db.insert('openings', <String, Object?>{
      'box': 'shop',
      'amount': 100.0,
    });
    await db.insert('meta', <String, Object?>{
      'key': 'opening_start_date',
      'value': '2026-01-01',
    });
    await db.insert('shop_days', <String, Object?>{
      'date': '2026-12-01',
      'lacis': 500.0,
      'worker': 20.0,
      'daily_profit': 80.0,
      'created_at': '2026-12-01T09:00:00.000Z',
      'updated_at': '2026-12-01T09:00:00.000Z',
    });
    await db.insert('audit_log', <String, Object?>{
      'uuid': null,
      'entity': 'shop_days',
      'action': 'create',
      'details': 'date=2026-12-01',
      'created_at': '2026-12-01T09:00:00.000Z',
    });
  }

  test('تُنشئ عملية لكل صف قديم مرة واحدة، وتُسجَّل الحالة', () async {
    final service = await newService('a');
    final db = await service.database;
    await seedLegacyRows(service);

    final written = await const LedgerBackfill().run(db);
    expect(written, 6,
        reason: 'مصروف + سلعة + رصيد افتتاحي + تاريخ بداية + يوم محل + حدث');

    final ops = await db.query('_ops');
    expect(ops, hasLength(6));
    expect(
      ops.map((o) => o['entity']).toSet(),
      <String>{
        'shop_expenses',
        'shop_goods',
        'openings',
        'meta',
        'shop_days',
        'audit_log',
      },
    );
    // كلها insert وبمعرّفات backfill حتمية.
    for (final op in ops) {
      expect(op['op_type'], 'insert');
      expect((op['op_id'] as String).startsWith('bf1-'), isTrue);
    }

    // uuid الناقص عُبِّئ ولا يزال الصف نفسه.
    final expense = (await db.query('shop_expenses')).single;
    expect(expense['uuid'], isNotNull);
    expect((expense['uuid'] as String).isNotEmpty, isTrue);
    expect(expense['amount'], 25.0);

    await service.close();
  });

  test('التعبئة لا تُشغَّل تلقائياً قبل موافقة صريحة', () {
    expect(
      LedgerBackfill.autoEnabled,
      isFalse,
      reason: 'رفع بيانات الحساب الحقيقي يجب أن يبقى بموافقة صريحة '
          '(--dart-define=HESABATI_BACKFILL=true عند البناء)',
    );
  });

  test('الخطة (قراءة فقط) تُظهر ما سيُرفع قبل أي كتابة', () async {
    final service = await newService('plan');
    final db = await service.database;
    await seedLegacyRows(service);

    final plan = await const LedgerBackfill().plan(db);
    expect(plan, <String, int>{
      'shop_expenses': 1,
      'shop_goods': 1,
      'openings': 1,
      'meta': 1,
      'shop_days': 1,
      'audit_log': 1,
    });
    // الخطة لا تكتب شيئاً: لا عمليات ولا تعبئة نُفِّذت.
    expect(await db.query('_ops'), isEmpty);
    expect(await const LedgerBackfill().plan(db), plan,
        reason: 'الخطة يجب أن تكون ثابتة قبل التنفيذ');

    // بعد التنفيذ لا يبقى شيء للرفع.
    await const LedgerBackfill().run(db);
    expect(await const LedgerBackfill().plan(db), isEmpty);

    await service.close();
  });

  test('إعادة التشغيل لا تُضاعف شيئاً (مفتاح الحالة + فحص السجلات)', () async {
    final service = await newService('b');
    final db = await service.database;
    await seedLegacyRows(service);

    expect(await const LedgerBackfill().run(db), 6);
    final afterFirst = (await db.query('_ops')).length;

    expect(await const LedgerBackfill().run(db), 0,
        reason: 'التعبئة لا تُعاد مرة ثانية');
    expect((await db.query('_ops')).length, afterFirst);

    // حتى لو مُسح مفتاح الحالة (ترحيل يدوي/خطأ)، لا تتكرر العمليات.
    await db.update('_sync_state', <String, Object?>{'value': ''},
        where: 'key = ?', whereArgs: <Object?>[LedgerBackfill.stateKey]);
    expect(await const LedgerBackfill().run(db), 0);
    expect((await db.query('_ops')).length, afterFirst,
        reason: 'فحص (entity, entity_key) يجب أن يمنع أي مضاعفة');

    await service.close();
  });

  test('الحتمية: قاعدتان بنفس البيانات تُنتجان نفس معرّفات العمليات', () async {
    final a = await newService('c');
    final b = await newService('d');
    await seedLegacyRows(a);
    await seedLegacyRows(b);

    await const LedgerBackfill().run(await a.database);
    await const LedgerBackfill().run(await b.database);

    final dbA = await a.database;
    final dbB = await b.database;
    final opsA = await dbA.query('_ops', columns: <String>['op_id']);
    final opsB = await dbB.query('_ops', columns: <String>['op_id']);
    final setA = opsA.map((r) => r['op_id'] as String).toSet();
    final setB = opsB.map((r) => r['op_id'] as String).toSet();

    expect(setA, hasLength(6));
    expect(setB, equals(setA),
        reason: 'نفس الصف على جهازين يجب أن يُنتج نفس op_id (لا ازدواج على الخادم)');

    await a.close();
    await b.close();
  });
}
