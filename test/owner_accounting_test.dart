import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/goods_repository.dart';
import 'package:hesabati/data/owner_accounting.dart';
import 'package:hesabati/data/plates_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R55 — ربط الصفحتين بالحسابات **مرة واحدة فقط**:
///
/// * المقبوض من الترقيم = دخل كاش (ويظهر في لاكيس اليوم أصلاً).
/// * المتبقي = ذمم، لا دخل.
/// * بيع السلع = مبيعات − تكلفة تاريخية ⇒ ربح؛ المحصّل فقط دخل كاش.
/// * توريد المخزون = أصل، وقيمة المخزون لا تُحسب مصروفاً ثانياً.
/// * لا يُكتب أي شيء في جداول المحل المالية القديمة ⇒ لا احتساب مزدوج
///   ولا تغيير في أرصدة المستخدمين القدامى.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_owner_accounting_');
    service = DatabaseService(p.join(dir.path, 'accounting.db'));
    await service.database;
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('الترقيم: المقبوض دخل، والمتبقي ذمم', () async {
    final plates = PlatesRepository(service, ownerUid: 'owner-uid');
    // 2000 مكتملة + 1500 مدفوع منها 800 ثم 200 إضافية.
    await plates.createJob(const PlateJobDraft(
      date: '2027-02-01',
      customerName: 'أحمد',
      cin: 'BJ1',
      plateNo: '11111 | 1',
      quality: PlateQuality.frenchPaint,
      total: 2000,
      paid: 2000,
    ));
    final deposit = await plates.createJob(const PlateJobDraft(
      date: '2027-02-02',
      customerName: 'فاطمة',
      cin: 'CD2',
      plateNo: '22222 | 2',
      quality: PlateQuality.germanLayer,
      total: 1500,
      paid: 800,
    ));
    await plates.addPayment(jobUuid: deposit, date: '2027-02-03', amount: 200);

    final snapshot = await OwnerAccounting(service, ownerUid: 'owner-uid')
        .snapshot(from: '2027-02-01', to: '2027-02-28');

    expect(snapshot.plateContractValue, 3500);
    expect(snapshot.plateCollected, 3000); // 2000 + 800 + 200
    expect(snapshot.plateOutstanding, 500); // 1500 − 1000
    expect(snapshot.totalReceivables, 500);
  });

  test('السلع: بيع يخصم المخزون ويحسب الربح مرة واحدة', () async {
    final goods = GoodsRepository(service, ownerUid: 'owner-uid');
    final uuid = await goods.createItem(const GoodsDraft(
      name: 'هاتف',
      category: 'إلكترونيات',
      purchasePrice: 4000,
      salePrice: 5000,
      qty: 3,
    ));

    await goods.recordSale(
      goodsUuid: uuid,
      qty: 2,
      date: '2027-02-10',
      unitPrice: 5000,
      received: 7000,
    );

    final item = await goods.get(uuid);
    expect(item!.qty, 1, reason: 'البيع يخصم من المخزون تلقائياً');

    final sales = await goods.sales(from: '2027-02-01', to: '2027-02-28');
    expect(sales.length, 1);
    expect(sales.first.amount, 10000);
    expect(sales.first.cost, 8000);
    expect(sales.first.profit, 2000);
    expect(sales.first.unpaid, 3000);

    final snapshot = await OwnerAccounting(service, ownerUid: 'owner-uid')
        .snapshot(from: '2027-02-01', to: '2027-02-28');
    expect(snapshot.goodsSales, 10000);
    expect(snapshot.goodsSalesReceived, 7000);
    expect(snapshot.goodsCogs, 8000);
    expect(snapshot.goodsProfit, 2000);
    expect(snapshot.goodsReceivable, 3000);
    expect(snapshot.stockValue, 4000, reason: 'بقي واحد بتكلفة 4000');
    expect(snapshot.cashFromOwnerSections, 7000);
  });

  test('لا احتساب مزدوج: الصفحتان لا تكتبان في جداول المحل المالية', () async {
    final plates = PlatesRepository(service, ownerUid: 'owner-uid');
    final goods = GoodsRepository(service, ownerUid: 'owner-uid');

    await plates.createJob(const PlateJobDraft(
      date: '2027-03-01',
      customerName: 'يوسف',
      cin: 'EF3',
      plateNo: '33333 | 3',
      quality: PlateQuality.germanPaint,
      total: 1200,
      paid: 1200,
    ));
    final item = await goods.createItem(const GoodsDraft(
      name: 'غسالة',
      category: 'منزلية',
      purchasePrice: 3000,
      salePrice: 3600,
      qty: 2,
    ));
    await goods.recordSale(goodsUuid: item, qty: 1, date: '2027-03-02', received: 3600);

    final db = await service.database;
    for (final table in <String>[
      'shop_days',
      'shop_expenses',
      'shop_goods',
      'home_income',
      'home_expenses',
      'transfers',
    ]) {
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $table');
      expect((rows.first['c'] as num).toInt(), 0,
          reason: 'الجدول $table يجب أن يبقى كما هو (لا كتابة تلقائية)');
    }

    // وفي الوقت نفسه أرقام المالك محسوبة بدقة.
    final snapshot = await OwnerAccounting(service, ownerUid: 'owner-uid')
        .snapshot(from: '2027-03-01', to: '2027-03-31');
    expect(snapshot.plateCollected, 1200);
    expect(snapshot.goodsSalesReceived, 3600);
    expect(snapshot.cashFromOwnerSections, 4800);
  });

  test('غير المالك: لا أرقام ولا وصول', () async {
    final snapshot = await OwnerAccounting(service, ownerUid: null)
        .snapshot(from: '2027-01-01', to: '2027-12-31');
    expect(snapshot.plateCollected, 0);
    expect(snapshot.goodsSales, 0);
    expect(
      () => GoodsRepository(service, ownerUid: null).recordSale(
          goodsUuid: 'x', qty: 1, date: '2027-01-01'),
      throwsA(isA<Exception>()),
    );
  });
}
