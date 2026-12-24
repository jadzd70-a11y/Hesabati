import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/goods_repository.dart';
import 'package:hesabati/data/owner_accounting.dart';
import 'package:hesabati/data/plates_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R55 — صفحة السلع **للمشتريات والمخزون فقط**، والربط المحاسبي بلا احتساب
/// مزدوج:
///
/// * لا تسجيل بيع في صفحة السلع، ولا خصم كمية بسبب بيع.
/// * المقبوض من الترقيم = دخل كاش (يُحسب مرة واحدة ضمن لاكيس المحل).
/// * المتبقي = ذمم، لا دخل.
/// * مشتريات المخزون = كمية × ثمن الشراء التاريخي، وتُقارَن بمشتريات المحل
///   المسجّلة للفترة للمطابقة فقط.
/// * لا تُكتب أي صفوف في جداول المحل/البيت/البنك ⇒ لا تغيير للأرصدة القديمة.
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

  test('السلع: توريد يزيد المخزون ويسجّل ثمن الشراء والتاريخ (بلا بيع)', () async {
    final goods = GoodsRepository(service, ownerUid: 'owner-uid');
    final uuid = await goods.createItem(const GoodsDraft(
      name: 'هاتف',
      category: 'إلكترونيات',
      purchasePrice: 4000,
      salePrice: 5000,
      qty: 2,
      purchaseDate: '2027-02-05',
    ));

    await goods.addStock(
      goodsUuid: uuid,
      qty: 3,
      date: '2027-02-20',
      unitCost: 4200,
      note: 'مورد جديد',
    );

    final item = await goods.get(uuid);
    expect(item!.qty, 5, reason: 'التوريد يزيد المخزون فقط');
    expect(item.purchasePrice, 4200, reason: 'آخر ثمن شراء يصبح المرجع');

    final purchases = await goods.purchases(from: '2027-02-01', to: '2027-02-28');
    expect(purchases.length, 2);
    final total = purchases.fold<double>(0, (s, p) => s + p.amount);
    expect(total, 2 * 4000 + 3 * 4200); // 20 600

    // لا حركة بيع ولا خصم كمية.
    expect(purchases.every((p) => p.qty > 0), isTrue);

    final snapshot = await OwnerAccounting(service, ownerUid: 'owner-uid')
        .snapshot(from: '2027-02-01', to: '2027-02-28');
    expect(snapshot.goodsPurchases, 20600);
    expect(snapshot.purchasesCount, 2);
    expect(snapshot.stockValue, 5 * 4200);
    expect(snapshot.products, 1);
    expect(snapshot.stockQty, 5);
    // لا مشتريات محل مسجّلة ⇒ كل مشتريات المخزون تظهر كفرق للمطابقة.
    expect(snapshot.shopPurchasesRecorded, 0);
    expect(snapshot.purchasesNotInShop, 20600);
  });

  test('المطابقة: مشتريات المحل المسجّلة تُخصم من الفرق ولا تُحتسب مرتين', () async {
    final goods = GoodsRepository(service, ownerUid: 'owner-uid');
    await goods.createItem(const GoodsDraft(
      name: 'غسالة',
      category: 'منزلية',
      purchasePrice: 3000,
      salePrice: 3600,
      qty: 2,
      purchaseDate: '2027-03-10',
    ));

    // مشتريات المحل المسجّلة يدوياً في نفس الفترة (الجرد اليومي).
    final db = await service.database;
    await db.insert('shop_goods', <String, Object?>{
      'date': '2027-03-10',
      'amount': 6000,
      'note': 'شراء غسالتين',
      'created_at': DateTime.now().toIso8601String(),
    });

    final snapshot = await OwnerAccounting(service, ownerUid: 'owner-uid')
        .snapshot(from: '2027-03-01', to: '2027-03-31');
    expect(snapshot.goodsPurchases, 6000);
    expect(snapshot.shopPurchasesRecorded, 6000);
    expect(snapshot.purchasesNotInShop, 0, reason: 'لا فرق ⇒ لا احتساب مزدوج');
  });

  test('لا احتساب مزدوج: الصفحتان لا تكتبان في جداول المحل المالية', () async {
    final plates = PlatesRepository(service, ownerUid: 'owner-uid');
    final goods = GoodsRepository(service, ownerUid: 'owner-uid');

    await plates.createJob(const PlateJobDraft(
      date: '2027-04-01',
      customerName: 'يوسف',
      cin: 'EF3',
      plateNo: '33333 | 3',
      quality: PlateQuality.germanPaint,
      total: 1200,
      paid: 1200,
    ));
    final item = await goods.createItem(const GoodsDraft(
      name: 'مكنسة',
      category: 'منزلية',
      purchasePrice: 900,
      salePrice: 1100,
      qty: 3,
      purchaseDate: '2027-04-02',
    ));
    await goods.addStock(goodsUuid: item, qty: 2, date: '2027-04-05', unitCost: 950);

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

    final snapshot = await OwnerAccounting(service, ownerUid: 'owner-uid')
        .snapshot(from: '2027-04-01', to: '2027-04-30');
    expect(snapshot.plateCollected, 1200);
    expect(snapshot.goodsPurchases, 3 * 900 + 2 * 950);
    expect(snapshot.stockQty, 5);
  });

  test('غير المالك: لا أرقام ولا وصول', () async {
    final snapshot = await OwnerAccounting(service, ownerUid: null)
        .snapshot(from: '2027-01-01', to: '2027-12-31');
    expect(snapshot.plateCollected, 0);
    expect(snapshot.goodsPurchases, 0);
    expect(
      () => GoodsRepository(service, ownerUid: null)
          .addStock(goodsUuid: 'x', qty: 1, date: '2027-01-01'),
      throwsA(isA<Exception>()),
    );
  });
}
