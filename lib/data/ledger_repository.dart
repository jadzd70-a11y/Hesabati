import 'package:sqflite/sqflite.dart';

import '../core/ids.dart';

import '../sync/op_log.dart';
import '../sync/op_recorder.dart';
import 'app_database.dart';
import 'shop_repository.dart';

/// وجهة السحب من البنك — تُربط تلقائياً دون تكرار الحسابات
enum BankWithdrawTarget { homeBox, goods, expenses }

/// قيد عملية بنكية مفصّل لسجل البنك
class BankOpEntry {
  final int? id;
  final String kind;
  final String date;
  final double amount;
  final double signedAmount;
  final String? note;
  final String? createdAt;

  const BankOpEntry({
    this.id,
    required this.kind,
    required this.date,
    required this.amount,
    required this.signedAmount,
    this.note,
    this.createdAt,
  });
}

/// عرض يوم البيت — الرصيد الافتتاحي، مصادر الدخل، المصاريف، السلع، والأرصدة المرتبطة
class HomeDayView {
  final String date;
  final double prevBalance;
  final double fromShop;
  final double otherIncome;
  final double expenses;
  final double bankExpenses;
  final double purchases;
  final double goods;
  final double homeGoodsCash;
  final double bankGoods;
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
    this.bankExpenses = 0,
    required this.purchases,
    this.goods = 0,
    this.homeGoodsCash = 0,
    this.bankGoods = 0,
    required this.deposits,
    required this.withdrawals,
    required this.savingsIn,
    required this.savingsOut,
    required this.totalIncome,
    required this.remaining,
  });

  double get totalExpenses => expenses + bankExpenses;

  /// مداخيل البيت غير التحويلية (مداخيل أخرى).
  double get incomesTotal => otherIncome;

  /// كل ما دخل صندوق البيت من تحويلات داخلية (محل/بنك/مدخرات).
  double get transfersIn => fromShop + withdrawals + savingsOut;

  /// كل ما خرج من صندوق البيت إلى صناديق أخرى (بنك/مدخرات).
  double get transfersOut => deposits + savingsIn;

  /// مصاريف البيت النقدية (بدون ما دُفع مباشرة من البنك).
  double get cashExpenses => expenses + purchases + homeGoodsCash;

  /// رصيد نهاية اليوم المختار (نفس معادلة `remaining`).
  double get endBalance => remaining;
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

  /// كاتب سجل العمليات — يكتب في `_ops`/`_history` فقط، ولا يمسّ أي مبلغ.
  final OpRecorder _recorder = OpRecorder();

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
    final homeGoods = await _sumTable(db, 'home_goods', before: before);
    final deposits = await _sumTransfers(db, ['home_to_bank'], before: before);
    final withdrawals = await _sumTransfers(db, ['bank_to_home'], before: before);
    final sIn = await _sumTransfers(db, ['home_to_savings'], before: before);
    final sOut = await _sumTransfers(db, ['savings_to_home'], before: before);
    return opening + shopToHome + income - expenses - purchases - homeGoods - deposits + withdrawals - sIn + sOut;
  }

  Future<double> _bankBalanceEx(DatabaseExecutor db, {String? before}) async {
    final opening = await _opening(db, 'bank');
    final deposits = await _sumTransfers(db, ['home_to_bank'], before: before);
    final withdrawals = await _sumTransfers(
      db,
      ['bank_to_home', 'bank_to_goods', 'bank_to_expenses'],
      before: before,
    );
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
    final uid = uuidV4();
    final row = <String, Object?>{
      'uuid': uid,
      'kind': kind,
      'date': date,
      'amount': value,
      'note': note == null || note.trim().isEmpty ? null : note.trim(),
      'created_at': DateTime.now().toIso8601String(),
    };
    await db.insert('transfers', row);
    await _service.audit(db, 'transfers', 'insert', '$kind $date amount=$value');
    await _recorder.record(
      db,
      entity: 'transfers',
      entityKey: uid,
      type: OpType.insert,
      after: row,
    );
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

  /// رصيد صندوق البيت **حتى نهاية** التاريخ المعطى (شامل عمليات ذلك اليوم).
  ///
  /// لا يُنشئ ولا يعدّل أي سجل؛ مجرد قراءة تاريخية. ويُستعمل للتحقق من أن
  /// رصيد نهاية اليوم في صفحة البيت مطابق للرصيد التراكمي والتقارير.
  Future<double> homeBalanceOn(String date) async {
    final db = await _service.database;
    final d = DateTime.tryParse(date);
    if (d == null) return _homeBalanceEx(db);
    final next = DateTime(d.year, d.month, d.day).add(const Duration(days: 1));
    final nextIso = '${next.year.toString().padLeft(4, '0')}-'
        '${next.month.toString().padLeft(2, '0')}-'
        '${next.day.toString().padLeft(2, '0')}';
    return _homeBalanceEx(db, before: nextIso);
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
    final bankExpenses = await _sumTransfers(db, ['bank_to_expenses'], on: date);
    final purchases = await _sumTable(db, 'home_purchases', on: date);
    final homeGoodsCash = await _sumTable(db, 'home_goods', on: date);
    final bankGoods = await _sumTransfers(db, ['bank_to_goods'], on: date);
    final deposits = await _sumTransfers(db, ['home_to_bank'], on: date);
    final withdrawals = await _sumTransfers(db, ['bank_to_home'], on: date);
    final sIn = await _sumTransfers(db, ['home_to_savings'], on: date);
    final sOut = await _sumTransfers(db, ['savings_to_home'], on: date);
    final totalIncome = fromShop + otherIncome;
    final remaining = prev + totalIncome - expenses - purchases - homeGoodsCash - deposits - sIn + withdrawals + sOut;
    return HomeDayView(
      date: date,
      prevBalance: prev,
      fromShop: fromShop,
      otherIncome: otherIncome,
      expenses: expenses,
      bankExpenses: bankExpenses,
      purchases: purchases,
      goods: homeGoodsCash + bankGoods,
      homeGoodsCash: homeGoodsCash,
      bankGoods: bankGoods,
      deposits: deposits,
      withdrawals: withdrawals,
      savingsIn: sIn,
      savingsOut: sOut,
      totalIncome: totalIncome,
      remaining: remaining,
    );
  }

  // ---------- قوائم اليوم ----------

  Future<List<LedgerEntry>> homeIncomeFor(String date) => _entriesFor('home_income', date, source: 'home');
  Future<List<LedgerEntry>> homeExpensesFor(String date) => _entriesFor('home_expenses', date, source: 'home');
  Future<List<LedgerEntry>> homePurchasesFor(String date) => _entriesFor('home_purchases', date, source: 'home');

  /// كل مصروفات البيت لليوم (نقداً من الصندوق + المسحوبة مباشرة من البنك)
  Future<List<LedgerEntry>> homeExpensesAllFor(String date) async {
    final cash = await _entriesFor('home_expenses', date, source: 'home');
    final fromBank = await _transferEntriesFor(date, 'bank_to_expenses', source: 'bank');
    return [...cash, ...fromBank];
  }

  /// كل سلع البيت لليوم (من صندوق البيت + المسحوبة مباشرة من البنك)
  Future<List<LedgerEntry>> homeGoodsFor(String date) async {
    final cash = await _entriesFor('home_goods', date, source: 'home');
    final fromBank = await _transferEntriesFor(date, 'bank_to_goods', source: 'bank');
    return [...cash, ...fromBank];
  }

  Future<List<LedgerEntry>> _transferEntriesFor(String date, String kind, {required String source}) async {
    final db = await _service.database;
    final rows = await db.query(
      'transfers',
      where: 'kind = ? AND date = ?',
      whereArgs: [kind, date],
      orderBy: 'id ASC',
    );
    return rows.map((r) => LedgerEntry.fromRow(r, source: source)).toList();
  }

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
              source: r['kind'] as String?,
            ))
        .toList();
  }

  Future<List<LedgerEntry>> _entriesFor(String table, String date, {String? source}) async {
    final db = await _service.database;
    final rows = await db.query(table, where: 'date = ?', whereArgs: [date], orderBy: 'id ASC');
    return rows.map((r) => LedgerEntry.fromRow(r, source: source)).toList();
  }

  // ---------- عمليات الإدخال والتعديل ----------

  Future<void> addHomeOtherIncome(String date, num amount, String? note) =>
      _addRow('home_income', date, amount, note);
  Future<void> addHomeExpense(String date, num amount, String? note) =>
      _addRow('home_expenses', date, amount, note);
  Future<void> addHomePurchase(String date, num amount, String? note) =>
      _addRow('home_purchases', date, amount, note);
  Future<void> addHomeGoods(String date, num amount, String? note) =>
      _addRow('home_goods', date, amount, note);

  Future<void> updateHomeOtherIncome(int id, num amount, String? note) =>
      _updateRow('home_income', id, amount, note);
  Future<void> deleteHomeOtherIncome(int id) =>
      _deleteRow('home_income', id);

  Future<void> updateHomeExpense(int id, num amount, String? note) =>
      _updateRow('home_expenses', id, amount, note);
  Future<void> deleteHomeExpense(int id) =>
      _deleteRow('home_expenses', id);

  Future<void> updateHomePurchase(int id, num amount, String? note) =>
      _updateRow('home_purchases', id, amount, note);
  Future<void> deleteHomePurchase(int id) =>
      _deleteRow('home_purchases', id);

  Future<void> updateHomeGoods(int id, num amount, String? note) =>
      _updateRow('home_goods', id, amount, note);
  Future<void> deleteHomeGoods(int id) =>
      _deleteRow('home_goods', id);

  Future<void> updateTransferEntry(int id, num amount, String? note) async {
    _checkAmount(amount);
    final value = amount.toDouble();
    final db = await _service.database;
    await db.transaction((txn) async {
      final rows = await txn.query('transfers', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) return;
      final oldAmount = (rows.first['amount'] as num).toDouble();
      final kind = rows.first['kind'] as String;
      if (const ['bank_to_home', 'bank_to_goods', 'bank_to_expenses'].contains(kind)) {
        final bank = await _bankBalanceEx(txn);
        if (bank + oldAmount < value) {
          throw HesabatiException('رصيد البنك غير كافٍ — المتوفر ${(bank + oldAmount).toStringAsFixed(2)} DH');
        }
      } else if (const ['home_to_bank', 'home_to_savings'].contains(kind)) {
        final home = await _homeBalanceEx(txn);
        if (home + oldAmount < value) {
          throw HesabatiException('رصيد الصندوق غير كافٍ — المتوفر ${(home + oldAmount).toStringAsFixed(2)} DH');
        }
      }
      final cleanNote = note == null || note.trim().isEmpty ? null : note.trim();
      await txn.update(
        'transfers',
        {'amount': value, 'note': cleanNote},
        where: 'id = ?',
        whereArgs: [id],
      );
      await _service.audit(txn, 'transfers', 'update', 'id=$id kind=$kind amount=$value');
      // كان هذا الموضع بلا سجل مزامنة ⇒ تعديل التحويل يبقى على هذا الجهاز فقط.
      final beforeTransfer = Map<String, Object?>.from(rows.first);
      final transferUuid = (beforeTransfer['uuid'] as String?)?.trim();
      await _recorder.record(
        txn,
        entity: 'transfers',
        entityKey: (transferUuid == null || transferUuid.isEmpty) ? 'id:$id' : transferUuid,
        type: OpType.update,
        before: beforeTransfer,
        after: <String, Object?>{...beforeTransfer, 'amount': value, 'note': cleanNote},
      );
    });
  }

  Future<void> deleteTransferEntry(int id) async {
    final db = await _service.database;
    await db.transaction((txn) async {
      final rows = await txn.query('transfers', where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) return;
      final before = Map<String, Object?>.from(rows.first);
      await txn.delete('transfers', where: 'id = ?', whereArgs: [id]);
      await _service.audit(txn, 'transfers', 'delete', 'id=$id');
      // الحذف بلا عملية مزامنة كان يعني عودة الصف من السحابة بعد إعادة التثبيت.
      final uuid = (before['uuid'] as String?)?.trim();
      await _recorder.record(
        txn,
        entity: 'transfers',
        entityKey: (uuid == null || uuid.isEmpty) ? 'id:$id' : uuid,
        type: OpType.delete,
        before: before,
      );
    });
  }

  Future<void> _addRow(String table, String date, num amount, String? note) async {
    _checkAmount(amount);
    final db = await _service.database;
    final uid = uuidV4();
    final row = <String, Object?>{
      'uuid': uid,
      'date': date,
      'amount': amount.toDouble(),
      'note': note == null || note.trim().isEmpty ? null : note.trim(),
      'created_at': DateTime.now().toIso8601String(),
    };
    await db.transaction((txn) async {
      await txn.insert(table, row);
      await _service.audit(txn, table, 'insert', 'date=$date amount=$amount');
      await _recorder.record(
        txn,
        entity: table,
        entityKey: uid,
        type: OpType.insert,
        after: row,
      );
    });
  }

  Future<void> _updateRow(String table, int id, num amount, String? note) async {
    _checkAmount(amount);
    final value = amount.toDouble();
    final db = await _service.database;
    final cleanNote = note == null || note.trim().isEmpty ? null : note.trim();
    await db.transaction((txn) async {
      final before = await txn.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
      await txn.update(
        table,
        {'amount': value, 'note': cleanNote},
        where: 'id = ?',
        whereArgs: [id],
      );
      await _service.audit(txn, table, 'update', 'id=$id amount=$value');
      if (before.isNotEmpty) {
        final row = before.first;
        await _recorder.record(
          txn,
          entity: table,
          entityKey: (row['uuid'] as String?) ?? 'id:$id',
          type: OpType.update,
          before: row,
          after: <String, Object?>{...row, 'amount': value, 'note': cleanNote},
        );
      }
    });
  }

  Future<void> _deleteRow(String table, int id) async {
    final db = await _service.database;
    await db.transaction((txn) async {
      final before = await txn.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
      await txn.delete(table, where: 'id = ?', whereArgs: [id]);
      await _service.audit(txn, table, 'delete', 'id=$id');
      if (before.isNotEmpty) {
        await _recorder.record(
          txn,
          entity: table,
          entityKey: (before.first['uuid'] as String?) ?? 'id:$id',
          type: OpType.delete,
          before: before.first,
        );
      }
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

  /// إيداع مدخول جديد **مباشرة في البنك** (مثال: أداء بنكي لعملية ترقيم).
  ///
  /// يُسجَّل الدخل مرة واحدة في البيت، ثم يُنقل داخلياً إلى البنك — فالتحويل
  /// ليس دخلاً جديداً، والبنك يرتفع بالمبلغ، والدخل لا يُحتسب مرتين.
  /// تُستعمل من وضع التجربة فقط.
  Future<void> depositIncomeToBank({
    required String date,
    required num amount,
    String? note,
  }) async {
    _checkAmount(amount);
    final value = amount.toDouble();
    final db = await _service.database;
    await db.transaction((txn) async {
      final uid = uuidV4();
      final cleanNote = note == null || note.trim().isEmpty ? null : note.trim();
      final row = <String, Object?>{
        'uuid': uid,
        'date': date,
        'amount': value,
        'note': cleanNote,
        'created_at': DateTime.now().toIso8601String(),
      };
      await txn.insert('home_income', row);
      await _service.audit(txn, 'home_income', 'insert', 'plate bank $date amount=$value');
      await _recorder.record(txn,
          entity: 'home_income', entityKey: uid, type: OpType.insert, after: row);
      await _insertTransfer(txn, 'home_to_bank', date, value, cleanNote);
    });
  }

  Future<void> bankWithdrawal({
    required String date,
    required num amount,
    String? note,
    BankWithdrawTarget target = BankWithdrawTarget.homeBox,
  }) async {
    _checkAmount(amount);
    final value = amount.toDouble();
    final kind = switch (target) {
      BankWithdrawTarget.homeBox => 'bank_to_home',
      BankWithdrawTarget.goods => 'bank_to_goods',
      BankWithdrawTarget.expenses => 'bank_to_expenses',
    };
    final db = await _service.database;
    await db.transaction((txn) async {
      final bank = await _bankBalanceEx(txn);
      if (bank < value) {
        throw HesabatiException('رصيد البنك غير كافٍ — المتوفر ${bank.toStringAsFixed(2)} DH');
      }
      await _insertTransfer(txn, kind, date, value, note);
    });
  }

  /// سجل العمليات البنكية مع التاريخ والمبلغ ونوع العملية
  Future<List<BankOpEntry>> bankOperations({int limit = 40, String? onDate}) async {
    final db = await _service.database;
    const kinds = ['home_to_bank', 'bank_to_home', 'bank_to_goods', 'bank_to_expenses', 'pending_settle'];
    final inList = kinds.map((_) => '?').join(', ');
    final where = onDate == null ? 'kind IN ($inList)' : 'kind IN ($inList) AND date = ?';
    final args = onDate == null ? kinds : [...kinds, onDate];
    final rows = await db.query(
      'transfers',
      where: where,
      whereArgs: args,
      orderBy: 'date DESC, id DESC',
      limit: limit,
    );
    return rows.map((row) {
      final kind = row['kind'] as String;
      final amount = (row['amount'] as num).toDouble();
      final isInflow = kind == 'home_to_bank' || kind == 'pending_settle';
      return BankOpEntry(
        id: row['id'] as int?,
        kind: kind,
        date: row['date'] as String,
        amount: amount,
        signedAmount: isInflow ? amount : -amount,
        note: row['note'] as String?,
        createdAt: row['created_at'] as String?,
      );
    }).toList();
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

  Future<double> getOpening(String box) async {
    final db = await _service.database;
    return _opening(db, box);
  }

  Future<String?> getOpeningStartDate() async {
    final db = await _service.database;
    final rows = await db.query('meta', columns: ['value'], where: "key = 'opening_start_date'", limit: 1);
    if (rows.isEmpty) return null;
    final val = rows.first['value'] as String?;
    return (val == null || val.trim().isEmpty) ? null : val.trim();
  }

  Future<void> setOpeningStartDate(String isoStartDate) async {
    final db = await _service.database;
    await db.transaction((txn) async {
      await txn.insert(
        'meta',
        {'key': 'opening_start_date', 'value': isoStartDate.trim()},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _service.audit(txn, 'meta', 'set', 'opening_start_date=${isoStartDate.trim()}');
      // تاريخ بداية التقارير يُزامن: بدونه تختلف التقارير بين الأجهزة.
      await _recorder.record(
        txn,
        entity: 'meta',
        entityKey: 'opening_start_date',
        type: OpType.insert,
        after: <String, Object?>{
          'key': 'opening_start_date',
          'value': isoStartDate.trim(),
        },
      );
    });
  }

  Future<({double shop, double home, double bank, double savings, String? startDate})> allOpenings() async {
    final db = await _service.database;
    final shop = await _opening(db, 'shop');
    final home = await _opening(db, 'home');
    final bank = await _opening(db, 'bank');
    final savings = await _opening(db, 'savings');
    final startRows = await db.query('meta', columns: ['value'], where: "key = 'opening_start_date'", limit: 1);
    final startDate = startRows.isEmpty ? null : startRows.first['value'] as String?;
    return (
      shop: shop,
      home: home,
      bank: bank,
      savings: savings,
      startDate: (startDate == null || startDate.trim().isEmpty) ? null : startDate.trim(),
    );
  }

  /// حفظ كل الأرصدة الافتتاحية وتاريخ بداية الحسابات دفعة واحدة (تُسجل مرة واحدة ويمكن تعديلها دون تكرار)
  Future<void> saveOpeningBalances({
    required num shop,
    required num home,
    required num bank,
    num? savings,
    required String startDate,
  }) async {
    final sVal = shop.toDouble();
    final hVal = home.toDouble();
    final bVal = bank.toDouble();
    final svVal = savings?.toDouble();
    for (final v in [sVal, hVal, bVal, ?svVal]) {
      if (!v.isFinite || v < 0) {
        throw const HesabatiException('الرصيد الافتتاحي يجب أن يكون رقماً موجباً');
      }
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      Future<void> putBox(String box, double amount) async {
        await txn.insert(
          'openings',
          {'box': box, 'amount': amount},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      Future<void> recordOpening(String box, double amount) async {
        await _recorder.record(
          txn,
          entity: 'openings',
          entityKey: box,
          type: OpType.insert,
          after: <String, Object?>{'box': box, 'amount': amount},
        );
      }

      await putBox('shop', sVal);
      await recordOpening('shop', sVal);
      await putBox('home', hVal);
      await recordOpening('home', hVal);
      await putBox('bank', bVal);
      await recordOpening('bank', bVal);
      if (svVal != null) {
        await putBox('savings', svVal);
        await recordOpening('savings', svVal);
      }
      await txn.insert(
        'meta',
        {'key': 'opening_start_date', 'value': startDate.trim()},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await _recorder.record(
        txn,
        entity: 'meta',
        entityKey: 'opening_start_date',
        type: OpType.insert,
        after: <String, Object?>{
          'key': 'opening_start_date',
          'value': startDate.trim(),
        },
      );
      await _service.audit(
        txn,
        'openings',
        'save_all',
        'shop=$sVal home=$hVal bank=$bVal savings=$svVal start=${startDate.trim()}',
      );
    });
  }

  Future<void> setOpening(String box, num amount) async {
    if (!const ['shop', 'home', 'bank', 'savings'].contains(box)) {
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
      await _recorder.record(
        txn,
        entity: 'openings',
        entityKey: box,
        type: OpType.insert,
        after: <String, Object?>{'box': box, 'amount': value},
      );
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
      'bank_to_goods': ('bank_to_goods', _negate),
      'bank_to_expenses': ('bank_to_expenses', _negate),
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
    await _appendTableOps(db, ops, 'home_goods', 'home_goods', _negate);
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
