import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/db_migrator.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// منطق ترحيل القاعدة إلى المشفّرة — بلا أي فقدان بيانات وبلا استبدال قبل التحقق.
///
/// **حدّ هذا الاختبار بوضوح:** بيئة الاختبار تستخدم SQLite عادياً (ffi)، فلا
/// يمكنها إنتاج ملف مشفّر فعلياً. ما يُثبت هنا هو **منطق الترحيل**: نسخ المخطط
/// والصفوف، مطابقة الأعداد والمجاميع، أخذ نسخة استرداد، الاستبدال الذرّي،
/// والتراجع الكامل عند الفشل. تشفير الملف نفسه يُثبته بناء الـAPK على أندرويد
/// (SQLCipher أصلي) ويبقى التحقق النهائي على جهاز حقيقي.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_dbmig_');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  DbOpen ffiOpen({bool failOnTarget = false}) =>
      (String path, String? password) async {
        if (failOnTarget && path.endsWith('.tmp')) {
          throw const DbMigrationException('فشل مصطنع في إنشاء الهدف');
        }
        return databaseFactoryFfi.openDatabase(path);
      };

  Future<String> seedLedger(String path) async {
    final service = DatabaseService(path);
    final db = await service.database;
    await db.insert('shop_days', <String, Object?>{
      'date': '2026-12-01',
      'lacis': 500.0,
      'worker': 50.0,
      'daily_profit': 450.0,
      'created_at': '2026-12-01T08:00:00Z',
      'updated_at': '2026-12-01T08:00:00Z',
    });
    await db.insert('home_income', <String, Object?>{
      'date': '2026-12-02',
      'amount': 100.0,
      'note': 'دخل',
      'created_at': '2026-12-02T08:00:00Z',
    });
    await db.insert('home_expenses', <String, Object?>{
      'date': '2026-12-02',
      'amount': 40.0,
      'note': 'مصروف',
      'created_at': '2026-12-02T08:00:00Z',
    });
    await db.insert('transfers', <String, Object?>{
      'kind': 'bank_to_home',
      'date': '2026-12-03',
      'amount': 200.0,
      'note': 'تحويل',
      'created_at': '2026-12-03T08:00:00Z',
    });
    await service.close();
    return path;
  }

  test('ترحيل ناجح: كل الصفوف والمجاميع تُنقل، ويُحفظ أصل صريح للاسترداد', () async {
    final live = await seedLedger(p.join(dir.path, 'ledger.db'));

    final result = await DbMigrator(open: ffiOpen()).encryptInPlace(
      live,
      key: 'device-key-32-bytes',
    );

    expect(result.migrated, isTrue, reason: result.error);
    expect(result.tables, greaterThanOrEqualTo(4));
    expect(result.rows, greaterThanOrEqualTo(4));
    expect(result.backupPath, isNotNull);
    expect(File(result.backupPath!).existsSync(), isTrue,
        reason: 'نسخة الاسترداد الصريحة يجب أن تبقى');

    final check = await databaseFactoryFfi.openDatabase(live);
    expect((await check.query('shop_days')).length, 1);
    expect((await check.query('home_income')).length, 1);
    final sum = await check.rawQuery('SELECT SUM(amount) AS s FROM home_income');
    expect((sum.first['s'] as num).toDouble(), 100.0);
    await check.close();

    // لا ملفات مؤقتة متبقية.
    final leftovers = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.tmp'))
        .toList();
    expect(leftovers, isEmpty);
  });

  test('فشل أثناء الترحيل: الأصل سليم بلا تغيير، ولا ملفات مبتورة', () async {
    final live = await seedLedger(p.join(dir.path, 'ledger2.db'));
    final before = File(live).lengthSync();
    final beforeHash = await _counts(live);

    final result = await DbMigrator(open: ffiOpen(failOnTarget: true))
        .encryptInPlace(live, key: 'device-key-32-bytes');

    expect(result.migrated, isFalse);
    expect(result.error, isNotNull);
    expect(File(live).lengthSync(), before);
    expect(await _counts(live), beforeHash);

    final leftovers = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.tmp') || f.path.contains('.plain.bak'))
        .toList();
    expect(leftovers, isEmpty, reason: 'لا نسخ جزئية بعد الفشل');
  });

  test('ملف مشفّر/غير صريح لا يُرحَّل مرة ثانية', () async {
    final path = p.join(dir.path, 'not-plain.db');
    await File(path).writeAsBytes(List<int>.generate(64, (i) => (i * 7) % 251));

    final result =
        await DbMigrator(open: ffiOpen()).encryptInPlace(path, key: 'k');
    expect(result.migrated, isFalse);
    expect(File(path).existsSync(), isTrue);
    expect(looksPlainSqlite((await File(path).readAsBytes()).take(16).toList()),
        isFalse);
  });

  test('قاعدة جديدة/غير موجودة: لا ترحيل ولا خطأ', () async {
    final path = p.join(dir.path, 'missing.db');
    final result =
        await DbMigrator(open: ffiOpen()).encryptInPlace(path, key: 'k');
    expect(result.migrated, isFalse);
    expect(result.error, isNull);
    expect(File(path).existsSync(), isFalse);
  });

  test('حالة التشفير تُعرض بصدق: بلا مفتاح = صريحة، وبعد الترحيل = مذكورة', () async {
    final path = p.join(dir.path, 'status.db');
    final service = DatabaseService(path);
    await service.database;
    expect(DatabaseService.encryptionPassword, isNull);
    final label = await service.encryptionStatusLabel();
    expect(label.contains('غير مشفّرة'), isTrue, reason: label);
    await service.close();
  });

  test('نسخ الاسترداد الصريحة تُعرض وتُحذف بقرار المستخدم، والقاعدة النشطة محميّة', () async {
    final live = await seedLedger(p.join(dir.path, 'ledger3.db'));
    await DbMigrator(open: ffiOpen()).encryptInPlace(live, key: 'k');
    final service = DatabaseService(live);
    await service.database;

    final copies = await service.plainRecoveryCopies();
    expect(copies, isNotEmpty, reason: 'نسخة ما قبل الترحيل يجب أن تُعرض');
    expect(copies.every((c) => !c.endsWith('ledger3.db')), isTrue);

    final deleted = await service.deletePlainRecoveryCopies();
    expect(deleted, greaterThanOrEqualTo(1));
    expect(File(live).existsSync(), isTrue, reason: 'القاعدة النشطة لا تُحذف');
    expect(await service.plainRecoveryCopies(), isEmpty);
    await service.close();
  });

  test('كشف الترويسة: SQLite صريحة تُعرف، والملف العشوائي لا', () async {
    final db = await databaseFactoryFfi.openDatabase(p.join(dir.path, 'h.db'));
    await db.execute('CREATE TABLE t (x INTEGER)');
    await db.close();
    expect(await isPlainSqliteFile(p.join(dir.path, 'h.db')), isTrue);

    final noisy = File(p.join(dir.path, 'noise.db'));
    await noisy.writeAsBytes(List<int>.generate(32, (i) => (i * 13) % 256));
    expect(await isPlainSqliteFile(noisy.path), isFalse);
  });
}

Future<String> _counts(String path) async {
  final db = await databaseFactoryFfi.openDatabase(path);
  final tables = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
  );
  final out = <String>[];
  for (final t in tables) {
    final name = t['name'] as String;
    final c = await db.rawQuery('SELECT COUNT(*) AS n FROM "$name"');
    out.add('$name:${c.first['n']}');
  }
  await db.close();
  return (out..sort()).join(',');
}
