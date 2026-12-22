import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// G6 — ضمان أن **كل** كتابة مالية تُنتج عملية في `_ops`.
///
/// هذا الاختبار هو الحارس الدائم: أي مسار كتابة جديد يُضاف بلا
/// `OpRecorder.record` سيجعل هذا الاختبار يفشل.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;
  late ShopRepository shop;
  late LedgerRepository ledger;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_coverage_');
    service = DatabaseService(p.join(dir.path, 'coverage.db'));
    await service.database;
    shop = ShopRepository(service);
    ledger = LedgerRepository(service);
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<int> opCount() async {
    final db = await service.database;
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM _ops');
    return (rows.first['c'] as num).toInt();
  }

  Future<Map<String, Object?>> lastOp() async {
    final db = await service.database;
    final rows = await db.rawQuery('SELECT * FROM _ops ORDER BY rowid DESC LIMIT 1');
    return Map<String, Object?>.from(rows.first);
  }

  /// ينفّذ كتابة ويتحقق أنها أنتجت [expected] عملية بالضبط،
  /// وأن آخر عملية تحمل النوع والكيانات المتوقعة.
  Future<void> expectOp(
    String label,
    Future<void> Function() write, {
    int expected = 1,
    String? entity,
    String? type,
  }) async {
    final before = await opCount();
    await write();
    final after = await opCount();
    expect(after - before, expected, reason: '«$label» لم تُسجَّل في _ops');
    if (entity != null) {
      final op = await lastOp();
      expect(op['entity'], entity, reason: '«$label» سُجّلت بكيان خاطئ');
      if (type != null) {
        expect(op['op_type'], type, reason: '«$label» سُجّلت بنوع خاطئ');
      }
      expect(SyncEngine.entityKeys.containsKey(op['entity'] as String), isTrue,
          reason: 'كيان غير معروف للمحرّك: ${op['entity']}');
      expect(op['hlc'], matches(RegExp(r'^\d{13}:\d{6}:.+$')),
          reason: '«$label» بلا ترميز HLC صحيح');
      expect(op['payload'], isNotNull, reason: '«$label» بلا لقطة بيانات');
    }
  }

  test('كل كتابات المحل تُسجَّل (إضافة/تعديل/حذف)', () async {
    await expectOp('saveDay/إدراج', () => shop.saveDay(
        date: '2026-12-07', lacisToday: 500, worker: 100, dailyProfit: 200),
        entity: 'shop_days', type: 'insert');
    await expectOp('saveDay/تعديل', () => shop.saveDay(
        date: '2026-12-07', lacisToday: 450, worker: 110, dailyProfit: 220),
        entity: 'shop_days', type: 'update');
    await expectOp('saveCashToday', () => shop.saveCashToday(
        date: '2026-12-08', cashToday: 150), entity: 'shop_days');

    await expectOp('addExpense', () => shop.addExpense('2026-12-07', 30, 'ورق'),
        entity: 'shop_expenses', type: 'insert');
    final expenseId = (await (await service.database)
        .query('shop_expenses', orderBy: 'id DESC', limit: 1)).first['id'] as int;
    await expectOp('updateExpense', () => shop.updateExpense(expenseId, 35, 'ورق'),
        entity: 'shop_expenses', type: 'update');
    await expectOp('deleteExpense', () => shop.deleteExpense(expenseId),
        entity: 'shop_expenses', type: 'delete');

    await expectOp('addGoods', () => shop.addGoods('2026-12-07', 900, 'بضاعة'),
        entity: 'shop_goods', type: 'insert');
    final goodsId = (await (await service.database)
        .query('shop_goods', orderBy: 'id DESC', limit: 1)).first['id'] as int;
    await expectOp('updateGoods', () => shop.updateGoods(goodsId, 950, null),
        entity: 'shop_goods', type: 'update');
    await expectOp('deleteGoods', () => shop.deleteGoods(goodsId),
        entity: 'shop_goods', type: 'delete');
  });

  test('كل كتابات البيت تُسجَّل (4 مصادر)', () async {
    for (final entry in <String, Future<void> Function(int, num, String?)>{
      'home_income': (id, amount, note) => ledger.updateHomeOtherIncome(id, amount, note),
      'home_expenses': (id, amount, note) => ledger.updateHomeExpense(id, amount, note),
      'home_purchases': (id, amount, note) => ledger.updateHomePurchase(id, amount, note),
      'home_goods': (id, amount, note) => ledger.updateHomeGoods(id, amount, note),
    }.entries) {
      final table = entry.key;
      final add = <String, Future<void> Function(String, num, String?)>{
        'home_income': ledger.addHomeOtherIncome,
        'home_expenses': ledger.addHomeExpense,
        'home_purchases': ledger.addHomePurchase,
        'home_goods': ledger.addHomeGoods,
      }[table]!;

      await expectOp('$table/إضافة', () => add('2026-12-07', 200, 'ملاحظة'),
          entity: table, type: 'insert');
      final id = (await (await service.database)
          .query(table, orderBy: 'id DESC', limit: 1)).first['id'] as int;
      await expectOp('$table/تعديل', () => entry.value(id, 250, 'معدّل'),
          entity: table, type: 'update');
      await expectOp('$table/حذف', () async {
        switch (table) {
          case 'home_income':
            await ledger.deleteHomeOtherIncome(id);
          case 'home_expenses':
            await ledger.deleteHomeExpense(id);
          case 'home_purchases':
            await ledger.deleteHomePurchase(id);
          case 'home_goods':
            await ledger.deleteHomeGoods(id);
        }
      }, entity: table, type: 'delete');
    }
  });

  test('البنك والادخار والمعلّق تُسجَّل في transfers', () async {
    await ledger.saveOpeningBalances(
        shop: 0, home: 5000, bank: 0, savings: 0, startDate: '2026-12-01');

    await expectOp('bankDeposit', () => ledger.bankDeposit(
        date: '2026-12-07', amount: 500), entity: 'transfers', type: 'insert');
    await expectOp('bankWithdrawal', () => ledger.bankWithdrawal(
        date: '2026-12-07', amount: 100), entity: 'transfers', type: 'insert');
    await expectOp('savingsDeposit', () => ledger.savingsDeposit(
        date: '2026-12-07', amount: 200), entity: 'transfers', type: 'insert');
    await expectOp('pendingAdd', () => ledger.pendingAdd(
        date: '2026-12-07', amount: 300), entity: 'transfers', type: 'insert');
  });

  test('G1/G2: تعديل التحويل وحذفه يُسجَّلان ويصلان للمحرّك', () async {
    await ledger.saveOpeningBalances(
        shop: 0, home: 5000, bank: 0, savings: 0, startDate: '2026-12-01');
    await ledger.bankDeposit(date: '2026-12-07', amount: 400);

    final db = await service.database;
    final row = (await db.query('transfers', orderBy: 'id DESC', limit: 1)).first;
    final id = row['id'] as int;

    // G1 — تعديل المبلغ
    await expectOp('updateTransferEntry', () => ledger.updateTransferEntry(id, 450, 'معدّل'),
        entity: 'transfers', type: 'update');
    final updated = (await db.query('transfers', where: 'id = ?', whereArgs: [id])).first;
    expect((updated['amount'] as num).toDouble(), 450.0);

    // G2 — حذف التحويل
    await expectOp('deleteTransferEntry', () => ledger.deleteTransferEntry(id),
        entity: 'transfers', type: 'delete');
    final gone = await db.query('transfers', where: 'id = ?', whereArgs: [id]);
    expect(gone, isEmpty);
  });

  test('الأرصدة الافتتاحية: 4 صناديق + تاريخ البداية = 5 عمليات', () async {
    await expectOp(
      'saveOpeningBalances',
      () => ledger.saveOpeningBalances(
          shop: 100, home: 200, bank: 300, savings: 400, startDate: '2026-12-01'),
      expected: 5,
    );
    final db = await service.database;
    final ops = await db.query('_ops', columns: ['entity', 'entity_key']);
    final keys = ops.map((e) => '${e['entity']}:${e['entity_key']}').toSet();
    expect(keys.containsAll(<String>{
      'openings:shop',
      'openings:home',
      'openings:bank',
      'openings:savings',
      'meta:opening_start_date',
    }), isTrue);
  });

  test('التحويل المشتق «محل ← بيت» لا يُسجَّل كعملية مستقلة', () async {
    await shop.saveCashToday(date: '2026-12-09', cashToday: 700);
    final db = await service.database;
    final ops = await db.query('_ops', columns: ['entity', 'payload']);
    final derived = ops.where((op) =>
        op['entity'] == 'transfers' &&
        (op['payload'] as String? ?? '').contains('shop_to_home'));
    expect(derived, isEmpty,
        reason: 'الصف المشتق يُعاد بناؤه على كل جهاز ولا يُرفع');
    // لكن صف المرآة نفسه يجب أن يكون موجوداً محلياً.
    final mirror = await db.query('transfers',
        where: "kind = 'shop_to_home' AND date = ?", whereArgs: ['2026-12-09']);
    expect(mirror, isNotEmpty);
  });

  test('الحذف يُنقل كعملية delete فيصل للجهاز الآخر ويحذفه', () async {
    await ledger.addHomeOtherIncome('2026-12-07', 120, 'دخل');
    final db = await service.database;
    final row = (await db.query('home_income', orderBy: 'id DESC', limit: 1)).first;
    final uuid = row['uuid'] as String;
    await ledger.deleteHomeOtherIncome(row['id'] as int);

    final del = await db.query('_ops',
        where: "entity = 'home_income' AND op_type = 'delete'", limit: 1);
    expect(del, hasLength(1));
    expect(del.first['entity_key'], uuid);
  });
}
