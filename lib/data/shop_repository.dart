import 'package:sqflite/sqflite.dart';

import '../services/profit_calculator.dart';
import 'app_database.dart';

/// قيد مالي عام (مصروف/سلعة/دخل…)
class LedgerEntry {
  final int? id;
  final String date;
  final double amount;
  final String? note;
  const LedgerEntry({this.id, required this.date, required this.amount, this.note});

  factory LedgerEntry.fromRow(Map<String, Object?> row) => LedgerEntry(
        id: row['id'] as int?,
        date: row['date'] as String,
        amount: (row['amount'] as num).toDouble(),
        note: row['note'] as String?,
      );
}

/// عرض يوم المحل — الدفتر اليومي كاملاً
class ShopDayView {
  final String date;
  final bool exists;
  final double lacisToday;
  final double worker;
  final double dailyProfit;
  final double expensesTotal;
  final double goodsTotal;
  final double prevLacis;
  final double net;

  const ShopDayView({
    required this.date,
    required this.exists,
    required this.lacisToday,
    required this.worker,
    required this.dailyProfit,
    required this.expensesTotal,
    required this.goodsTotal,
    required this.prevLacis,
    required this.net,
  });

  static const zero = ShopDayView(
    date: '',
    exists: false,
    lacisToday: 0,
    worker: 0,
    dailyProfit: 0,
    expensesTotal: 0,
    goodsTotal: 0,
    prevLacis: 0,
    net: 0,
  );
}

/// دفتر المحل — لاكيس، العامل، المصروفات، السلع، الربح اليومي والصافي
class ShopRepository {
  final DatabaseService _service;
  ShopRepository(this._service);

  Future<double> _sum(DatabaseExecutor db, String table, [String? where, List<Object?>? args]) async {
    final result = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS s FROM $table${where == null ? '' : ' WHERE $where'}',
      args,
    );
    return (result.first['s'] as num).toDouble();
  }

  /// لاكيس آخر يوم محفوظ قبل التاريخ المعطى (0 إن لم يوجد)
  Future<double> prevLacisBefore(String date) async {
    final db = await _service.database;
    final rows = await db.query(
      'shop_days',
      columns: ['lacis'],
      where: 'date < ?',
      whereArgs: [date],
      orderBy: 'date DESC',
      limit: 1,
    );
    if (rows.isEmpty) return 0;
    return (rows.first['lacis'] as num).toDouble();
  }

  Future<ShopDayView> getDay(String date) async {
    final db = await _service.database;
    final rows = await db.query('shop_days', where: 'date = ?', whereArgs: [date], limit: 1);
    final expenses = await _sum(db, 'shop_expenses', 'date = ?', [date]);
    final goods = await _sum(db, 'shop_goods', 'date = ?', [date]);
    final prev = await prevLacisBefore(date);
    if (rows.isEmpty) {
      return ShopDayView(
        date: date,
        exists: false,
        lacisToday: 0,
        worker: 0,
        dailyProfit: 0,
        expensesTotal: expenses,
        goodsTotal: goods,
        prevLacis: prev,
        net: ProfitCalculator.netProfit(
          lacisToday: 0,
          worker: 0,
          expensesTotal: expenses,
          goodsTotal: goods,
          dailyProfit: 0,
          prevLacis: prev,
        ),
      );
    }
    final row = rows.first;
    final lacis = (row['lacis'] as num).toDouble();
    final worker = (row['worker'] as num).toDouble();
    final profit = (row['daily_profit'] as num).toDouble();
    return ShopDayView(
      date: date,
      exists: true,
      lacisToday: lacis,
      worker: worker,
      dailyProfit: profit,
      expensesTotal: expenses,
      goodsTotal: goods,
      prevLacis: prev,
      net: ProfitCalculator.netProfit(
        lacisToday: lacis,
        worker: worker,
        expensesTotal: expenses,
        goodsTotal: goods,
        dailyProfit: profit,
        prevLacis: prev,
      ),
    );
  }

  /// حفظ يوم المحل — يلغي أي تحويل «محل ← بيت» سابق لنفس اليوم ويعيد حسابه (لا تكرار أبداً)
  Future<void> saveDay({
    required String date,
    required num lacisToday,
    required num worker,
    required num dailyProfit,
  }) async {
    final lacis = lacisToday.toDouble();
    final wrk = worker.toDouble();
    final profit = dailyProfit.toDouble();
    if (!lacis.isFinite || !wrk.isFinite || !profit.isFinite) {
      throw const HesabatiException('قيم غير صالحة');
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      final existing = await txn.query('shop_days', columns: ['date'], where: 'date = ?', whereArgs: [date], limit: 1);
      final now = DateTime.now().toIso8601String();
      if (existing.isEmpty) {
        await txn.insert('shop_days', {
          'date': date,
          'lacis': lacis,
          'worker': wrk,
          'daily_profit': profit,
          'created_at': now,
          'updated_at': now,
        });
      } else {
        await txn.update(
          'shop_days',
          {'lacis': lacis, 'worker': wrk, 'daily_profit': profit, 'updated_at': now},
          where: 'date = ?',
          whereArgs: [date],
        );
      }
      await _service.audit(txn, 'shop_days', existing.isEmpty ? 'create' : 'update',
          'date=$date lacis=$lacis worker=$wrk profit=$profit');

      // مزامنة التحويل التلقائي من الربح اليومي إلى صندوق البيت
      await txn.delete('transfers', where: "kind = 'shop_to_home' AND date = ?", whereArgs: [date]);
      if (profit != 0) {
        await txn.insert('transfers', {
          'kind': 'shop_to_home',
          'date': date,
          'amount': profit,
          'note': null,
          'created_at': now,
        });
        await _service.audit(txn, 'transfers', 'upsert', 'shop_to_home $date amount=$profit');
      }
    });
  }

  Future<void> addExpense(String date, num amount, String? note) =>
      _addEntry('shop_expenses', date, amount, note);

  Future<void> addGoods(String date, num amount, String? note) =>
      _addEntry('shop_goods', date, amount, note);

  Future<void> _addEntry(String table, String date, num amount, String? note) async {
    final value = amount.toDouble();
    if (!value.isFinite || value <= 0) {
      throw const HesabatiException('المبلغ يجب أن يكون أكبر من الصفر');
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      await txn.insert(table, {
        'date': date,
        'amount': value,
        'note': note == null || note.trim().isEmpty ? null : note.trim(),
        'created_at': DateTime.now().toIso8601String(),
      });
      await _service.audit(txn, table, 'insert', 'date=$date amount=$value');
    });
  }

  Future<List<LedgerEntry>> expensesFor(String date) => _entriesFor('shop_expenses', date);
  Future<List<LedgerEntry>> goodsFor(String date) => _entriesFor('shop_goods', date);

  Future<List<LedgerEntry>> _entriesFor(String table, String date) async {
    final db = await _service.database;
    final rows = await db.query(table, where: 'date = ?', whereArgs: [date], orderBy: 'id ASC');
    return rows.map(LedgerEntry.fromRow).toList();
  }
}
