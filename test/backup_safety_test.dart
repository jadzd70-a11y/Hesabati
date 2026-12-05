import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory tmp;
  late DatabaseService service;
  late ShopRepository shop;
  late LedgerRepository ledger;
  late BackupRepository backup;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_backup_safety_test_');
    service = DatabaseService(p.join(tmp.path, 'db_dir', 'hesabati_1.db'));
    shop = ShopRepository(service);
    ledger = LedgerRepository(service);
    backup = BackupRepository(service);
  });

  tearDown(() async {
    await service.close();
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  Future<void> seedRichLedger(
    ShopRepository s,
    LedgerRepository l,
  ) async {
    await l.saveOpeningBalances(
      shop: 1000,
      home: 500,
      bank: 2000,
      savings: 300,
      startDate: '2026-12-01',
    );
    await s.addExpense('2026-12-02', 150, 'كهرباء');
    await s.addGoods('2026-12-02', 600, 'سلعة محل');
    await s.saveDay(date: '2026-12-02', lacisToday: 2400, worker: 200, dailyProfit: 700);
    await l.addHomeOtherIncome('2026-12-02', 250, 'دخل إضافي');
    await l.addHomeExpense('2026-12-02', 100, 'مصروف بيت');
    await l.addHomePurchase('2026-12-02', 80, 'خضر');
    await l.addHomeGoods('2026-12-02', 120, 'مؤونة');
    await l.bankDeposit(date: '2026-12-02', amount: 400, note: 'إيداع بنكي');
    await l.bankWithdrawal(
      date: '2026-12-02',
      amount: 150,
      target: BankWithdrawTarget.expenses,
      note: 'فاتورة عبر البنك',
    );
    await l.savingsDeposit(date: '2026-12-02', amount: 200, note: 'ادخار');
  }

  test('1) تصدير واسترجاع SQLite مع WAL غير مفرغ (مسار VACUUM INTO ومسار Android البديل)', () async {
    final db = await service.database;
    await db.rawQuery('PRAGMA journal_mode = WAL');
    await db.rawQuery('PRAGMA wal_autocheckpoint = 0');

    await seedRichLedger(shop, ledger);

    final expectedShop = await shop.shopBalance();
    final expectedHome = await ledger.homeBalance();
    final expectedBank = await ledger.bankBalance();
    final expectedSavings = await ledger.savingsBalance();

    // أ) تصدير بمسار VACUUM INTO القياسي
    final snapVacuum = p.join(tmp.path, 'exports', 'wal_vacuum.db');
    await backup.exportDatabaseTo(snapVacuum, allowVacuumInto: true);
    await DatabaseService.validateSqliteFile(snapVacuum, requireLedgerTables: true);

    // ب) إضافة عملية جديدة في WAL ثم تصدير بالمسار البديل المتوافق مع كل أجهزة Android (بدون VACUUM INTO)
    await ledger.addHomeOtherIncome('2026-12-03', 333, 'عملية معلقة في WAL');
    final expectedHomeAfterWal = await ledger.homeBalance();
    expect(expectedHomeAfterWal, expectedHome + 333);

    final snapFallback = p.join(tmp.path, 'exports', 'wal_fallback.db');
    await backup.exportDatabaseTo(snapFallback, allowVacuumInto: false);
    await DatabaseService.validateSqliteFile(snapFallback, requireLedgerTables: true);

    // مسح القاعدة ثم استرجاع لقطة المسار البديل والتحقق من شمول عملية WAL بالكامل
    await service.wipeAll();
    expect(await ledger.homeBalance(), 0);
    expect(await ledger.bankBalance(), 0);

    final res = await backup.restoreFromFile(snapFallback);
    expect(res.source, 'sqlite');
    expect(await shop.shopBalance(), expectedShop);
    expect(await ledger.homeBalance(), expectedHomeAfterWal);
    expect(await ledger.bankBalance(), expectedBank);
    expect(await ledger.savingsBalance(), expectedSavings);

    // استرجاع لقطة VACUUM INTO والتحقق من مطابقة الأرصدة السابقة
    await backup.restoreFromFile(snapVacuum);
    expect(await ledger.homeBalance(), expectedHome);
  });

  test('2) استرجاع JSON صالح يحفظ جميع الجداول الـ 11 (البنك، المدخرات، الأرصدة الافتتاحية، السلع)', () async {
    await seedRichLedger(shop, ledger);

    final expectedShop = await shop.shopBalance();
    final expectedHome = await ledger.homeBalance();
    final expectedBank = await ledger.bankBalance();
    final expectedSavings = await ledger.savingsBalance();
    final expectedStart = await ledger.getOpeningStartDate();

    final jsonPath = p.join(tmp.path, 'exports', 'full_backup.json');
    await backup.exportJsonTo(jsonPath);

    await service.wipeAll();
    expect(await shop.shopBalance(), 0);
    expect(await ledger.homeBalance(), 0);
    expect(await ledger.bankBalance(), 0);
    expect(await ledger.savingsBalance(), 0);

    final res = await backup.restoreFromFile(jsonPath);
    expect(res.source, 'json');
    expect(await shop.shopBalance(), expectedShop);
    expect(await ledger.homeBalance(), expectedHome);
    expect(await ledger.bankBalance(), expectedBank);
    expect(await ledger.savingsBalance(), expectedSavings);
    expect(await ledger.getOpeningStartDate(), expectedStart);
    expect((await ledger.homeGoodsFor('2026-12-02')).length, 1);
  });

  test('3) رفض جميع أشكال JSON التالف أو الغريب دون فقدان أي بيانات أصلية', () async {
    await seedRichLedger(shop, ledger);
    final origHome = await ledger.homeBalance();
    final origBank = await ledger.bankBalance();
    final origSavings = await ledger.savingsBalance();

    // أ) نص JSON مكسور نحوياً
    final brokenSyntax = p.join(tmp.path, 'broken_syntax.json');
    await File(brokenSyntax).writeAsString('{not valid json');
    await expectLater(backup.restoreFromFile(brokenSyntax), throwsA(isA<HesabatiException>()));

    // ب) JSON فارغ الجداول {"tables": {}} كان يمسح كل البيانات سابقاً!
    final emptyTables = p.join(tmp.path, 'empty_tables.json');
    await File(emptyTables).writeAsString(jsonEncode({'tables': <String, Object?>{}}));
    await expectLater(backup.restoreFromFile(emptyTables), throwsA(isA<HesabatiException>()));

    // ج) JSON يخص تطبيقاً آخر
    final wrongApp = p.join(tmp.path, 'wrong_app.json');
    await File(wrongApp).writeAsString(jsonEncode({
      'app': 'another_app',
      'tables': {'shop_days': <Object?>[]},
    }));
    await expectLater(backup.restoreFromFile(wrongApp), throwsA(isA<HesabatiException>()));

    // د) جدول بقيمة غير قائمة أو مبلغ نصي تالف
    final badAmount = p.join(tmp.path, 'bad_amount.json');
    await File(badAmount).writeAsString(jsonEncode({
      'app': 'hesabati',
      'version': 1,
      'tables': {
        'home_expenses': [
          {'date': '2026-12-02', 'amount': 'تالف', 'created_at': '2026-12-02'},
        ],
      },
    }));
    await expectLater(backup.restoreFromFile(badAmount), throwsA(isA<HesabatiException>()));

    // هـ) تعارض مفتاح أساسي مكرر أثناء المعاملة (يثبت التراجع الذري الكامل)
    final dupPrimaryKey = p.join(tmp.path, 'dup_pk.json');
    await File(dupPrimaryKey).writeAsString(jsonEncode({
      'app': 'hesabati',
      'version': 1,
      'tables': {
        'shop_days': [
          {'date': '2026-12-02', 'lacis': 1000, 'worker': 0, 'daily_profit': 0},
          {'date': '2026-12-02', 'lacis': 2000, 'worker': 0, 'daily_profit': 0},
        ],
      },
    }));
    await expectLater(backup.restoreFromFile(dupPrimaryKey), throwsA(isA<HesabatiException>()));

    // التأكد التام من عدم ضياع درهم واحد من البيانات الأصلية بعد كل المحاولات الفاشلة
    expect(await ledger.homeBalance(), origHome);
    expect(await ledger.bankBalance(), origBank);
    expect(await ledger.savingsBalance(), origSavings);
  });

  test('4) التوافق الكامل مع النسخ الاحتياطية القديمة (JSON وSQLite بدون جدول home_goods)', () async {
    // أ) نسخة JSON قديمة من المرحلة الأولى لا تحتوي على مفتاح home_goods
    final legacyJson = p.join(tmp.path, 'legacy_phase1.json');
    await File(legacyJson).writeAsString(jsonEncode({
      'app': 'hesabati',
      'version': 1,
      'exportedAt': '2026-11-01T10:00:00.000Z',
      'tables': {
        'shop_days': [
          {'date': '2026-11-01', 'lacis': 3000, 'worker': 100, 'daily_profit': 800},
        ],
        'shop_expenses': [
          {'id': 1, 'date': '2026-11-01', 'amount': 50, 'note': 'ماء', 'created_at': '2026-11-01'},
        ],
        'shop_goods': <Object?>[],
        'home_income': <Object?>[],
        'home_expenses': [
          {'id': 1, 'date': '2026-11-01', 'amount': 200, 'note': 'سوق', 'created_at': '2026-11-01'},
        ],
        'home_purchases': <Object?>[],
        // لاحظ: لا يوجد جدول home_goods هنا مطلقاً!
        'transfers': [
          {'id': 1, 'kind': 'shop_to_home', 'date': '2026-11-01', 'amount': 800, 'note': null, 'created_at': '2026-11-01'},
          {'id': 2, 'kind': 'home_to_savings', 'date': '2026-11-01', 'amount': 150, 'note': null, 'created_at': '2026-11-01'},
        ],
        'openings': [
          {'box': 'home', 'amount': 100},
        ],
        'meta': <Object?>[],
        'audit_log': <Object?>[],
      },
    }));

    final jsonRes = await backup.restoreFromFile(legacyJson);
    expect(jsonRes.source, 'json');
    // رصيد البيت = افتتاحي 100 + تحويل محل 800 - مصروف 200 - ادخار 150 = 550
    expect(await ledger.homeBalance(), 550);
    expect(await ledger.savingsBalance(), 150);
    expect((await shop.getDay('2026-11-01')).lacisToday, 3000);

    // ب) نسخة SQLite قديمة بدون جدول home_goods وبإصدار user_version مختلف (مثلاً 2)
    final legacyDbPath = p.join(tmp.path, 'legacy_v2_no_home_goods.db');
    final rawLegacyDb = await openDatabase(
      legacyDbPath,
      version: 2,
      singleInstance: false,
      onCreate: (db, _) async {
        await db.execute('''CREATE TABLE shop_days (
          date TEXT PRIMARY KEY, lacis REAL NOT NULL DEFAULT 0,
          worker REAL NOT NULL DEFAULT 0, daily_profit REAL NOT NULL DEFAULT 0,
          created_at TEXT, updated_at TEXT)''');
        await db.execute('''CREATE TABLE shop_expenses (
          id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL,
          amount REAL NOT NULL, note TEXT, created_at TEXT NOT NULL)''');
        await db.execute('''CREATE TABLE shop_goods (
          id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL,
          amount REAL NOT NULL, note TEXT, created_at TEXT NOT NULL)''');
        await db.execute('''CREATE TABLE home_income (
          id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL,
          amount REAL NOT NULL, note TEXT, created_at TEXT NOT NULL)''');
        await db.execute('''CREATE TABLE home_expenses (
          id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL,
          amount REAL NOT NULL, note TEXT, created_at TEXT NOT NULL)''');
        await db.execute('''CREATE TABLE home_purchases (
          id INTEGER PRIMARY KEY AUTOINCREMENT, date TEXT NOT NULL,
          amount REAL NOT NULL, note TEXT, created_at TEXT NOT NULL)''');
        await db.execute('''CREATE TABLE transfers (
          id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL,
          date TEXT NOT NULL, amount REAL NOT NULL, note TEXT, created_at TEXT NOT NULL)''');
        await db.execute('CREATE TABLE openings (box TEXT PRIMARY KEY, amount REAL NOT NULL DEFAULT 0)');
        await db.execute('''CREATE TABLE audit_log (
          id INTEGER PRIMARY KEY AUTOINCREMENT, entity TEXT NOT NULL,
          action TEXT NOT NULL, details TEXT, created_at TEXT NOT NULL)''');
        await db.execute('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT)');
        await db.insert('openings', {'box': 'bank', 'amount': 1250});
      },
    );
    await rawLegacyDb.close();

    final sqliteRes = await backup.restoreFromFile(legacyDbPath);
    expect(sqliteRes.source, 'sqlite');
    expect(await ledger.bankBalance(), 1250);
    // والتأكد أن جدول home_goods أُنشئ تلقائياً ويعمل بعد استرجاع القاعدة القديمة
    await ledger.addHomeGoods('2026-12-04', 90, 'سلعة بعد الترقية');
    expect((await ledger.homeGoodsFor('2026-12-04')).first.amount, 90);
  });

  test('5) نسخة الأمان حقيقية في مجلد دائم وقابلة للاسترجاع الفعلي ولا تحذف النسخ السابقة', () async {
    // حتى قبل إدخال بيانات، إنشاء نسخة أمان ينتج قاعدة SQLite صالحة (وليس ملف 0 بايت!)
    final initialSafety = await backup.createSafetyBackup();
    await DatabaseService.validateSqliteFile(initialSafety, requireLedgerTables: true);

    // إدخال بيانات المستخدم الأصلية (الحالة الذهبية التي نريد حمايتها)
    await seedRichLedger(shop, ledger);
    final goldenHome = await ledger.homeBalance();
    final goldenBank = await ledger.bankBalance();

    // استرجاع ملف آخر يغيّر البيانات بالكامل
    final otherJson = p.join(tmp.path, 'other_state.json');
    await File(otherJson).writeAsString(jsonEncode({
      'app': 'hesabati',
      'version': 1,
      'tables': {
        'openings': [
          {'box': 'home', 'amount': 42},
        ],
      },
    }));

    final restoreRes = await backup.restoreFromFile(otherJson);
    expect(await ledger.homeBalance(), 42);
    expect(await ledger.bankBalance(), 0);

    // التحقق أن نسخة الأمان حُفظت في المجلد الدائم الافتراضي وأنها صالحة 100%
    expect(p.dirname(restoreRes.safetyBackupPath), backup.defaultSafetyDirectory());
    final safetyListBefore = await backup.listSafetyBackups();
    expect(safetyListBefore.length, greaterThanOrEqualTo(2));

    // استرجاع نسخة الأمان فعلياً والتأكد من عودة كل درهم من البيانات الأصلية!
    await backup.restoreSafetyBackup(restoreRes.safetyBackupPath);
    expect(await ledger.homeBalance(), goldenHome);
    expect(await ledger.bankBalance(), goldenBank);

    // عدم حذف أي نسخة أمان قديمة
    final safetyListAfter = await backup.listSafetyBackups();
    expect(safetyListAfter.length, greaterThan(safetyListBefore.length));
  });

  test('6) فشل استرجاع SQLite مزيف أو قاعدة الحسابات يحمي القاعدة الأصلية + أمان التزامن في replaceWithFile/close', () async {
    await seedRichLedger(shop, ledger);
    final origHome = await ledger.homeBalance();
    final origShop = await shop.shopBalance();

    // أ) ملف يحمل ترويسة SQLite الصحيحة (أول 16 بايت) لكن بقيته تالفة!
    final fakeSqlite = p.join(tmp.path, 'corrupt_header_valid.db');
    final corruptBytes = <int>[
      ...DatabaseService.sqliteMagicHeader,
      ...List<int>.filled(256, 0xFF),
    ];
    await File(fakeSqlite).writeAsBytes(corruptBytes);

    await expectLater(backup.restoreFromFile(fakeSqlite), throwsA(isA<HesabatiException>()));
    expect(await ledger.homeBalance(), origHome);
    expect(await shop.shopBalance(), origShop);

    // ب) تمرير ملف قاعدة الحسابات (hesabati_accounts.db) بالخطأ يجب رفضه دون لمس دفتر العمليات
    final authDir = p.join(tmp.path, 'auth_dir');
    final auth = AuthRepository(authDir);
    await auth.register(name: 'مستخدم', phone: '0612345678', pin: '1234');
    await auth.close();
    final accountsDbPath = p.join(authDir, 'hesabati_accounts.db');
    await expectLater(backup.restoreFromFile(accountsDbPath), throwsA(isA<HesabatiException>()));
    expect(await ledger.homeBalance(), origHome);

    // ج) اختبار التزامن: استدعاءات متوازية لـ database و close و export و replaceWithFile دون سباق أو انهيار
    final validSnapshot = p.join(tmp.path, 'valid_snap.db');
    await backup.exportDatabaseTo(validSnapshot);

    await Future.wait<Object?>([
      service.database,
      service.close(),
      service.database,
      service.replaceWithFile(validSnapshot),
      ledger.homeBalance(),
    ]);

    expect(await ledger.homeBalance(), origHome);
    expect(await shop.shopBalance(), origShop);
  });
}
