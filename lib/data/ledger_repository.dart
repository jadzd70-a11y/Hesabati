import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'shop_repository.dart';

/// عرض يوم البيت — الرصيد الافتتاحي، مصادر الدخل، المصاريف، والأرصدة المرتبطة
class HomeDayView {
  final String date;
  final double prevBalance;
  final double fromShop;
  final double otherIncome;
  final double expenses;
  final double purchases;
  final double deposits;
  final double withdrawals;
  final double savingsIn;
  final double savingsOut;
  final double totalIncome;
  final double remaining;

  const HomeDayView({
    required this.date,
    required this.prevBalance,
    required this.fromShop,
    required this.otherIncome,
    required this.expenses,
    required this.purchases,
    required this.deposits,
    required this.withdrawals,
    required this.savingsIn,
    required this.savingsOut,
    required this.totalIncome,
    required this.remaining,
  });
}

/// عملية موحّدة للعرض في «آخر العمليات» والمنتظرة
/// الاصطلاح: المبلغ موجب = دخل/وارد، سالب = مصروف/صادر (بالنسبة للصندوق المتعلق)
class OpEntry {
  final String kind;
  final String date;
  final String? note;
  final double amount;
  final String? createdAt;
  const OpEntry({required this.kind, required this.date, this.note, required this.amount, this.createdAt});
}

/// دفتر البيت والبنك والمدخرات — المصدر الواحد لكل الأرصدة
/// التحويلات بين الصناديق داخل transfers
class LedgerRepository {
  final DatabaseService _service;
  LedgerRepository(this._service);

  // ---------- أدوات داخلية ----------

  Future<double> _sumTable(DatabaseExecutor db, String table, {String? on, String? before}) async {
    final (where, args) = _dateFilter(on, before);
    final rows = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS s FROM $table${where == null ? '' : ' WHERE $where'}',
      args,
    );
    return (rows.first['s'] as num).toDouble();
  }

  Future<double> _sumTransfers(DatabaseExecutor db, List<String> kinds, {String? on, String? before}) async {
    final (dateWhere, args) = _dateFilter(on, before);
    final inList = kinds.map((_) => '?').join(', ');
    final where = StringBuffer('kind IN ($inList)');
    if (dateWhere != null) where.write(' AND $dateWhere');
    final rows = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS s FROM transfers WHERE $where',
      [...kinds, ...args],
    );
    return (rows.first['s'] as num).toDouble();
  }

  Future<double> _opening(DatabaseExecutor db, String box) async {
    final rows = await db.query('openings', columns: ['amount'], where: 'box = ?', whereArgs: [box], limit: 1);
    if (rows.isEmpty) return 0;
    return (rows.first['amount'] as num).toDouble();
  }

  (String?, List<Object?>) _dateFilter(String? on, String? before) {
    if (on != null) return ('date = ?', [on]);
    if (before != null) return ('date < ?', [before]);
    return (null, []);
  }

  Future<double> _homeBalanceEx(DatabaseExecutor db, {String? before}) async {
    final opening = await _opening(db, 'home');
    final shopToHome = await _sumTransfers(db, ['shop_to_home'], before: before);
    final income = await _sumTable(db, 'home_income', before: before);
    final expenses = await _sumTable(db, 'home_expenses', before: before);
    final purchases = await _sumTable(db, 'home_purchases', before: before);
    final deposits = await _sumTransfers(db, ['home_to_bank'], before: before);
    final withdrawals = await _sumTransfers(db, ['bank_to_home'], before: before);
    final sIn = await _sumTransfers(db, ['home_to_savings'], before: before);
    final sOut = await _sumTransfers(db, ['savings_to_home'], before: before);
    return opening + shopToHome + income - expenses - purchases - deposits + withdrawals - sIn + sOut;
  }

  Future<double> _bankBalanceEx(DatabaseExecutor db, {String? before}) async {
    final opening = await _opening(db, 'bank');
    final deposits = await _sumTransfers(db, ['home_to_bank'], before: before);
    final withdrawals = await _sumTransfers(db, ['bank_to_home'], before: before);
    final settlements = await _sumTransfers(db, ['pending_settle'], before: before);
    return opening + deposits - withdrawals + settlements;
  }

  Future<double> _savingsBalanceEx(DatabaseExecutor db, {String? before}) async {
    final opening = await _opening(db, 'savings');
    final sIn = await _sumTransfers(db, ['home_to_savings'], before: before);
    final sOut = await _sumTransfers(db, ['savings_to_home'], before: before);
    return opening + sIn - sOut;
  }

  Future<double> _pendingBalanceEx(DatabaseExecutor db, {String? before}) async {
    final added = await _sumTransfers(db, ['pending_in'], before: before);
    final settled = await _sumTransfers(db, ['pending_settle'], before: before);
    return added - settled;
  }

  void _checkAmount(num amount) {
    final value = amount.toDouble();
    if (!value.isFinite || value <= 0) {
      throw const HesabatiException('المبلغ يجب أن يكون أكبر من الصفر');
    }
  }

  Future<void> _insertTransfer(DatabaseExecutor db, String kind, String date, double value, String? note) async {
    await db.insert('transfers', {
      'kind': kind,
      'date': date,
      'amount': value,
      'note': note == null || note.trim().isEmpty ? null : note.trim(),
      'created_at': DateTime.now().toIso8601String(),
    });
    await _service.audit(db, 'transfers', 'insert', '$kind $date amount=$value');
  }

  // ---------- الأرصدة ----------

  Future<double> homeBalance() async {
    final db = await _service.database;
    return _homeBalanceEx(db);
  }

  Future<double> bankBalance() async {
    final db = await _service.database;
    return _bankBalanceEx(db);
  }

  Future<double> savingsBalance() async {
    final db = await _service.database;
    return _savingsBalanceEx(db);
  }

  Future<double> pendingBalance() async {
    final db = await _service.database;
    return _pendingBalanceEx(db);
  }

  Future<HomeDayView> homeDayView(String date) async {
    final db = await _service.database;
    final prev = await _homeBalanceEx(db, before: date);
    final fromShop = await _sumTransfers(db, ['shop_to_home'], on: date);
    final otherIncome = await _sumTable(db, 'home_income', on: date);
    final expenses = await _sumTable(db, 'home_expenses', on: date);
    final purchases = await _sumTable(db, 'home_purchases', on: date);
    final deposits = await _sumTransfers(db, ['home_to_bank'], on: date);
    final withdrawals = await _sumTransfers(db, ['bank_to_home'], on: date);
    final sIn = await _sumTransfers(db, ['home_to_savings'], on: date);
    final sOut = await _sumTransfers(db, ['savings_to_home'], on: date);
    final totalIncome = fromShop + otherIncome;
    final remaining = prev + totalIncome - expenses - purchases - deposits - sIn + withdrawals + sOut;
    return HomeDayView(
      date: date,
      prevBalance: prev,
      fromShop: fromShop,
      otherIncome: otherIncome,
      expenses: expenses,
      purchases: purchases,
      deposits: deposits,
      withdrawals: withdrawals,
      savingsIn: sIn,
      savingsOut: sOut,
      totalIncome: totalIncome,
      remaining: remaining,
    );
  }

  // ---------- قوائم اليوم ----------

  Future<List<LedgerEntry>> homeIncomeFor(String date) => _entriesFor('home_income', date);
  Future<List<LedgerEntry>> homeExpensesFor(String date) => _entriesFor('home_expenses', date);
  Future<List<LedgerEntry>> homePurchasesFor(String date) => _entriesFor('home_purchases', date);

  Future<List<LedgerEntry>> savingsMovesFor(String date) async {
    final db = await _service.database;
    final rows = await db.query(
      'transfers',
      where: "kind IN ('home_to_savings', 'savings_to_home') AND date = ?",
      whereArgs: [date],
      orderBy: 'id ASC',
    );
    return rows
        .map((r) => LedgerEntry(
              id: r['id'] as int?,
              date: r['date'] as String,
              amount: (r['amount'] as num).toDouble(),
              note: r['note'] as String?,
            ))
        .toList();
  }

  Future<List<LedgerEntry>> _entriesFor(String table, String date) async {
    final db = await _service.database;
    final rows = await db.query(table, where: 'date = ?', whereArgs: [date], orderBy: 'id ASC');
    return rows.map(LedgerEntry.fromRow).toList();
  }

  // ---------- عمليات الإدخال ----------

  Future<void> addHomeOtherIncome(String date, num amount, String? note) =>
      _addRow('home_income', date, amount, note);
  Future<void> addHomeExpense(String date, num amount, String? note) =>
      _addRow('home_expenses', date, amount, note);
  Future<void> addHomePurchase(String date, num amount, String? note) =>
      _addRow('home_purchases', date, amount, note);

  Future<void> _addRow(String table, String date, num amount, String? note) async {
    _checkAmount(amount);
    final db = await _service.database;
    await db.transaction((txn) async {
      await txn.insert(table, {
        'date': date,
        'amount': amount.toDouble(),
        'note': note == null || note.trim().isEmpty ? null : note.trim(),
        'created_at': DateTime.now().toIso8601String(),
      });
      await _service.audit(txn, table, 'insert', 'date=$date amount=$amount');
    });
  }

  Future<void> bankDeposit({required String date, required num amount, String? note}) async {
    _checkAmount(amount);
    final value = amount.toDouble();
    final db = await _service.database;
    await db.transaction((txn) async {
      final home = await _homeBalanceEx(txn);
      if (home < value) {
        throw HesabatiException('رصيد الصندوق غير كافٍ — المتوفر ${home.toStringAsFixed(2)} DH');
      }
      await _insertTransfer(txn, 'home_to_bank', date, value, note);
    });
  }

  Future<void> bankWithdrawal({required String date, required num amount, String? note}) async {
    _checkAmount(amount);
    final value = amount.toDouble();
    final db = await _service.database;
    await db.transaction((txn) async {
      final bank = await _bankBalanceEx(txn);
      if (bank < value) {
        throw HesabatiException('رصيد البنك غير كافٍ — المتوفر ${bank.toStringAsFixed(2)} DH');
      }
      await _insertTransfer(txn, 'bank_to_home', date, value, note);
    });
  }

  Future<void> savingsDeposit({required String date, required num amount, String? note}) async {
    _checkAmount(amount);
    final value = amount.toDouble();
    final db = await _service.database;
    await db.transaction((txn) async {
      final home = await _homeBalanceEx(txn);
      if (home < value) {
        throw HesabatiException('رصيد الصندوق غير كافٍ — المتوفر ${home.toStringAsFixed(2)} DH');
      }
      await _insertTransfer(txn, 'home_to_savings', date, value, note);
    });
  }

  Future<void> savingsWithdraw({required String date, required num amount, String? note}) async {
    _checkAmount(amount);
    final value = amount.toDouble();
    final db = await _service.database;
    await db.transaction((txn) async {
      final savings = await _savingsBalanceEx(txn);
      if (savings < value) {
        throw HesabatiException('رصيد المدخرات غير كافٍ — المتوفر ${savings.toStringAsFixed(2)} DH');
      }
      await _insertTransfer(txn, 'savings_to_home', date, value, note);
    });
  }

  Future<void> pendingAdd({required String date, required num amount, String? note}) async {
    _checkAmount(amount);
    final value = amount.toDouble();
    final db = await _service.database;
    await db.transaction((txn) async {
      await _insertTransfer(txn, 'pending_in', date, value, note);
    });
  }

  Future<void> pendingSettle({required String date, required num amount, String? note}) async {
    _checkAmount(amount);
    final value = amount.toDouble();
    final db = await _service.database;
    await db.transaction((txn) async {
      final pending = await _pendingBalanceEx(txn);
      if (pending < value) {
        throw HesabatiException('المبلغ أكبر من المنتظر — المتوفر ${pending.toStringAsFixed(2)} DH');
      }
      await _insertTransfer(txn, 'pending_settle', date, value, note);
    });
  }

  // ---------- الأرصدة الافتتاحية ----------

  Future<void> setOpening(String box, num amount) async {
    if (!const ['home', 'bank', 'savings'].contains(box)) {
      throw HesabatiException('صندوق غير معروف: $box');
    }
    final value = amount.toDouble();
    if (!value.isFinite || value < 0) {
      throw const HesabatiException('الرصيد الافتتاحي يجب أن يكون رقماً موجباً');
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      await txn.insert(
        'openings',
        {'box': box, 'amount': value},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _service.audit(txn, 'openings', 'set', '$box=$value');
    });
  }

  // ---------- آخر العمليات ----------

  /// كل العمليات موحّدة ومرتبة من الأحدث — للعرض في لوحة القيادة
  Future<List<OpEntry>> recentOperations({int limit = 6}) async {
    final db = await _service.database;
    final ops = <OpEntry>[];

    const transferKinds = <String, (String, double Function(double))>{
      'shop_to_home': ('shop_profit', _identity),
      'home_to_bank': ('bank_deposit', _negate),
      'bank_to_home': ('bank_withdrawal', _identity),
      'pending_settle': ('pending_settle', _identity),
      'home_to_savings': ('home_to_savings', _negate),
      'savings_to_home': ('savings_to_home', _identity),
      'pending_in': ('pending_in', _identity),
    };
    final transferRows = await db.query('transfers', orderBy: 'id DESC');
    for (final row in transferRows) {
      final kind = row['kind'] as String;
      final mapped = transferKinds[kind];
      if (mapped == null) continue;
      final sign = mapped.$2;
      ops.add(OpEntry(
        kind: mapped.$1,
        date: row['date'] as String,
        note: row['note'] as String?,
        amount: sign((row['amount'] as num).toDouble()),
        createdAt: row['created_at'] as String?,
      ));
    }

    await _appendTableOps(db, ops, 'home_income', 'home_income', _identity);
    await _appendTableOps(db, ops, 'home_expenses', 'home_expense', _negate);
    await _appendTableOps(db, ops, 'home_purchases', 'home_purchase', _negate);
    await _appendTableOps(db, ops, 'shop_expenses', 'shop_expense', _negate);
    await _appendTableOps(db, ops, 'shop_goods', 'shop_goods', _negate);

    ops.sort((a, b) => (b.createdAt ?? '').compareTo(a.createdAt ?? ''));
    if (ops.length > limit) return ops.sublist(0, limit);
    return ops;
  }

  /// حركات المنتظر (TPE) — مضاف موجب / تسوية سالب، للعرض في شاشة البنك
  Future<List<OpEntry>> pendingOpsFor({int limit = 8}) async {
    final db = await _service.database;
    final rows = await db.query(
      'transfers',
      where: "kind IN ('pending_in', 'pending_settle')",
      orderBy: 'id DESC',
      limit: limit,
    );
    return rows.map((row) {
      final kind = row['kind'] as String;
      final amount = (row['amount'] as num).toDouble();
      return OpEntry(
        kind: kind == 'pending_in' ? 'pending_in' : 'pending_settle',
        date: row['date'] as String,
        note: row['note'] as String?,
        amount: kind == 'pending_in' ? amount : -amount,
        createdAt: row['created_at'] as String?,
      );
    }).toList();
  }

  Future<void> _appendTableOps(
    DatabaseExecutor db,
    List<OpEntry> ops,
    String table,
    String kind,
    double Function(double) sign,
  ) async {
    final rows = await db.query(table, orderBy: 'id DESC');
    for (final row in rows) {
      ops.add(OpEntry(
        kind: kind,
        date: row['date'] as String,
        note: row['note'] as String?,
        amount: sign((row['amount'] as num).toDouble()),
        createdAt: row['created_at'] as String?,
      ));
    }
  }
}

double _identity(double v) => v;
double _negate(double v) => -v;
