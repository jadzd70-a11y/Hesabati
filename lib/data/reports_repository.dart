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
  const ShopReport({
    required this.daysCount,
    required this.lacisTotal,
    required this.workerTotal,
    required this.expensesTotal,
    required this.goodsTotal,
    required this.dailyProfitTotal,
    required this.netTotal,
  });
}

class HomeReport {
  final double fromShop;
  final double otherIncome;
  final double expenses;
  final double purchases;
  final double deposits;
  final double withdrawals;
  final double savingsIn;
  final double savingsOut;
  const HomeReport({
    required this.fromShop,
    required this.otherIncome,
    required this.expenses,
    required this.purchases,
    required this.deposits,
    required this.withdrawals,
    required this.savingsIn,
    required this.savingsOut,
  });
}

class BankReport {
  final double deposits;
  final double withdrawals;
  final double settlements;
  final double pendingAdded;
  final double pendingNow;
  const BankReport({
    required this.deposits,
    required this.withdrawals,
    required this.settlements,
    required this.pendingAdded,
    required this.pendingNow,
  });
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

    // الربح الصافي لكل يوم يحتاج لاكيس آخر يوم محفوظ قبله — نحسب على كامل السلسلة
    final allDays = await db.query('shop_days', orderBy: 'date ASC');
    double netTotal = 0;
    double prevLacis = 0;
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

    return ShopReport(
      daysCount: daysCount,
      lacisTotal: lacisTotal,
      workerTotal: workerTotal,
      expensesTotal: expensesTotal,
      goodsTotal: goodsTotal,
      dailyProfitTotal: dailyProfitTotal,
      netTotal: netTotal,
    );
  }

  Future<HomeReport> homeReport(String from, String to) async {
    final db = await _service.database;
    return HomeReport(
      fromShop: await _sum(db, 'transfers', from, to, kind: 'shop_to_home'),
      otherIncome: await _sum(db, 'home_income', from, to),
      expenses: await _sum(db, 'home_expenses', from, to),
      purchases: await _sum(db, 'home_purchases', from, to),
      deposits: await _sum(db, 'transfers', from, to, kind: 'home_to_bank'),
      withdrawals: await _sum(db, 'transfers', from, to, kind: 'bank_to_home'),
      savingsIn: await _sum(db, 'transfers', from, to, kind: 'home_to_savings'),
      savingsOut: await _sum(db, 'transfers', from, to, kind: 'savings_to_home'),
    );
  }

  Future<BankReport> bankReport(String from, String to) async {
    final db = await _service.database;
    final ledger = LedgerRepository(_service);
    return BankReport(
      deposits: await _sum(db, 'transfers', from, to, kind: 'home_to_bank'),
      withdrawals: await _sum(db, 'transfers', from, to, kind: 'bank_to_home'),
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
