import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/reports_repository.dart';
import 'package:hesabati/data/shop_repository.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;
  late LedgerRepository ledger;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_home_hist_');
    service = DatabaseService(p.join(dir.path, 'hist.db'));
    await service.database;
    ledger = LedgerRepository(service);
    await ledger.saveOpeningBalances(
      shop: 0,
      home: 1000,
      bank: 500,
      startDate: '2026-12-01',
    );
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('1) رصيد كل يوم = رصيد اليوم السابق + عملياته الفعلية', () async {
    await ledger.addHomeOtherIncome('2026-12-01', 200, 'دخل');
    await ledger.addHomeExpense('2026-12-01', 50, 'مصروف');
    await ledger.bankDeposit(date: '2026-12-01', amount: 100);

    // يوم 2: تحويل من المحل 300 + مصروف 40 + سحب بنكي 60
    final shop = ShopRepository(service);
    await shop.saveCashToday(date: '2026-12-02', cashToday: 300);
    await ledger.addHomeExpense('2026-12-02', 40, 'مصروف 2');
    await ledger.bankWithdrawal(date: '2026-12-02', amount: 60);

    final d1 = await ledger.homeDayView('2026-12-01');
    expect(d1.prevBalance, 1000);
    expect(d1.incomesTotal, 200);
    expect(d1.cashExpenses, 50);
    expect(d1.transfersOut, 100);
    expect(d1.transfersIn, 0);
    expect(d1.endBalance, 1050);

    final d2 = await ledger.homeDayView('2026-12-02');
    expect(d2.prevBalance, d1.endBalance);
    expect(d2.transfersIn, 360, reason: '300 من المحل + 60 سحب بنكي');
    expect(d2.cashExpenses, 40);
    expect(d2.endBalance, 1370);
    expect(await ledger.homeBalanceOn('2026-12-02'), 1370);
  });

  test('2) يوم بلا عمليات: عرض الرصيد المرحّل نفسه دون إنشاء سجل', () async {
    await ledger.addHomeOtherIncome('2026-12-01', 100, null);
    final db = await service.database;
    Future<int> count(String table) async =>
        (await db.query(table)).length;

    final beforeIncome = await count('home_income');
    final beforeExpenses = await count('home_expenses');
    final beforeTransfers = await count('transfers');

    final empty = await ledger.homeDayView('2026-12-05');
    expect(empty.prevBalance, 1100);
    expect(empty.endBalance, 1100);
    expect(empty.cashExpenses, 0);
    expect(empty.transfersIn, 0);
    expect(await ledger.homeBalanceOn('2026-12-05'), 1100);

    expect(await count('home_income'), beforeIncome);
    expect(await count('home_expenses'), beforeExpenses);
    expect(await count('transfers'), beforeTransfers);
  });

  test('3) التنقل بين التواريخ عرض فقط: لا يغيّر الرصيد الحالي ولا السجلات', () async {
    await ledger.addHomeExpense('2026-12-03', 75, 'قديم');
    await ledger.addHomeOtherIncome('2026-12-04', 500, 'جديد');
    final currentBefore = await ledger.homeBalance();
    final db = await service.database;
    final rowsBefore = (await db.query('home_expenses')).length;

    // زيارة عدة تواريخ سابقة/لاحقة (كما يفعل منتقي التاريخ في الواجهة).
    for (final d in ['2026-11-01', '2026-12-01', '2026-12-03', '2026-12-04', '2027-01-01']) {
      await ledger.homeDayView(d);
      await ledger.homeBalanceOn(d);
    }

    expect(await ledger.homeBalance(), currentBefore);
    expect((await db.query('home_expenses')).length, rowsBefore);
  });

  test('4) التحويلات الداخلية لا تُحسب دخلاً جديداً في المجموع العام', () async {
    await ledger.addHomeOtherIncome('2026-12-06', 300, 'دخل حقيقي');
    await ledger.bankDeposit(date: '2026-12-06', amount: 120);
    final view = await ledger.homeDayView('2026-12-06');
    expect(view.incomesTotal, 300);
    expect(view.transfersOut, 120);
    expect(view.endBalance, 1180); // 1000 + 300 - 120
    expect(await ledger.homeBalance(), 1180);
  });

  test('5) الأرصدة التاريخية تطابق تقرير البيت لنفس الفترة', () async {
    await ledger.addHomeOtherIncome('2026-12-07', 90, 'أ');
    await ledger.addHomeExpense('2026-12-07', 30, 'ب');
    await ledger.bankDeposit(date: '2026-12-07', amount: 20);
    final view = await ledger.homeDayView('2026-12-07');
    final report = await ReportsRepository(service).homeReport('2026-12-07', '2026-12-07');
    expect(report.otherIncome, view.incomesTotal);
    expect(report.expenses, view.expenses);
    expect(report.deposits, view.deposits);
    expect(report.fromShop, view.fromShop);
    expect(report.withdrawals, view.withdrawals);
  });

  test('6) الرصيد التراكمي لا يجمع أرصدة الأيام (لا ازدواجية)', () async {
    await ledger.addHomeOtherIncome('2026-12-01', 100, null);
    await ledger.addHomeOtherIncome('2026-12-02', 100, null);
    await ledger.addHomeOtherIncome('2026-12-03', 100, null);
    final end1 = (await ledger.homeDayView('2026-12-01')).endBalance;
    final end2 = (await ledger.homeDayView('2026-12-02')).endBalance;
    final end3 = (await ledger.homeDayView('2026-12-03')).endBalance;
    expect(end1, 1100);
    expect(end2, 1200);
    expect(end3, 1300);
    expect(end1 + end2 + end3, isNot(1300)); // ليست جمعاً
    expect(await ledger.homeBalanceOn('2026-12-03'), 1300);
  });
}
