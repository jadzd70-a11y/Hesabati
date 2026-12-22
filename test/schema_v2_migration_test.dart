import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/ids.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/reports_repository.dart';
import 'package:hesabati/data/schema_v1.dart';
import 'package:hesabati/data/schema_v2.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// اختبارات ترقية المخطط v1 → v2:
/// قاعدة "قديمة" حقيقية تُبنى بنفس نصّ v1 المجمّد، ثم تُفتح بالكود الحالي.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late String dbPath;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_v2_');
    dbPath = p.join(dir.path, 'ledger.db');
  });

  tearDown(() async {
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  });

  /// يبني قاعدة v1 كما كانت تماماً: نفس تعليمات الإنشاء ونفس رقم الإصدار.
  Future<void> createV1Database({required Future<void> Function(Database db) seed}) async {
    final db = await databaseFactory.openDatabase(dbPath);
    for (final sql in schemaV1Statements) {
      await db.execute(sql);
    }
    await seed(db);
    await db.execute('PRAGMA user_version = 1');
    await db.close();
  }

  Future<void> seedRichLedger(Database db) async {
    const now = '2026-12-01T09:00:00.000';
    await db.insert('openings', <String, Object?>{'box': 'shop', 'amount': 1000.0});
    await db.insert('openings', <String, Object?>{'box': 'home', 'amount': 500.0});
    await db.insert('openings', <String, Object?>{'box': 'bank', 'amount': 2000.0});
    await db.insert('openings', <String, Object?>{'box': 'savings', 'amount': 300.0});

    for (final day in <List<Object?>>[
      <Object?>['2026-12-01', 900.0, 100.0, 150.0],
      <Object?>['2026-12-02', 950.0, 100.0, 180.5],
      <Object?>['2026-12-03', 880.0, 120.0, -40.25],
    ]) {
      await db.insert('shop_days', <String, Object?>{
        'date': day[0],
        'lacis': day[1],
        'worker': day[2],
        'daily_profit': day[3],
        'created_at': now,
        'updated_at': now,
      });
    }

    for (final t in <String>['shop_expenses', 'shop_goods', 'home_income', 'home_expenses', 'home_purchases', 'home_goods']) {
      await db.insert(t, <String, Object?>{'date': '2026-12-01', 'amount': 25.5, 'note': 'a', 'created_at': now});
      await db.insert(t, <String, Object?>{'date': '2026-12-02', 'amount': 10.0, 'note': null, 'created_at': now});
    }

    for (final tr in <List<Object?>>[
      <Object?>['shop_to_home', '2026-12-01', 150.0],
      <Object?>['shop_to_home', '2026-12-02', 180.5],
      <Object?>['shop_to_home', '2026-12-03', -40.25],
      <Object?>['bank_to_home', '2026-12-01', 200.0],
      <Object?>['home_to_bank', '2026-12-02', 75.0],
      <Object?>['home_to_savings', '2026-12-02', 50.0],
      <Object?>['savings_to_home', '2026-12-03', 30.0],
      <Object?>['bank_to_goods', '2026-12-03', 120.0],
      <Object?>['pending_salary', '2026-12-03', 400.0],
    ]) {
      await db.insert('transfers', <String, Object?>{
        'kind': tr[0],
        'date': tr[1],
        'amount': tr[2],
        'note': null,
        'created_at': now,
      });
    }

    await db.insert('meta', <String, Object?>{'key': 'schema_marker', 'value': 'seeded'});
    await db.insert('audit_log', <String, Object?>{
      'entity': 'transfers',
      'action': 'insert',
      'details': 'seed',
      'created_at': now,
    });
  }

  /// كل صفوف كل جدول مالي — للمقارنة قبل الترقية وبعدها.
  Future<Map<String, List<Map<String, Object?>>>> snapshot(DatabaseExecutor db) async {
    final out = <String, List<Map<String, Object?>>>{};
    for (final table in DatabaseService.ledgerTables) {
      final rows = await db.rawQuery('SELECT * FROM $table ORDER BY rowid');
      out[table] = rows.map((r) => Map<String, Object?>.from(r)..remove('uuid')).toList();
    }
    return out;
  }

  Future<int> userVersion(Database db) async {
    final rows = await db.rawQuery('PRAGMA user_version');
    return (rows.first.values.first as num).toInt();
  }

  Future<Set<String>> tableNames(Database db) async {
    final rows = await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'");
    return rows.map((r) => r['name'] as String).toSet();
  }

  Future<Set<String>> columnNames(Database db, String table) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.map((r) => r['name'] as String).toSet();
  }

  test('قاعدة v1 تُفتح وتُرقّى: كل صف في كل جدول مالي كما هو حرفياً', () async {
    await createV1Database(seed: seedRichLedger);

    final before = await _readSnapshot(dbPath);

    final service = DatabaseService(dbPath);
    addTearDown(service.close);
    final db = await service.database;

    expect(await userVersion(db), 2);

    final after = await snapshot(db);
    for (final table in DatabaseService.ledgerTables) {
      expect(after[table]!.length, before[table]!.length, reason: 'عدد صفوف $table تغيّر');
      expect(after[table], before[table], reason: 'بيانات $table تغيّرت بعد الترقية');
    }

    final operations =
        await ReportsRepository(service).operationsInPeriod('2026-12-01', '2026-12-03');
    expect(operations, isNotEmpty, reason: 'تقرير العمليات لم يعد يقرأ البيانات القديمة');
  });

  test('الرصيد والتقارير متطابقة على قاعدة صغيرة محسوبة يدوياً', () async {
    await createV1Database(seed: (db) async {
      const now = '2026-12-01T09:00:00.000';
      await db.insert('openings', <String, Object?>{'box': 'home', 'amount': 500.0});
      await db.insert('home_income', <String, Object?>{'date': '2026-12-01', 'amount': 300.0, 'created_at': now});
      await db.insert('home_expenses', <String, Object?>{'date': '2026-12-02', 'amount': 120.0, 'created_at': now});
    });

    final service = DatabaseService(dbPath);
    addTearDown(service.close);
    await service.database;

    // 500 + 300 − 120 = 680 — لا صفوف محل ولا تحويلات
    expect(await LedgerRepository(service).homeBalance(), 680.0);
    expect(await LedgerRepository(service).bankBalance(), 0.0);
    expect(await LedgerRepository(service).savingsBalance(), 0.0);
  });

  test('الجداول والأعمدة الجديدة موجودة، وكل صف قديم له uuid فريد', () async {
    await createV1Database(seed: seedRichLedger);

    final service = DatabaseService(dbPath);
    addTearDown(service.close);
    final db = await service.database;

    final names = await tableNames(db);
    for (final t in SchemaV2.syncTables) {
      expect(names, contains(t), reason: 'جدول المزامنة $t غير موجود');
    }
    // لم يُحذف أي جدول قديم
    for (final t in DatabaseService.ledgerTables) {
      expect(names, contains(t));
    }

    for (final table in SchemaV2.uuidTables) {
      expect(await columnNames(db, table), contains('uuid'), reason: '$table بلا uuid');
      final rows = await db.query(table, columns: <String>['uuid']);
      final uuids = rows.map((r) => r['uuid']).toList();
      expect(uuids.every((u) => u is String && uuidV4Pattern.hasMatch(u)), isTrue,
          reason: '$table فيه uuid غير صالح أو فارغ');
      expect(uuids.toSet().length, uuids.length, reason: '$table فيه uuid مكرر');
    }

    // الجداول ذات المفتاح الطبيعي لم تُمسّ بأعمدة زائدة
    for (final table in <String>['shop_days', 'openings', 'meta']) {
      expect(await columnNames(db, table), isNot(contains('uuid')));
    }
  });

  test('إعادة تشغيل الترقية مرتين لا تغيّر أي شيء (نفس المعرّفات ونفس البيانات)', () async {
    await createV1Database(seed: seedRichLedger);

    final service = DatabaseService(dbPath);
    addTearDown(service.close);
    final db = await service.database;

    final first = await snapshot(db);
    final firstUuids = <String, List<Object?>>{
      for (final t in SchemaV2.uuidTables)
        t: (await db.query(t, columns: <String>['uuid'], orderBy: 'id ASC')).map((r) => r['uuid']).toList(),
    };

    await SchemaV2.migrate(db);
    await SchemaV2.migrate(db);

    final second = await snapshot(db);
    for (final t in DatabaseService.ledgerTables) {
      expect(second[t], first[t], reason: '$t تغيّر عند إعادة الترقية');
    }
    for (final t in SchemaV2.uuidTables) {
      final now = (await db.query(t, columns: <String>['uuid'], orderBy: 'id ASC')).map((r) => r['uuid']).toList();
      expect(now, firstUuids[t], reason: 'uuid في $t تغيّر عند إعادة الترقية');
    }
    expect(await userVersion(db), 2);
  });

  test('فشل في منتصف الترقية يتراجع كاملاً: لا جداول، لا أعمدة، لا بيانات مفقودة', () async {
    await createV1Database(seed: seedRichLedger);
    final before = await _readSnapshot(dbPath);

    // نفس مسار sqflite الحقيقي: onUpgrade داخل معاملة.
    await expectLater(
      databaseFactory.openDatabase(
        dbPath,
        options: OpenDatabaseOptions(
          version: 2,
          onUpgrade: (db, from, to) async {
            final steps = SchemaV2.steps();
            await steps[0](db); // _ops
            await steps[1](db); // _history
            throw StateError('فشل مُصطنع في منتصف الترقية');
          },
        ),
      ),
      throwsA(anything),
    );

    final db = await databaseFactory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    addTearDown(db.close);

    expect(await userVersion(db), 1, reason: 'الإصدار تقدم رغم فشل الترقية');
    final names = await tableNames(db);
    expect(names, isNot(contains('_ops')), reason: 'جدول أُنشئ ولم يتراجع');
    expect(names, isNot(contains('_history')));
    expect(await columnNames(db, 'transfers'), isNot(contains('uuid')));

    final after = await snapshot(db);
    for (final t in DatabaseService.ledgerTables) {
      expect(after[t], before[t], reason: '$t فقد صفوفاً بعد تراجع الترقية');
    }
  });

  test('قاعدة جديدة تماماً تُنشأ على v2 مباشرة بكل الجداول', () async {
    final service = DatabaseService(dbPath);
    addTearDown(service.close);
    final db = await service.database;

    expect(await userVersion(db), 2);
    final names = await tableNames(db);
    for (final t in <String>[...DatabaseService.ledgerTables, ...SchemaV2.syncTables]) {
      expect(names, contains(t));
    }
  });

  test('ملف مُرقّى يبقى صالحاً لمسار الاسترجاع (validateSqliteFile)', () async {
    await createV1Database(seed: seedRichLedger);
    final service = DatabaseService(dbPath);
    addTearDown(service.close);
    await service.database;
    await service.close();

    await DatabaseService.validateSqliteFile(dbPath, requireLedgerTables: true);
  });
}

/// يقرأ كل الصفوف من ملف قاعدة مغلق (قبل الترقية) ثم يغلق الملف.
Future<Map<String, List<Map<String, Object?>>>> _readSnapshot(String path) async {
  final db = await databaseFactory.openDatabase(path, options: OpenDatabaseOptions(singleInstance: false));
  try {
    final out = <String, List<Map<String, Object?>>>{};
    for (final table in DatabaseService.ledgerTables) {
      final rows = await db.rawQuery('SELECT * FROM $table ORDER BY rowid');
      out[table] = rows.map((r) => Map<String, Object?>.from(r)..remove('uuid')).toList();
    }
    return out;
  } finally {
    await db.close();
  }
}
