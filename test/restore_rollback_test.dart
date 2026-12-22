import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/backup_crypto.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R43 — عيب Rollback على قواعد مشفّرة + التحقق من أعداد السجلات بعد الاسترجاع.
///
/// كل الاختبارات على قواعد مؤقتة معزولة، ولا تلمس أي بيانات حقيقية ولا Supabase.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory root;
  late DatabaseService origin;
  late ShopRepository shop;
  late LedgerRepository ledger;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('hesabati_rollback_');
    origin = DatabaseService(p.join(root.path, 'origin.db'));
    shop = ShopRepository(origin);
    ledger = LedgerRepository(origin);
    await ledger.saveOpeningBalances(
      shop: 500,
      home: 50,
      bank: 0,
      startDate: '2026-12-01',
    );
    await shop.saveDay(
      date: '2026-12-18',
      lacisToday: 405,
      worker: 20,
      dailyProfit: 0,
    );
    await shop.saveCashToday(date: '2026-12-18', cashToday: 95);
    await shop.addExpense('2026-12-18', 25.50, 'مصاريف');
  });

  tearDown(() async {
    await origin.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  /// نسخة بديلة (بيانات مختلفة) نستوردها لنتأكد أن الفشل يعيد **الأصل** لا البديل.
  Future<String> makeOtherBackup() async {
    final otherDir = await Directory.systemTemp.createTemp('hesabati_rollback_other_');
    addTearDown(() {
      if (otherDir.existsSync()) otherDir.deleteSync(recursive: true);
    });
    final other = DatabaseService(p.join(otherDir.path, 'other.db'));
    addTearDown(other.close);
    final otherShop = ShopRepository(other);
    final otherLedger = LedgerRepository(other);
    await otherLedger.saveOpeningBalances(
      shop: 900,
      home: 900,
      bank: 0,
      startDate: '2026-11-01',
    );
    await otherShop.saveDay(
      date: '2026-11-05',
      lacisToday: 900,
      worker: 0,
      dailyProfit: 0,
    );
    await otherShop.saveDay(
      date: '2026-11-06',
      lacisToday: 950,
      worker: 0,
      dailyProfit: 0,
    );
    final path = p.join(root.path, 'other_backup.db');
    await BackupRepository(other).exportDatabaseTo(path);
    return path;
  }

  Future<void> expectOriginIntact() async {
    expect(await ledger.homeBalance(), 145);
    expect(await shop.shopBalance(), 405);
    final day = await shop.getDay('2026-12-18');
    expect(day.lacisToday, 405);
    expect(day.cashToday, 95);
    expect(day.expensesTotal, 25.50);

    final db = await origin.database;
    final days = await db.rawQuery('SELECT COUNT(*) AS c FROM shop_days');
    expect((days.first['c'] as num).toInt(), 1);
    final transfers = await db.rawQuery('SELECT COUNT(*) AS c FROM transfers');
    expect((transfers.first['c'] as num).toInt(), 1);
    final rows = await db.rawQuery('SELECT lacis FROM shop_days');
    expect((rows.first['lacis'] as num).toDouble(), 405);
  }

  test('1) فشل بعد الاستبدال ⇒ تراجع فعلي إلى نسخة الأمان (قاعدة صريحة)', () async {
    final otherBackup = await makeOtherBackup();
    final beforeCounts = await origin.tableCounts();

    final repo = BackupRepository(
      origin,
      afterReplaceForTest: () async => throw StateError('فشل مُحقَن للاختبار'),
    );

    await expectLater(
      repo.restoreFromFile(otherBackup),
      throwsA(isA<HesabatiException>()),
    );

    // البيانات الأصلية كما هي، لا بيانات النسخة البديلة (900/950)
    await expectOriginIntact();
    expect(await origin.tableCounts(), beforeCounts);

    final safeties = await repo.listSafetyBackups(
      safetyDir: p.join(root.path, 'safety_backups'),
    );
    expect(safeties, isNotEmpty, reason: 'نسخة الأمان يجب أن تبقى محفوظة');
  });

  test('2) نسخة أمان مشفّرة (.db.enc) تُفكّ ويُرجع إليها فعلياً', () async {
    final otherBackup = await makeOtherBackup();
    final beforeCounts = await origin.tableCounts();

    final repo = BackupRepository(
      origin,
      deviceKeyProvider: () => 'test-device-key-2026',
      afterReplaceForTest: () async => throw StateError('فشل مُحقَن للاختبار'),
    );

    await expectLater(
      repo.restoreFromFile(otherBackup),
      throwsA(isA<HesabatiException>()),
    );

    final safeties = await repo.listSafetyBackups(
      safetyDir: p.join(root.path, 'safety_backups'),
    );
    expect(safeties, isNotEmpty);
    expect(safeties.first.path, endsWith('.enc'));
    expect(await BackupCrypto.isEncryptedFile(safeties.first.path), isTrue,
        reason: 'نسخة الأمان تُخزَّن مشفّرة بمفتاح الجهاز');
    expect(await File(safeties.first.path).readAsBytes().then((b) => b.length),
        greaterThan(100));

    // التراجع نجح فعلياً: نفس الأرقام ونفس الأعداد
    await expectOriginIntact();
    expect(await origin.tableCounts(), beforeCounts);
  });

  test('3) نقص سجلات بعد الاسترجاع يُكتشف ويُرجع إلى الأصل', () async {
    final otherBackup = await makeOtherBackup();
    final beforeCounts = await origin.tableCounts();

    final repo = BackupRepository(
      origin,
      afterReplaceForTest: () async {
        // محاكاة استرجاع ناقص: حذف صف من الجدول بعد الاستبدال
        final db = await origin.database;
        await db.rawDelete(
          'DELETE FROM shop_days WHERE rowid = (SELECT MIN(rowid) FROM shop_days)',
        );
      },
    );

    Object? error;
    try {
      await repo.restoreFromFile(otherBackup);
    } catch (e) {
      error = e;
    }
    expect(error, isA<HesabatiException>());
    expect(error.toString(), contains('تحقّق ما بعد الاسترجاع'));

    await expectOriginIntact();
    expect(await origin.tableCounts(), beforeCounts);
  });

  test('4) استرجاع ناجح يُرجع أعداد السجلات مطابقة للنسخة', () async {
    final otherBackup = await makeOtherBackup();
    final backupCounts = await DatabaseService.tableCountsOfFile(otherBackup);

    final result = await BackupRepository(origin).restoreFromFile(otherBackup);

    expect(result.source, 'sqlite');
    for (final table in DatabaseService.ledgerTables) {
      final expected = backupCounts[table] ?? 0;
      final actual = result.tableCounts[table] ?? 0;
      if (table == 'audit_log') {
        expect(actual, greaterThanOrEqualTo(expected),
            reason: 'يُضاف سطر السجل الخاص بالاسترجاع بعد الاستبدال');
      } else {
        expect(actual, expected, reason: 'الجدول $table');
      }
    }
    expect(await shop.shopBalance(), 950);
  });

  test('5) فكّ نسخة الأمان المشفّرة يعيد نفس البايتات (تحقق مباشر)', () async {
    final repo = BackupRepository(origin, deviceKeyProvider: () => 'k-2026');
    final safetyPath = await repo.createSafetyBackup(
      safetyDir: p.join(root.path, 'safety_enc'),
    );
    expect(safetyPath, endsWith('.enc'));

    final decrypted = p.join(root.path, 'decrypted.db');
    await BackupCrypto.decryptFile(
      sourcePath: safetyPath,
      targetPath: decrypted,
      password: 'k-2026',
    );
    await DatabaseService.validateSqliteFile(decrypted, requireLedgerTables: true);
    final counts = await DatabaseService.tableCountsOfFile(decrypted);
    expect(counts['shop_days'], 1);
    expect(counts['transfers'], 1);
  });
}
