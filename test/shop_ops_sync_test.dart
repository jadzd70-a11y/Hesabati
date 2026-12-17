import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// P2 + P3: مصاريف وسلع المحل، وكاش اليوم، وتحويل محل ← بيت.
///
/// قبل الإصلاح كانت هذه الكتابات لا تُسجَّل في `_ops` إطلاقاً ⇒ لا تصل
/// السحابة ولا تعود بعد إعادة التثبيت. الآن كل كتابة تُسجَّل داخل نفس
/// المعاملة، والصف المشتق (`shop_to_home`) يبقى غير مسجَّل بالتصميم.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;
  late ShopRepository shop;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_shop_ops_');
    service = DatabaseService(p.join(dir.path, 'shop.db'));
    await service.database;
    shop = ShopRepository(service);
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<List<Map<String, Object?>>> ops(String entity) async {
    final db = await service.database;
    return db.query(
      '_ops',
      where: 'entity = ?',
      whereArgs: <Object?>[entity],
      orderBy: 'hlc ASC',
    );
  }

  Map<String, Object?> payloadOf(Map<String, Object?> op) =>
      (jsonDecode(op['payload'] as String) as Map).cast<String, Object?>();

  test('إضافة مصروف/سلعة المحل تُسجَّل كعملية insert بمفتاح uuid', () async {
    await shop.addExpense('2026-12-01', 25.5, 'خضر');
    await shop.addGoods('2026-12-01', 40.0, 'سلع');

    final expenses = await ops('shop_expenses');
    final goods = await ops('shop_goods');
    expect(expenses, hasLength(1));
    expect(goods, hasLength(1));

    final db = await service.database;
    final row = (await db.query('shop_expenses')).single;
    expect(row['uuid'], isA<String>());
    expect((row['uuid'] as String).isNotEmpty, isTrue);
    expect(expenses.single['op_type'], 'insert');
    expect(expenses.single['entity_key'], row['uuid'],
        reason: 'مفتاح العملية يجب أن يكون uuid الثابت لا id المحلي');
    expect(payloadOf(expenses.single)['amount'], 25.5);
    expect(payloadOf(expenses.single)['date'], '2026-12-01');
  });

  test('تعديل وحذف مصروف المحل يُسجَّلان بلقطتَي before/after', () async {
    await shop.addExpense('2026-12-01', 25.0, 'أول');
    final db = await service.database;
    final id = (await db.query('shop_expenses')).single['id'] as int;

    await shop.updateExpense(id, 30.0, 'ثاني');
    await shop.deleteExpense(id);

    final recorded = await ops('shop_expenses');
    expect(recorded.map((o) => o['op_type']).toList(),
        <String>['insert', 'update', 'delete'],
        reason: 'كل تغيير يجب أن يصل السحابة');

    final update = payloadOf(recorded[1]);
    expect(update['amount'], 30.0);
    expect(update['note'], 'ثاني');

    final delete = payloadOf(recorded[2]);
    expect(delete['amount'], 30.0,
        reason: 'الحذف يحمل الصف قبل الحذف كي يُطبَّق على الأجهزة الأخرى');
    expect(await db.query('shop_expenses'), isEmpty);
  });

  test('كاش اليوم يُسجَّل على shop_days ولا يُسجَّل على transfers المشتق', () async {
    final ledger = LedgerRepository(service);
    await ledger.saveOpeningBalances(
      shop: 200,
      home: 0,
      bank: 0,
      startDate: '2026-12-01',
    );
    await shop.saveCashToday(date: '2026-12-02', cashToday: 80.0);
    await shop.saveCashToday(date: '2026-12-02', cashToday: 95.0);

    final days = await ops('shop_days');
    expect(days.map((o) => o['op_type']).toList(), <String>['insert', 'update']);
    expect(payloadOf(days.first)['daily_profit'], 80.0);
    expect(payloadOf(days.last)['daily_profit'], 95.0);

    final transfers = await ops('transfers');
    expect(transfers, isEmpty,
        reason: 'shop_to_home مشتق ويُبنى محلياً — لا يُزامن');

    final db = await service.database;
    expect(await db.query('transfers'), hasLength(1),
        reason: 'الصف المشتق نفسه يجب أن يبقى موجوداً محلياً');
  });

  test('تحويل محل ← بيت يُسجَّل على صف اليوم فقط', () async {
    await shop.saveDay(
      date: '2026-12-03',
      lacisToday: 500,
      worker: 0,
      dailyProfit: 0,
    );
    await shop.transferToHome(date: '2026-12-03', amount: 100);

    final days = await ops('shop_days');
    expect(days, hasLength(2));
    expect(days.last['op_type'], 'update');
    final payload = payloadOf(days.last);
    expect(payload['lacis'], 400.0);
    expect(payload['daily_profit'], 100.0);
    expect(await ops('transfers'), isEmpty);
  });
}
