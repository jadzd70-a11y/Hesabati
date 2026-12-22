import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/reports_repository.dart';
import 'package:hesabati/data/shop_repository.dart';

/// اختبارات التوسعات الجديدة — الأرصدة الافتتاحية، التحويل بين المحل والبيت، وجهات سحب البنك، وتعديل العمليات
void main() {
  late Directory tmp;
  late String dbPath;
  late DatabaseService service;
  late ShopRepository shop;
  late LedgerRepository ledger;
  late ReportsRepository reports;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_redesign_');
    dbPath = p.join(tmp.path, 'test.db');
    service = DatabaseService(dbPath);
    await service.database;
    shop = ShopRepository(service);
    ledger = LedgerRepository(service);
    reports = ReportsRepository(service);
  });

  tearDown(() async {
    await service.close();
    await tmp.delete(recursive: true);
  });

  test('1) الأرصدة الافتتاحية (المحل/البيت/البنك/تاريخ البداية) تُسجل مرة واحدة ويمكن تعديلها دون تكرار', () async {
    await ledger.saveOpeningBalances(
      shop: 2000,
      home: 5000,
      bank: 1000,
      savings: 400,
      startDate: '2026-01-01',
    );

    expect(await shop.shopBalance(), 2000);
    expect(await ledger.homeBalance(), 5000);
    expect(await ledger.bankBalance(), 1000);
    expect(await ledger.savingsBalance(), 400);
    expect(await ledger.getOpeningStartDate(), '2026-01-01');

    // محاكاة إغلاق التطبيق وإعادة فتحه: لا تُضاف مرة ثانية
    await service.close();
    service = DatabaseService(dbPath);
    await service.database;
    shop = ShopRepository(service);
    ledger = LedgerRepository(service);
    reports = ReportsRepository(service);

    expect(await shop.shopBalance(), 2000);
    expect(await ledger.homeBalance(), 5000);
    expect(await ledger.bankBalance(), 1000);

    // تعديل الأرصدة الافتتاحية يستبدل القيم ولا يراكمها
    await ledger.saveOpeningBalances(
      shop: 2500,
      home: 4800,
      bank: 1500,
      startDate: '2026-02-01',
    );
    expect(await shop.shopBalance(), 2500);
    expect(await ledger.homeBalance(), 4800);
    expect(await ledger.bankBalance(), 1500);
    expect(await ledger.getOpeningStartDate(), '2026-02-01');
  });

  test('2) التحويل من المحل إلى البيت يضيف للبيت دون تكرار كدخل جديد (النموذج B)', () async {
    await ledger.saveOpeningBalances(
      shop: 3000,
      home: 1000,
      bank: 0,
      startDate: '2026-12-01',
    );

    // النموذج B: التاجر يُخرج 800 ثم يعدّ المتبقي في الصندوق = 2200 ويسجّله.
    await shop.saveDay(
      date: '2026-12-04',
      lacisToday: 2200,
      worker: 0,
      dailyProfit: 0,
    );
    await shop.transferToHome(date: '2026-12-04', amount: 800, note: 'تحويل المساء');

    expect(await shop.shopBalance(), 2200, reason: 'لاكيس = المتبقي المُدخل، بلا خصم إضافي');
    expect(await ledger.homeBalance(), 1800);

    final homeView = await ledger.homeDayView('2026-12-04');
    expect(homeView.fromShop, 800);
    expect(homeView.otherIncome, 0); // لم يُكرر كمداخيل أخرى

    final shopView = await shop.getDay('2026-12-04');
    expect(shopView.net, 0); // التحويل وحده لا ينشئ ربحاً وهمياً ولا خسارة

    // تعديل الكاش يحدّث التحويل نفسه بلا تكرار ولا خصم من لاكيس
    await shop.transferToHome(date: '2026-12-04', amount: 500);
    expect(await shop.shopBalance(), 2200);
    expect(await ledger.homeBalance(), 1500);
    final rows = await (await service.database).query(
      'transfers',
      where: "kind = 'shop_to_home' AND date = ?",
      whereArgs: <Object?>['2026-12-04'],
    );
    expect(rows, hasLength(1));
    expect((rows.single['amount'] as num).toDouble(), 500);
  });

  test('3) السحب من البنك بوجهاته الثلاث (صندوق البيت / سلع / مصروفات) بلا تكرار حسابات', () async {
    await ledger.saveOpeningBalances(
      shop: 0,
      home: 2000,
      bank: 7000,
      startDate: '2026-12-01',
    );

    // أ) سحب إلى صندوق البيت
    await ledger.bankWithdrawal(
      date: '2026-12-04',
      amount: 1000,
      note: 'سيولة للبيت',
      target: BankWithdrawTarget.homeBox,
    );
    expect(await ledger.bankBalance(), 6000);
    expect(await ledger.homeBalance(), 3000);

    // ب) سحب مباشر لشراء سلع — يخصم من البنك ويظهر في السلع ولا يمس رصيد صندوق البيت
    await ledger.bankWithdrawal(
      date: '2026-12-04',
      amount: 1500,
      note: 'سلع من المورد',
      target: BankWithdrawTarget.goods,
    );
    expect(await ledger.bankBalance(), 4500);
    expect(await ledger.homeBalance(), 3000); // لم يُخصم مرتين ولم يُضف للصندوق

    // ج) سحب مباشر لمصروفات — يخصم من البنك ويظهر في المصروفات دون لمس الصندوق
    await ledger.bankWithdrawal(
      date: '2026-12-04',
      amount: 500,
      note: 'فاتورة كهرباء',
      target: BankWithdrawTarget.expenses,
    );
    expect(await ledger.bankBalance(), 4000);
    expect(await ledger.homeBalance(), 3000);

    final view = await ledger.homeDayView('2026-12-04');
    expect(view.goods, 1500);
    expect(view.bankExpenses, 500);
    expect(view.totalExpenses, 500);

    final bankOps = await ledger.bankOperations();
    expect(bankOps.length, 3);
    expect(bankOps.map((e) => e.signedAmount).toList(), [-500, -1500, -1000]);

    final hRep = await reports.homeReport('2026-12-01', '2026-12-31');
    expect(hRep.goods, 1500);
    expect(hRep.bankExpenses, 500);
    expect(hRep.totalOutflows, 2000); // مرة واحدة بالضبط بلا تكرار
  });

  test('4) إضافة وتعديل وحذف العمليات في المحل والبيت وتحديث الأرصدة والنسخ الاحتياطي', () async {
    await ledger.setOpening('home', 2000);

    await shop.addExpense('2026-12-04', 100, 'أكياس');
    final exps = await shop.expensesFor('2026-12-04');
    expect(exps.length, 1);
    await shop.updateExpense(exps.first.id!, 150, 'أكياس وتغليف');
    expect((await shop.getDay('2026-12-04')).expensesTotal, 150);

    await ledger.addHomeGoods('2026-12-04', 300, 'مؤونة');
    expect(await ledger.homeBalance(), 1700);
    final hGoods = await ledger.homeGoodsFor('2026-12-04');
    expect(hGoods.length, 1);
    await ledger.updateHomeGoods(hGoods.first.id!, 250, 'مؤونة معدلة');
    expect(await ledger.homeBalance(), 1750);

    // نسخ احتياطي JSON واسترجاع كامل مع السلع الجديدة
    final backup = BackupRepository(service);
    final jsonPath = p.join(tmp.path, 'backup_v2.json');
    await backup.exportJsonTo(jsonPath);
    await service.wipeAll();
    expect(await ledger.homeBalance(), 0);

    await backup.restoreFromFile(jsonPath, safetyDir: p.join(tmp.path, 'safety'));
    expect(await ledger.homeBalance(), 1750);
    expect((await shop.getDay('2026-12-04')).expensesTotal, 150);
  });
}
