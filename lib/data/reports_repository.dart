import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'ledger_repository.dart';

/// تقرير المحل للفترة
class ShopReport {
  final int daysCount;
  final double lacisTotal;
  final double workerTotal;
  final double expensesTotal;
  final double goodsTotal;
  final double dailyProfitTotal;
  final double netTotal;
  final double shopBalanceNow;
  const ShopReport({
    required this.daysCount,
    required this.lacisTotal,
    required this.workerTotal,
    required this.expensesTotal,
    required this.goodsTotal,
    required this.dailyProfitTotal,
    required this.netTotal,
    this.shopBalanceNow = 0,
  });

  double get totalOutflows => workerTotal + expensesTotal + goodsTotal;
  double get grossIncome => netTotal + totalOutflows;
}

class HomeReport {
  final double fromShop;
  final double otherIncome;
  final double expenses;
  final double bankExpenses;
  final double purchases;
  final double goods;
  final double deposits;
  final double withdrawals;
  final double savingsIn;
  final double savingsOut;
  const HomeReport({
    required this.fromShop,
    required this.otherIncome,
    required this.expenses,
    this.bankExpenses = 0,
    required this.purchases,
    this.goods = 0,
    required this.deposits,
    required this.withdrawals,
    required this.savingsIn,
    required this.savingsOut,
  });

  double get totalIncome => fromShop + otherIncome;
  double get totalOutflows => expenses + bankExpenses + purchases + goods;
  double get netFlow => totalIncome - totalOutflows;
}

class BankReport {
  final double deposits;
  final double withdrawals;
  final double withdrawToHome;
  final double withdrawToGoods;
  final double withdrawToExpenses;
  final double settlements;
  final double pendingAdded;
  final double pendingNow;
  const BankReport({
    required this.deposits,
    required this.withdrawals,
    this.withdrawToHome = 0,
    this.withdrawToGoods = 0,
    this.withdrawToExpenses = 0,
    required this.settlements,
    required this.pendingAdded,
    required this.pendingNow,
  });

  double get totalInflows => deposits + settlements;
  double get netFlow => totalInflows - withdrawals;
}

class SavingsReport {
  final double deposits;
  final double withdrawals;
  final double balanceNow;
  const SavingsReport({required this.deposits, required this.withdrawals, required this.balanceNow});
}

/// تقارير الفترات — يوم/أسبوع/شهر/سنة
class ReportsRepository {
  final DatabaseService _service;
  ReportsRepository(this._service);

  Future<double> _sum(DatabaseExecutor db, String table, String from, String to, {String? kind}) async {
    final where = kind == null ? 'date BETWEEN ? AND ?' : 'kind = ? AND date BETWEEN ? AND ?';
    final args = kind == null ? [from, to] : [kind, from, to];
    final rows = await db.rawQuery('SELECT COALESCE(SUM(amount), 0) AS s FROM $table WHERE $where', args);
    return (rows.first['s'] as num).toDouble();
  }

  Future<ShopReport> shopReport(String from, String to) async {
    final db = await _service.database;
    final days = await db.rawQuery(
      '''SELECT COUNT(*) AS c,
                COALESCE(SUM(lacis), 0) AS lacis,
                COALESCE(SUM(worker), 0) AS worker,
                COALESCE(SUM(daily_profit), 0) AS profit
         FROM shop_days WHERE date BETWEEN ? AND ?''',
      [from, to],
    );
    final day = days.first;
    final daysCount = (day['c'] as num).toInt();
    final lacisTotal = (day['lacis'] as num).toDouble();
    final workerTotal = (day['worker'] as num).toDouble();
    final dailyProfitTotal = (day['profit'] as num).toDouble();
    final expensesTotal = await _sum(db, 'shop_expenses', from, to);
    final goodsTotal = await _sum(db, 'shop_goods', from, to);

    // الربح الصافي لكل يوم يحتاج لاكيس آخر يوم محفوظ قبله (أو الرصيد الافتتاحي للمحل) — نحسب على كامل السلسلة
    final opRows = await db.query('openings', columns: ['amount'], where: "box = 'shop'", limit: 1);
    final shopOpening = opRows.isEmpty ? 0.0 : (opRows.first['amount'] as num).toDouble();
    final allDays = await db.query('shop_days', orderBy: 'date ASC');
    double netTotal = 0;
    double prevLacis = shopOpening;
    for (final row in allDays) {
      final date = row['date'] as String;
      final lacis = (row['lacis'] as num).toDouble();
      final worker = (row['worker'] as num).toDouble();
      final profit = (row['daily_profit'] as num).toDouble();
      final expRows = await db.rawQuery(
        'SELECT COALESCE(SUM(amount), 0) AS s FROM shop_expenses WHERE date = ?', [date]);
      final goodsRows = await db.rawQuery(
        'SELECT COALESCE(SUM(amount), 0) AS s FROM shop_goods WHERE date = ?', [date]);
      final exp = (expRows.first['s'] as num).toDouble();
      final goods = (goodsRows.first['s'] as num).toDouble();
      final net = (lacis + worker + exp + goods + profit) - prevLacis;
      if (date.compareTo(from) >= 0 && date.compareTo(to) <= 0) {
        netTotal += net;
      }
      prevLacis = lacis;
    }

    final shopBalanceNow = allDays.isEmpty ? shopOpening : (allDays.last['lacis'] as num).toDouble();

    return ShopReport(
      daysCount: daysCount,
      lacisTotal: lacisTotal,
      workerTotal: workerTotal,
      expensesTotal: expensesTotal,
      goodsTotal: goodsTotal,
      dailyProfitTotal: dailyProfitTotal,
      netTotal: netTotal,
      shopBalanceNow: shopBalanceNow,
    );
  }

  Future<HomeReport> homeReport(String from, String to) async {
    final db = await _service.database;
    final homeGoodsCash = await _sum(db, 'home_goods', from, to);
    final bankGoods = await _sum(db, 'transfers', from, to, kind: 'bank_to_goods');
    final bankExpenses = await _sum(db, 'transfers', from, to, kind: 'bank_to_expenses');
    return HomeReport(
      fromShop: await _sum(db, 'transfers', from, to, kind: 'shop_to_home'),
      otherIncome: await _sum(db, 'home_income', from, to),
      expenses: await _sum(db, 'home_expenses', from, to),
      bankExpenses: bankExpenses,
      purchases: await _sum(db, 'home_purchases', from, to),
      goods: homeGoodsCash + bankGoods,
      deposits: await _sum(db, 'transfers', from, to, kind: 'home_to_bank'),
      withdrawals: await _sum(db, 'transfers', from, to, kind: 'bank_to_home'),
      savingsIn: await _sum(db, 'transfers', from, to, kind: 'home_to_savings'),
      savingsOut: await _sum(db, 'transfers', from, to, kind: 'savings_to_home'),
    );
  }

  Future<BankReport> bankReport(String from, String to) async {
    final db = await _service.database;
    final ledger = LedgerRepository(_service);
    final toHome = await _sum(db, 'transfers', from, to, kind: 'bank_to_home');
    final toGoods = await _sum(db, 'transfers', from, to, kind: 'bank_to_goods');
    final toExpenses = await _sum(db, 'transfers', from, to, kind: 'bank_to_expenses');
    return BankReport(
      deposits: await _sum(db, 'transfers', from, to, kind: 'home_to_bank'),
      withdrawals: toHome + toGoods + toExpenses,
      withdrawToHome: toHome,
      withdrawToGoods: toGoods,
      withdrawToExpenses: toExpenses,
      settlements: await _sum(db, 'transfers', from, to, kind: 'pending_settle'),
      pendingAdded: await _sum(db, 'transfers', from, to, kind: 'pending_in'),
      pendingNow: await ledger.pendingBalance(),
    );
  }

  Future<SavingsReport> savingsReport(String from, String to) async {
    final db = await _service.database;
    final ledger = LedgerRepository(_service);
    return SavingsReport(
      deposits: await _sum(db, 'transfers', from, to, kind: 'home_to_savings'),
      withdrawals: await _sum(db, 'transfers', from, to, kind: 'savings_to_home'),
      balanceNow: await ledger.savingsBalance(),
    );
  }
}
