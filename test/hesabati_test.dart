import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/reports_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/services/profit_calculator.dart';

/// اختبارات حقيقية للحسابات على قاعدة SQLite حقيقية (ملف مؤقت على القرص)
void main() {
  late Directory tmp;
  late String dbPath;
  late DatabaseService service;
  late ShopRepository shop;
  late LedgerRepository ledger;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_test_');
    dbPath = p.join(tmp.path, 'test.db');
    service = DatabaseService(dbPath);
    await service.database;
    shop = ShopRepository(service);
    ledger = LedgerRepository(service);
  });

  tearDown(() async {
    await service.close();
    await tmp.delete(recursive: true);
  });

  test('1) تسجيل حساب يومي للمحل وحفظه وإعادة قراءته', () async {
    await shop.saveDay(date: '2026-11-17', lacisToday: 4000, worker: 0, dailyProfit: 0);
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 1000, dailyProfit: 1000);

    final v = await shop.getDay('2026-11-18');
    expect(v.exists, isTrue);
    expect(v.lacisToday, 4500);
    expect(v.worker, 1000);
    expect(v.dailyProfit, 1000);
    expect(await shop.prevLacisBefore('2026-11-18'), 4000);
  });

  test('2) معادلة الربح الصافي الحرفية', () async {
    // المطلوب حرفياً:
    // الربح الصافي = (لاكيس اليوم + العامل + المصروفات + السلع + الربح اليومي) − لاكيس البارحة
    // (4,500 + 1,000 + 300 + 1,200 + 1,000) − 4,000 = 4,000
    await shop.saveDay(date: '2026-11-17', lacisToday: 4000, worker: 0, dailyProfit: 0);
    await shop.addExpense('2026-11-18', 300, 'مصروفات');
    await shop.addGoods('2026-11-18', 1200, 'سلع');
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 1000, dailyProfit: 1000);

    final v = await shop.getDay('2026-11-18');
    expect(v.expensesTotal, 300);
    expect(v.goodsTotal, 1200);
    expect(v.prevLacis, 4000);
    expect(v.net, 4000);

    // دالة خالصة — تطابق نفس الرقم
    expect(
      ProfitCalculator.netProfit(
        lacisToday: 4500,
        worker: 1000,
        expensesTotal: 300,
        goodsTotal: 1200,
        dailyProfit: 1000,
        prevLacis: 4000,
      ),
      4000,
    );
  });

  test('3) الربح اليومي يتحول تلقائياً من المحل إلى البيت', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 1000);

    expect(await ledger.homeBalance(), 1000);
    final view = await ledger.homeDayView('2026-11-18');
    expect(view.fromShop, 1000);
    expect(view.remaining, 1000);
  });

  test('4) لا تكرار للدخل: إعادة الحفظ / تعديل الربح اليومي / التصفير', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 1000);
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 1000);
    expect(await ledger.homeBalance(), 1000); // لا يضاف مرتين

    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 1500);
    expect(await ledger.homeBalance(), 1500); // تعديل بدل التكرار

    final db = await service.database;
    final rows = await db.query('transfers', where: "kind = 'shop_to_home'");
    expect(rows.length, 1);

    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 0);
    expect(await ledger.homeBalance(), 0); // التصفير يزيل التحويل
  });

  test('5) مصروفات البيت تنقص الصندوق', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 1000);
    await ledger.addHomeExpense('2026-11-18', 200, 'ماء وكهرباء');

    final view = await ledger.homeDayView('2026-11-18');
    expect(view.expenses, 200);
    expect(view.remaining, 800);
    expect(await ledger.homeBalance(), 800);
  });

  test('6) إيداع في البنك: خصم من الصندوق وإضافة للبنك بدون دخل جديد', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 1000);
    await ledger.bankDeposit(date: '2026-11-18', amount: 600, note: 'إيداع');

    expect(await ledger.homeBalance(), 400);
    expect(await ledger.bankBalance(), 600);

    final view = await ledger.homeDayView('2026-11-18');
    expect(view.remaining, 400);
    expect(view.otherIncome, 0); // ليس دخلاً
    expect(view.deposits, 600);
  });

  test('7) سحب من البنك: إضافة للصندوق وخصم من البنك', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 1000);
    await ledger.bankDeposit(date: '2026-11-18', amount: 600);
    await ledger.bankWithdrawal(date: '2026-11-18', amount: 250);

    expect(await ledger.homeBalance(), 650);
    expect(await ledger.bankBalance(), 350);
  });

  test('8) تسوية مبالغ TPE: لا تنشئ دخلاً في البيت — تنتقل للبنك فقط', () async {
    await ledger.pendingAdd(date: '2026-11-17', amount: 800, note: 'TPE 17 نونبر');
    expect(await ledger.pendingBalance(), 800);

    final incomeBefore = (await ledger.homeDayView('2026-11-18')).totalIncome;

    await ledger.pendingSettle(date: '2026-11-18', amount: 800);

    expect(await ledger.pendingBalance(), 0);
    expect(await ledger.bankBalance(), 800);
    expect(await ledger.homeBalance(), 0); // البيت لم يتأثر
    final incomeAfter = (await ledger.homeDayView('2026-11-18')).totalIncome;
    expect(incomeAfter, incomeBefore); // لا دخل جديد
  });

  test('9) الإغلاق وإعادة الفتح: البيانات تبقى كما هي', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 1000, dailyProfit: 1000);
    await ledger.addHomePurchase('2026-11-18', 150, 'زيت');

    await service.close(); // محاكاة إغلاق التطبيق

    // تشغيل جديد على نفس الملف
    final service2 = DatabaseService(dbPath);
    await service2.database;
    final shop2 = ShopRepository(service2);
    final ledger2 = LedgerRepository(service2);

    final v = await shop2.getDay('2026-11-18');
    expect(v.lacisToday, 4500);
    expect(v.net, 6500); // 4500 + 1000 + 0 + 0 + 1000 − 0
    expect(await ledger2.homeBalance(), 850); // 1000 − 150
    await service2.close();

    service = DatabaseService(dbPath); // لأجل tearDown
    await service.database;
  });

  test('10) النسخ الاحتياطي JSON → مسح → استرجاع → نفس الأرصدة', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 1000);
    await ledger.addHomeExpense('2026-11-18', 120, 'قهوة');

    final backup = BackupRepository(service);
    final jsonPath = p.join(tmp.path, 'backup.json');
    await backup.exportJsonTo(jsonPath);
    expect(File(jsonPath).lengthSync(), greaterThan(100));

    await service.wipeAll();
    expect(await ledger.homeBalance(), 0);
    expect((await shop.getDay('2026-11-18')).exists, isFalse);

    final result = await backup.restoreFromFile(jsonPath, safetyDir: p.join(tmp.path, 'safety'));
    expect(result.source, 'json');
    expect(await ledger.homeBalance(), 880);
    expect((await shop.getDay('2026-11-18')).lacisToday, 4500);
    expect(File(result.safetyBackupPath).existsSync(), isTrue);
  });

  test('16) تصدير واسترجاع قاعدة SQLite كاملة (.db)', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 1000);
    await ledger.addHomeExpense('2026-11-18', 120, 'قهوة');

    final backup = BackupRepository(service);
    final dbCopy = p.join(tmp.path, 'copy.db');
    await backup.exportDatabaseTo(dbCopy);

    await service.wipeAll();
    expect(await ledger.homeBalance(), 0);

    final result = await backup.restoreFromFile(dbCopy, safetyDir: p.join(tmp.path, 'safety2'));
    expect(result.source, 'sqlite');
    expect(await ledger.homeBalance(), 880);
    expect((await shop.getDay('2026-11-18')).lacisToday, 4500);
  });

  test('11) الذرّية: تسوية أكبر من المنتظر ترفض ولا تكتب شيئاً', () async {
    await ledger.pendingAdd(date: '2026-11-18', amount: 300);

    await expectLater(
      ledger.pendingSettle(date: '2026-11-18', amount: 500),
      throwsA(isA<HesabatiException>()),
    );

    expect(await ledger.pendingBalance(), 300);
    expect(await ledger.bankBalance(), 0);
  });

  test('12) إيداع أكبر من رصيد الصندوق مرفوض بدون كتابة', () async {
    await expectLater(
      ledger.bankDeposit(date: '2026-11-18', amount: 100),
      throwsA(isA<HesabatiException>()),
    );
    expect(await ledger.bankBalance(), 0);
    expect(await ledger.homeBalance(), 0);
  });

  test('13) سجل التدقيق يسجل كل العمليات', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 0, dailyProfit: 1000);
    final db = await service.database;
    final rows = await db.query('audit_log');
    expect(rows, isNotEmpty);
    expect(rows.any((r) => r['entity'] == 'shop_days'), isTrue);
    expect(rows.any((r) => r['entity'] == 'transfers'), isTrue);
  });

  test('14) الأرصدة الافتتاحية تُطبق على الصناديق ويوم الافتتاح', () async {
    await ledger.setOpening('home', 3000);
    await ledger.setOpening('bank', 12500);
    expect(await ledger.homeBalance(), 3000);
    expect(await ledger.bankBalance(), 12500);
    final view = await ledger.homeDayView('2026-11-18');
    expect(view.prevBalance, 3000);
  });

  test('15) تقرير الفترة يجمع لاكيس والربح الصافي بشكل صحيح', () async {
    await shop.saveDay(date: '2026-11-17', lacisToday: 4000, worker: 0, dailyProfit: 0);
    await shop.saveDay(date: '2026-11-18', lacisToday: 4500, worker: 1000, dailyProfit: 1000);

    final reports = ReportsRepository(service);
    final r = await reports.shopReport('2026-11-01', '2026-11-30');
    expect(r.lacisTotal, 8500);
    expect(r.dailyProfitTotal, 1000);
    expect(r.netTotal, 6500); // 4000 + 2500
  });
}
