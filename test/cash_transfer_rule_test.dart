import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/reports_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/services/profit_calculator.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R36 — قاعدة التحويل الداخلي «محل ← بيت»:
/// 1) مبلغ التحويل = «مجموع كاش اليوم» دائماً.
/// 2) يُسجَّل تلقائياً عند حفظ الكاش اليوم (صف مرآة واحد).
/// 3) لا يوجد تعديل يدوي لمبلغ التحويل.
/// 4) تعديل الكاش يحدّث التحويل لنفس المبلغ بلا تكرار.
/// 5) التحويل الداخلي ليس دخلاً جديداً ولا ربحاً إضافياً.
/// 6) يُخصم من صندوق المحل ويُضاف لصندوق البيت بنفس المبلغ.
/// 7) لا يُحذف أي صف مالي سابق.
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

  test('1) حفظ الكاش = تحويل تلقائي واحد: خصم من المحل وإضافة للبيت', () async {
    await ledger.saveOpeningBalances(shop: 500, home: 50, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-16', lacisToday: 500, worker: 0, dailyProfit: 0);

    // لا يوجد تحويل قبل تسجيل الكاش
    expect(await mirror('2026-12-16'), isEmpty);

    await shop.saveCashToday(date: '2026-12-16', cashToday: 95);

    final view = await shop.getDay('2026-12-16');
    expect(view.lacisToday, 405, reason: 'الكاش المسحوب خُصم من صندوق المحل');
    expect(view.cashToday, 95);
    expect(await shop.shopBalance(), 405);
    expect(await ledger.homeBalance(), 145, reason: 'الافتتاحي 50 + التحويل 95');

    final rows = await mirror('2026-12-16');
    expect(rows.length, 1, reason: 'صف تحويل واحد فقط لنفس اليوم');
    expect((rows.single['amount'] as num).toDouble(), 95,
        reason: 'مبلغ التحويل = مبلغ الكاش اليوم بالضبط');
  });

  test('2) تعديل الكاش يحدّث التحويل بلا تكرار ولا تجميع', () async {
    await ledger.saveOpeningBalances(shop: 500, home: 50, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-16', lacisToday: 500, worker: 0, dailyProfit: 0);

    await shop.saveCashToday(date: '2026-12-16', cashToday: 95);
    await shop.saveCashToday(date: '2026-12-16', cashToday: 140);
    await shop.saveCashToday(date: '2026-12-16', cashToday: 60);
    await shop.saveCashToday(date: '2026-12-16', cashToday: 60);

    final view = await shop.getDay('2026-12-16');
    expect(view.cashToday, 60);
    expect(view.lacisToday, 440, reason: 'إعادة الحفظ لا تخصم مرتين');
    expect(await ledger.homeBalance(), 110);
    expect((await mirror('2026-12-16')).length, 1);
    expect(((await mirror('2026-12-16')).single['amount'] as num).toDouble(), 60);
  });

  test('3) الكاش أكبر من المتوفر يُرفض بلا أثر على المحل أو البيت', () async {
    await ledger.saveOpeningBalances(shop: 120, home: 50, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-16', lacisToday: 120, worker: 0, dailyProfit: 0);

    await expectLater(
      shop.saveCashToday(date: '2026-12-16', cashToday: 200),
      throwsA(isA<HesabatiException>()),
    );

    final view = await shop.getDay('2026-12-16');
    expect(view.cashToday, 0);
    expect(view.lacisToday, 120);
    expect(await ledger.homeBalance(), 50);
    expect(await mirror('2026-12-16'), isEmpty);
  });

  test('4) تصفير الكاش يعيد المبلغ للمحل ويزيل التحويل (لا يترك أثراً مزدوجاً)', () async {
    await ledger.saveOpeningBalances(shop: 500, home: 50, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-16', lacisToday: 500, worker: 0, dailyProfit: 0);

    await shop.saveCashToday(date: '2026-12-16', cashToday: 95);
    await shop.saveCashToday(date: '2026-12-16', cashToday: 0);

    expect((await shop.getDay('2026-12-16')).lacisToday, 500);
    expect(await ledger.homeBalance(), 50);
    expect(await mirror('2026-12-16'), isEmpty);
  });

  test('5) transferToHome لم يبقَ يضخّم الكاش: يُعامَل كحفظ كاش بنفس المبلغ', () async {
    await ledger.saveOpeningBalances(shop: 500, home: 50, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-16', lacisToday: 500, worker: 0, dailyProfit: 0);

    await shop.transferToHome(date: '2026-12-16', amount: 100);

    final view = await shop.getDay('2026-12-16');
    expect(view.cashToday, 100, reason: 'لا جمع مع كاش سابق (95) ولا قيمة 195');
    expect(view.lacisToday, 400);
    expect(await ledger.homeBalance(), 150);
    expect(((await mirror('2026-12-16')).single['amount'] as num).toDouble(), 100);
  });

  test('6) نهار 16 دجنبر بعد الإصلاح: محل 405 / بيت 145 / مجموع 550 / ربح حقيقي 400', () async {
    // معطيات المستخدم: كاش اليوم 95، رصيد افتتاحي للبيت 50، لاكيس البارحة 100
    await ledger.saveOpeningBalances(shop: 100, home: 50, bank: 0, startDate: '2026-12-01');
    await shop.saveDay(date: '2026-12-16', lacisToday: 500, worker: 20, dailyProfit: 0);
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
    expect(bundle.totalCurrentWealth, 550, reason: '645 كانت بسبب احتساب 95 مرتين');

    // دخل المحل (مبيعات) لا يتغيّر بالتحويل الداخلي: (405 + 95 + 20 + 25.5 + 40) - 100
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

    // الربح الحقيقي = الدخل − مصاريف المحل الفعلية = 400 (لا يتضخّم بالتحويل)
    expect(bundle.totalRealIncomes, 485.50);
    expect(bundle.totalRealExpenses, 85.50);
    expect(bundle.netProfitOverall, 400);

    // التحويل الداخلي لا يُحتسب مدخولاً في تقرير البيت
    expect(bundle.home.otherIncome, 0);
    expect(bundle.home.fromShop, 95, reason: 'يُعرض كتحويل داخلي، وليس كدخل جديد');
  });
}
