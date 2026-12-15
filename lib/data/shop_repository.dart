import 'package:sqflite/sqflite.dart';

import '../core/ids.dart';
import '../services/profit_calculator.dart';
import '../sync/op_log.dart';
import '../sync/op_recorder.dart';
import 'app_database.dart';

/// قيد مالي عام (مصروف/سلعة/دخل…)
class LedgerEntry {
  final int? id;
  final String date;
  final double amount;
  final String? note;
  final String? source;
  const LedgerEntry({
    this.id,
    required this.date,
    required this.amount,
    this.note,
    this.source,
  });

  factory LedgerEntry.fromRow(Map<String, Object?> row, {String? source}) => LedgerEntry(
        id: row['id'] as int?,
        date: row['date'] as String,
        amount: (row['amount'] as num).toDouble(),
        note: row['note'] as String?,
        source: source,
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

  /// مجموع الكاش المسحوب من صندوق المحل لليوم والمحوَّل إلى صندوق البيت (مستقل تماماً عن مجموع لاكيس اليوم)
  double get cashToday => dailyProfit;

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
  /// كاتب سجل العمليات — يكتب في `_ops`/`_history` فقط.
  final OpRecorder _recorder = OpRecorder();

  final DatabaseService _service;
  ShopRepository(this._service);

  Future<double> _sum(DatabaseExecutor db, String table, [String? where, List<Object?>? args]) async {
    final result = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS s FROM $table${where == null ? '' : ' WHERE $where'}',
      args,
    );
    return (result.first['s'] as num).toDouble();
  }

  Future<double> _shopOpeningEx(DatabaseExecutor db) async {
    final rows = await db.query('openings', columns: ['amount'], where: "box = 'shop'", limit: 1);
    if (rows.isEmpty) return 0;
    return (rows.first['amount'] as num).toDouble();
  }

  Future<double> _prevLacisBeforeEx(DatabaseExecutor db, String date) async {
    final rows = await db.query(
      'shop_days',
      columns: ['lacis'],
      where: 'date < ?',
      whereArgs: [date],
      orderBy: 'date DESC',
      limit: 1,
    );
    if (rows.isEmpty) return _shopOpeningEx(db);
    return (rows.first['lacis'] as num).toDouble();
  }

  /// لاكيس آخر يوم محفوظ قبل التاريخ المعطى (أو الرصيد الافتتاحي للمحل إن لم يوجد يوم سابق)
  Future<double> prevLacisBefore(String date) async {
    final db = await _service.database;
    return _prevLacisBeforeEx(db, date);
  }

  /// رصيد صندوق المحل الحالي (آخر لاكيس محفوظ، أو الرصيد الافتتاحي للمحل)
  Future<double> shopBalance() async {
    final db = await _service.database;
    final rows = await db.query(
      'shop_days',
      columns: ['lacis'],
      orderBy: 'date DESC',
      limit: 1,
    );
    if (rows.isEmpty) return _shopOpeningEx(db);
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

  /// مزامنة تحويل واحد فقط لليوم (`shop_to_home`) في جدول `transfers` دون أي تكرار
  Future<void> _syncShopToHomeTransfer(
    DatabaseExecutor txn, {
    required String date,
    required double cashToday,
    required String now,
    String? note,
  }) async {
    final existing = await txn.query(
      'transfers',
      columns: ['id', 'note'],
      where: "kind = 'shop_to_home' AND date = ?",
      whereArgs: [date],
      orderBy: 'id ASC',
    );
    if (cashToday == 0) {
      if (existing.isNotEmpty) {
        await txn.delete('transfers', where: "kind = 'shop_to_home' AND date = ?", whereArgs: [date]);
        await _service.audit(txn, 'transfers', 'delete', 'shop_to_home $date cleared');
      }
      return;
    }

    if (existing.isEmpty) {
      await txn.insert('transfers', {
        'kind': 'shop_to_home',
        'date': date,
        'amount': cashToday,
        'note': note?.trim().isEmpty == true ? null : note?.trim(),
        'created_at': now,
      });
      await _service.audit(txn, 'transfers', 'upsert', 'shop_to_home $date amount=$cashToday');
      return;
    }

    final keepId = (existing.first['id'] as num).toInt();
    final existingNote = existing.first['note'] as String?;
    final effectiveNote = (note != null && note.trim().isNotEmpty) ? note.trim() : existingNote;

    await txn.update(
      'transfers',
      {
        'amount': cashToday,
        'note': effectiveNote,
      },
      where: 'id = ?',
      whereArgs: [keepId],
    );
    if (existing.length > 1) {
      await txn.delete(
        'transfers',
        where: "kind = 'shop_to_home' AND date = ? AND id != ?",
        whereArgs: [date, keepId],
      );
    }
    await _service.audit(txn, 'transfers', 'upsert', 'shop_to_home $date amount=$cashToday');
  }

  /// حفظ يوم المحل — يلغي أي تحويل «محل ← بيت» سابق لنفس اليوم أو يحدثه (لا تكرار أبداً)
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

      // سجل للمزامنة: يوم المحل مصدر مستقل، والمرآة تُشتق منه ولا تُسجَّل.
      final dayRow = <String, Object?>{
        'date': date,
        'lacis': lacis,
        'worker': wrk,
        'daily_profit': profit,
        'created_at': existing.isEmpty ? now : (existing.first['created_at'] as String? ?? now),
        'updated_at': now,
      };
      await _recorder.record(
        txn,
        entity: 'shop_days',
        entityKey: date,
        type: existing.isEmpty ? OpType.insert : OpType.update,
        before: existing.isEmpty ? null : existing.first,
        after: dayRow,
      );

      await _syncShopToHomeTransfer(txn, date: date, cashToday: profit, now: now);
    });
  }

  /// حفظ أو تعديل «مجموع الكاش اليوم» بشكل مستقل تماماً عن «مجموع لاكيس اليوم»،
  /// مع تحويله مرة واحدة فقط لليوم إلى صندوق البيت (`shop_to_home`) دون أي ازدواجية.
  Future<void> saveCashToday({
    required String date,
    required num cashToday,
    String? note,
  }) async {
    final cash = cashToday.toDouble();
    if (!cash.isFinite || cash < 0) {
      throw const HesabatiException('المبلغ غير صالح');
    }
    final db = await _service.database;
    await db.transaction((txn) async {
      final existing = await txn.query('shop_days', where: 'date = ?', whereArgs: [date], limit: 1);
      final now = DateTime.now().toIso8601String();
      if (existing.isEmpty) {
        await txn.insert('shop_days', {
          'date': date,
          'lacis': 0.0,
          'worker': 0.0,
          'daily_profit': cash,
          'created_at': now,
          'updated_at': now,
        });
      } else {
        await txn.update(
          'shop_days',
          {'daily_profit': cash, 'updated_at': now},
          where: 'date = ?',
          whereArgs: [date],
        );
      }
      await _service.audit(
        txn,
        'shop_days',
        existing.isEmpty ? 'create' : 'update',
        'date=$date cashToday=$cash (independent of lacis)',
      );

      // سجل للمزامنة: «كاش اليوم» جزء من صف اليوم نفسه (daily_profit).
      final dayRow = <String, Object?>{
        'date': date,
        'lacis': existing.isEmpty ? 0.0 : (existing.first['lacis'] as num).toDouble(),
        'worker': existing.isEmpty ? 0.0 : (existing.first['worker'] as num).toDouble(),
        'daily_profit': cash,
        'created_at':
            existing.isEmpty ? now : (existing.first['created_at'] as String? ?? now),
        'updated_at': now,
      };
      await _recorder.record(
        txn,
        entity: 'shop_days',
        entityKey: date,
        type: existing.isEmpty ? OpType.insert : OpType.update,
        before: existing.isEmpty ? null : existing.first,
        after: dayRow,
      );

      await _syncShopToHomeTransfer(txn, date: date, cashToday: cash, now: now, note: note);
    });
  }

  /// تحويل مبلغ من صندوق المحل إلى صندوق البيت:
  /// يخصم من لاكيس المحل ويضيفه للبيت دون تكرار كدخل جديد ودون تضخيم الربح الصافي
  Future<void> transferToHome({
    required String date,
    required num amount,
    String? note,
  }) async {
    final value = amount.toDouble();
    if (!value.isFinite || value <= 0) {
      throw const HesabatiException('المبلغ يجب أن يكون أكبر من الصفر');
    }
    final cleanNote = note == null || note.trim().isEmpty ? null : note.trim();
    final db = await _service.database;
    await db.transaction((txn) async {
      final existing = await txn.query('shop_days', where: 'date = ?', whereArgs: [date], limit: 1);
      final double currentLacis;
      final double currentWorker;
      final double currentProfit;
      if (existing.isEmpty) {
        currentLacis = await _prevLacisBeforeEx(txn, date);
        currentWorker = 0;
        currentProfit = 0;
      } else {
        final r = existing.first;
        currentLacis = (r['lacis'] as num).toDouble();
        currentWorker = (r['worker'] as num).toDouble();
        currentProfit = (r['daily_profit'] as num).toDouble();
      }
      if (currentLacis + 1e-6 < value) {
        throw HesabatiException('رصيد صندوق المحل غير كافٍ — المتوفر ${currentLacis.toStringAsFixed(2)} DH');
      }
      final newLacis = currentLacis - value;
      final newProfit = currentProfit + value;
      final now = DateTime.now().toIso8601String();
      if (existing.isEmpty) {
        await txn.insert('shop_days', {
          'date': date,
          'lacis': newLacis,
          'worker': currentWorker,
          'daily_profit': newProfit,
          'created_at': now,
          'updated_at': now,
        });
      } else {
        await txn.update(
          'shop_days',
          {
            'lacis': newLacis,
            'worker': currentWorker,
            'daily_profit': newProfit,
            'updated_at': now,
          },
          where: 'date = ?',
          whereArgs: [date],
        );
      }
      await txn.delete('transfers', where: "kind = 'shop_to_home' AND date = ?", whereArgs: [date]);
      if (newProfit != 0) {
        await txn.insert('transfers', {
          'kind': 'shop_to_home',
          'date': date,
          'amount': newProfit,
          'note': cleanNote,
          'created_at': now,
        });
      }
      await _service.audit(
        txn,
        'transfers',
        'transfer_shop_to_home',
        'date=$date amount=$value newLacis=$newLacis newProfit=$newProfit',
      );

      // سجل للمزامنة: التحويل يغيّر صف اليوم (lacis + daily_profit). أما صف
      // `transfers` المشتق (`shop_to_home`) فلا يُسجَّل — يُبنى على كل جهاز.
      final dayRow = <String, Object?>{
        'date': date,
        'lacis': newLacis,
        'worker': currentWorker,
        'daily_profit': newProfit,
        'created_at':
            existing.isEmpty ? now : (existing.first['created_at'] as String? ?? now),
        'updated_at': now,
      };
      await _recorder.record(
        txn,
        entity: 'shop_days',
        entityKey: date,
        type: existing.isEmpty ? OpType.insert : OpType.update,
        before: existing.isEmpty ? null : existing.first,
        after: dayRow,
      );
    });
  }

  Future<void> addExpense(String date, num amount, String? note) =>
      _addEntry('shop_expenses', date, amount, note);

  Future<void> addGoods(String date, num amount, String? note) =>
      _addEntry('shop_goods', date, amount, note);

  Future<void> updateExpense(int id, num amount, String? note) =>
      _updateEntry('shop_expenses', id, amount, note);

  Future<void> deleteExpense(int id) =>
      _deleteEntry('shop_expenses', id);

  Future<void> updateGoods(int id, num amount, String? note) =>
      _updateEntry('shop_goods', id, amount, note);

  Future<void> deleteGoods(int id) =>
      _deleteEntry('shop_goods', id);

  Future<void> _addEntry(String table, String date, num amount, String? note) async {
    final value = amount.toDouble();
    if (!value.isFinite || value <= 0) {
      throw const HesabatiException('المبلغ يجب أن يكون أكبر من الصفر');
    }
    final db = await _service.database;
    final uid = uuidV4();
    final row = <String, Object?>{
      'uuid': uid,
      'date': date,
      'amount': value,
      'note': note == null || note.trim().isEmpty ? null : note.trim(),
      'created_at': DateTime.now().toIso8601String(),
    };
    await db.transaction((txn) async {
      await txn.insert(table, row);
      await _service.audit(txn, table, 'insert', 'date=$date amount=$value');
      // كان هذا الموضع بلا سجل مزامنة ⇒ مصاريف/سلع المحل لا تغادر الجهاز أبداً.
      await _recorder.record(
        txn,
        entity: table,
        entityKey: uid,
        type: OpType.insert,
        after: row,
      );
    });
  }

  Future<void> _updateEntry(String table, int id, num amount, String? note) async {
    final value = amount.toDouble();
    if (!value.isFinite || value <= 0) {
      throw const HesabatiException('المبلغ يجب أن يكون أكبر من الصفر');
    }
    final cleanNote = note == null || note.trim().isEmpty ? null : note.trim();
    final db = await _service.database;
    await db.transaction((txn) async {
      // الصف يُقرأ قبل التعديل: لازمة لالتقاط `uuid` ولقطة `before`.
      final rows = await txn.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
      if (rows.isEmpty) {
        throw const HesabatiException('السجل غير موجود');
      }
      final before = Map<String, Object?>.from(rows.first);
      var uid = before['uuid'] as String?;
      if (uid == null || uid.isEmpty) {
        uid = uuidV4();
        await txn.update(table, {'uuid': uid}, where: 'id = ?', whereArgs: [id]);
      }
      await txn.update(
        table,
        {'amount': value, 'note': cleanNote},
        where: 'id = ?',
        whereArgs: [id],
      );
      await _service.audit(txn, table, 'update', 'id=$id amount=$value');
      await _recorder.record(
        txn,
        entity: table,
        entityKey: uid,
        type: OpType.update,
        before: before,
        after: <String, Object?>{...before, 'uuid': uid, 'amount': value, 'note': cleanNote},
      );
    });
  }

  Future<void> _deleteEntry(String table, int id) async {
    final db = await _service.database;
    await db.transaction((txn) async {
      final rows = await txn.query(table, where: 'id = ?', whereArgs: [id], limit: 1);
      final before = rows.isEmpty ? null : Map<String, Object?>.from(rows.first);
      await txn.delete(table, where: 'id = ?', whereArgs: [id]);
      await _service.audit(txn, table, 'delete', 'id=$id');
      if (before != null) {
        final uid = (before['uuid'] as String?)?.trim();
        await _recorder.record(
          txn,
          entity: table,
          entityKey: (uid == null || uid.isEmpty) ? 'id:$id' : uid,
          type: OpType.delete,
          before: before,
        );
      }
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
