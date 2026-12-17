import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/backup_crypto.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R40 — إصلاح نسخة احتياطية مشفّرة حقيقية قابلة للاسترجاع.
///
/// السبب الذي أُصلح: قاعدة الهاتف مشفّرة (SQLCipher)، وكان التصدير ينسخ ملفها
/// بايتاً بايت أو يستخدم `VACUUM INTO` على اتصال مشفّر، فينتج ملف غير صالح
/// كـSQLite ⇒ «هذا الملف ليس قاعدة SQLite صالحة».
/// الحل: نسخة صريحة تُبنى صفاً صفاً عبر الاتصال المفتوح (يعمل مع المشفّر
/// والصريح)، تُتحقّق بعدّ الصفوف، ثم تُشفّر بكلمة مرور المستخدم.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;
  late ShopRepository shop;
  late LedgerRepository ledger;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_backup_fix_');
    service = DatabaseService(p.join(dir.path, 'ledger.db'));
    shop = ShopRepository(service);
    ledger = LedgerRepository(service);
    await service.database;
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> seed() async {
    await ledger.saveOpeningBalances(
      shop: 500,
      home: 50,
      bank: 0,
      startDate: '2026-12-01',
    );
    await shop.saveDay(
      date: '2026-12-16',
      lacisToday: 405,
      worker: 20,
      dailyProfit: 0,
    );
    await shop.saveCashToday(date: '2026-12-16', cashToday: 95);
    await shop.addExpense('2026-12-16', 25.50, 'مصاريف');
    await shop.addGoods('2026-12-16', 40, 'سلع');
  }

  test('1) نسخة صريحة من الاتصال المفتوح: صالحة كـSQLite وكل الصفوف موجودة', () async {
    await seed();
    final db = await service.database;
    final dest = p.join(dir.path, 'snapshot.db');

    await DatabaseService.exportPlainSnapshotFrom(db, dest);

    await DatabaseService.validateSqliteFile(dest, requireLedgerTables: true);

    final srcRows = await db.rawQuery('SELECT COUNT(*) AS c FROM shop_days');
    final srcCount = (srcRows.first['c'] as num).toInt();
    final check = await databaseFactory.openDatabase(dest);
    try {
      final dstRows = await check.rawQuery('SELECT COUNT(*) AS c FROM shop_days');
      final dstCount = (dstRows.first['c'] as num).toInt();
      expect(dstCount, srcCount);
      expect(dstCount, 1);
      final transfers = await check.rawQuery('SELECT amount FROM transfers');
      expect(transfers, hasLength(1));
      expect((transfers.single['amount'] as num).toDouble(), 95);
      final openings = await check.rawQuery('SELECT box, amount FROM openings');
      expect(openings, isNotEmpty);
      final shopOpening = openings.firstWhere((r) => r['box'] == 'shop');
      final homeOpening = openings.firstWhere((r) => r['box'] == 'home');
      expect((shopOpening['amount'] as num).toDouble(), 500);
      expect((homeOpening['amount'] as num).toDouble(), 50);
      final versionRows = await check.rawQuery('PRAGMA user_version');
      final userVersion = (versionRows.first.values.first as num).toInt();
      expect(userVersion, DatabaseService.schemaVersion);
    } finally {
      await check.close();
    }
  });

  test('2) نسخة مشفّرة بكلمة مرور: ليست SQLite صريحة وتُفكّ بكلمة المرور فقط', () async {
    await seed();
    final out = p.join(dir.path, 'hesabati_backup.db.enc');

    await BackupRepository(service).exportEncryptedDatabaseTo(
      out,
      password: 'Strong-Pass-2026',
    );

    final file = File(out);
    expect(await file.exists(), isTrue);
    expect(await file.length(), greaterThan(200));
    expect(await BackupCrypto.isEncryptedFile(out), isTrue);

    // أول 16 بايت ليست ترويسة SQLite ⇒ الملف مشفّر فعلاً
    final head = await file.openRead(0, 16).toList();
    final bytes = <int>[for (final c in head) ...c];
    expect(bytes.length, 16);
    expect(bytes, isNot(equals(DatabaseService.sqliteMagicHeader)));

    // كلمة مرور خاطئة لا تُنتج ملفاً صالحاً
    final wrong = p.join(dir.path, 'wrong.db');
    await expectLater(
      BackupCrypto.decryptFile(
        sourcePath: out,
        targetPath: wrong,
        password: 'wrong-password',
      ),
      throwsA(anything),
    );
  });

  test('3) النسخة المشفّرة قابلة للاسترجاع على قاعدة أخرى بنفس الأرقام', () async {
    await seed();
    final out = p.join(dir.path, 'backup.db.enc');
    await BackupRepository(service).exportEncryptedDatabaseTo(
      out,
      password: 'Strong-Pass-2026',
    );

    // أرصدة المصدر قبل الاسترجاع
    final srcDay = await shop.getDay('2026-12-16');
    final srcHome = await ledger.homeBalance();
    final srcShop = await shop.shopBalance();

    // قاعدة منفصلة تماماً (كما لو كانت تثبيتاً آخر)
    final dirB = await Directory.systemTemp.createTemp('hesabati_restore_target_');
    final serviceB = DatabaseService(p.join(dirB.path, 'other.db'));
    addTearDown(() async {
      await serviceB.close();
      if (dirB.existsSync()) dirB.deleteSync(recursive: true);
    });

    final result = await BackupRepository(serviceB).restoreFromFile(
      out,
      password: 'Strong-Pass-2026',
    );
    expect(result.source, 'sqlite');

    final shopB = ShopRepository(serviceB);
    final ledgerB = LedgerRepository(serviceB);
    final dayB = await shopB.getDay('2026-12-16');

    expect(dayB.lacisToday, srcDay.lacisToday);
    expect(dayB.cashToday, srcDay.cashToday);
    expect(dayB.worker, srcDay.worker);
    expect(dayB.expensesTotal, srcDay.expensesTotal);
    expect(dayB.goodsTotal, srcDay.goodsTotal);
    expect(dayB.net, srcDay.net);
    expect(await shopB.shopBalance(), srcShop);
    expect(await ledgerB.homeBalance(), srcHome);
  });

  test('4) استرجاع بكلمة مرور خاطئة يُرفض ولا يمسّ قاعدة الهدف', () async {
    await seed();
    final out = p.join(dir.path, 'backup2.db.enc');
    await BackupRepository(service).exportEncryptedDatabaseTo(
      out,
      password: 'Right-Pass-2026',
    );

    final dirB = await Directory.systemTemp.createTemp('hesabati_restore_bad_');
    final serviceB = DatabaseService(p.join(dirB.path, 'target.db'));
    addTearDown(() async {
      await serviceB.close();
      if (dirB.existsSync()) dirB.deleteSync(recursive: true);
    });
    final shopB = ShopRepository(serviceB);
    await shopB.saveDay(
      date: '2026-12-01',
      lacisToday: 111,
      worker: 0,
      dailyProfit: 0,
    );

    await expectLater(
      BackupRepository(serviceB)
          .restoreFromFile(out, password: 'bad-password'),
      throwsA(anything),
    );

    final stillThere = await shopB.getDay('2026-12-01');
    expect(stillThere.lacisToday, 111, reason: 'الفشل لا يمسّ البيانات الحالية');
  });
}
