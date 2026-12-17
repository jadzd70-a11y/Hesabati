import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/reports_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/services/profit_calculator.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R38 — النموذج B المعتمد لتحويل «المحل ← البيت»:
/// 1) التاجر يُخرج الكاش أولاً، ثم يسجّل **المتبقي** في «مجموع لاكيس اليوم».
/// 2) لا يُخصم الكاش من `lacis` إطلاقاً (لا خصم مزدوج).
/// 3) `daily_profit` = «الكاش اليوم» = مبلغ التحويل إلى البيت تلقائياً.
/// 4) تعديل الكاش يحدّث نفس صف التحويل بلا تكرار وبلا تجميع.
/// 5) التحويل الداخلي ليس دخلاً جديداً ولا ربحاً إضافياً.
/// 6) لا يُحذف أي صف مالي قديم.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;
  late ShopRepository shop;
  late LedgerRepository ledger;
  late ReportsRepository reports;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_cash_rule_');
    service = DatabaseService(p.join(dir.path, 'cash.db'));
    shop = ShopRepository(service);
    ledger = LedgerRepository(service);
    reports = ReportsRepository(service);
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<List<Map<String, Object?>>> mirror(String date) async {
    final db = await service.database;
    return db.query(
      'transfers',
      where: "kind = 'shop_to_home' AND date = ?",
      whereArgs: <Object?>[date],
    );
  }

  test('1) الكاش لا يُخصم من لاكيس: lacis يبقى مطابقاً للمُدخل', () async {
    await ledger.saveOpeningBalances(shop: 500, home: 50, bank: 0, startDate: '2026-12-01');
    // التاجر أخرج 95 ثم عدّ المتبقي في الصندوق
    await shop.saveDay(date: '2026-12-16', lacisToday: 405, worker: 0, dailyProfit: 0);

    expect(await mirror('2026-12-16'), isEmpty);
    await shop.saveCashToday(date: '2026-12-16', cashToday: 95);

    final view = await shop.getDay('2026-12-16');
    expect(view.lacisToday, 405, reason: 'لا خصم تلقائي — lacis هو المتبقي فعلياً');
    expect(view.cashToday, 95);
    expect(await shop.shopBalance(), 405);
    expect(await ledger.homeBalance(), 145, reason: 'الافتتاحي 50 + التحويل 95');

    final rows = await mirror('2026-12-16');
    expect(rows, hasLength(1));
    expect((rows.single['amount'] as num).toDouble(), 95);
  });

  test('2) تعديل 100 → 120 → 60: البيت يتبع المبلغ ولا يتكرر ولا يتغيّر لاكيس', () async {
    await ledger.saveOpeningBalances(shop: 500, home: 0, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-17', lacisToday: 300, worker: 0, dailyProfit: 0);

    await shop.saveCashToday(date: '2026-12-17', cashToday: 100);
    expect(await ledger.homeBalance(), 100);
    expect((await shop.getDay('2026-12-17')).lacisToday, 300);

    await shop.saveCashToday(date: '2026-12-17', cashToday: 120);
    expect(await ledger.homeBalance(), 120, reason: 'تحديث لا تجميع (100 + 120 ممنوع)');
    expect((await shop.getDay('2026-12-17')).lacisToday, 300);

    await shop.saveCashToday(date: '2026-12-17', cashToday: 60);
    expect(await ledger.homeBalance(), 60);
    expect((await shop.getDay('2026-12-17')).lacisToday, 300);

    // إعادة الحفظ بنفس المبلغ: لا تغيير
    await shop.saveCashToday(date: '2026-12-17', cashToday: 60);
    expect(await ledger.homeBalance(), 60);

    final rows = await mirror('2026-12-17');
    expect(rows, hasLength(1), reason: 'صف تحويل واحد فقط لنفس اليوم');
    expect((rows.single['amount'] as num).toDouble(), 60);
    expect(await shop.shopBalance(), 300);
  });

  test('3) كاش كبير لا يخصم ولا يلمس لاكيس (النموذج B)', () async {
    await ledger.saveOpeningBalances(shop: 40, home: 0, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-18', lacisToday: 40, worker: 0, dailyProfit: 0);

    await shop.saveCashToday(date: '2026-12-18', cashToday: 200);

    final view = await shop.getDay('2026-12-18');
    expect(view.lacisToday, 40);
    expect(view.cashToday, 200);
    expect(await ledger.homeBalance(), 200);
    expect((await mirror('2026-12-18')), hasLength(1));
  });

  test('4) تصفير الكاش يزيل التحويل فقط ولا يغيّر لاكيس', () async {
    await ledger.saveOpeningBalances(shop: 500, home: 50, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-19', lacisToday: 405, worker: 0, dailyProfit: 0);

    await shop.saveCashToday(date: '2026-12-19', cashToday: 95);
    await shop.saveCashToday(date: '2026-12-19', cashToday: 0);

    expect((await shop.getDay('2026-12-19')).lacisToday, 405);
    expect(await ledger.homeBalance(), 50);
    expect(await mirror('2026-12-19'), isEmpty);
  });

  test('5) transferToHome لم يبقَ يضخّم الكاش ولا يخصم من لاكيس', () async {
    await ledger.saveOpeningBalances(shop: 500, home: 50, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-20', lacisToday: 405, worker: 0, dailyProfit: 0);

    await shop.transferToHome(date: '2026-12-20', amount: 100);

    final view = await shop.getDay('2026-12-20');
    expect(view.cashToday, 100, reason: 'لا جمع مع قيمة سابقة (195 ممنوع)');
    expect(view.lacisToday, 405);
    expect(await ledger.homeBalance(), 150);
  });

  test('6) نهار 16 دجنبر بالنموذج B: محل 405 / بيت 145 / مجموع 550 / ربح 400', () async {
    // معطيات المستخدم: لاكيس المتبقي 405 (بعد إخراج 95)، بيت افتتاحي 50، لاكيس البارحة 100
    await ledger.saveOpeningBalances(shop: 100, home: 50, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-16', lacisToday: 405, worker: 20, dailyProfit: 0);
    await shop.saveCashToday(date: '2026-12-16', cashToday: 95);
    await shop.addExpense('2026-12-16', 25.50, 'مصاريف');
    await shop.addGoods('2026-12-16', 40, 'سلع');

    final bundle = await reports.loadComprehensive(
      fromDate: DateTime(2026, 12, 16),
      toDate: DateTime(2026, 12, 16),
      periodKind: 'custom',
    );

    expect(bundle.shopBalanceNow, 405);
    expect(bundle.homeBalanceNow, 145);
    expect(bundle.totalCurrentWealth, 550, reason: 'لا خصم مزدوج ولا ضياع');

    // دخل المحل (مبيعات) = (405 + 95 + 20 + 25.5 + 40) − 100
    final view = await shop.getDay('2026-12-16');
    expect(view.net, 485.50);
    expect(
      ProfitCalculator.netProfit(
        lacisToday: 405,
        cashToday: 95,
        worker: 20,
        expensesTotal: 25.50,
        goodsTotal: 40,
        prevLacis: 100,
      ),
      485.50,
    );

    // التحويل الداخلي لا يتضخّم ربحاً: 485.50 − 85.50 = 400
    expect(bundle.totalRealIncomes, 485.50);
    expect(bundle.totalRealExpenses, 85.50);
    expect(bundle.netProfitOverall, 400);

    // في تقرير البيت يظهر كتحويل داخلي لا كدخل جديد
    expect(bundle.home.otherIncome, 0);
    expect(bundle.home.fromShop, 95);
  });
}
