import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/goods_repository.dart';
import 'package:hesabati/data/owner_access.dart';
import 'package:hesabati/data/plates_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:hesabati/ui/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R53 — المزامنة والاستعادة والتنقل:
///  * عمليات الصفحتين تصل إلى جهاز ثانٍ بعد الربط، وتبقى معلّقة بلا إنترنت.
///  * النسخ الاحتياطي/الاسترجاع يحفظ الصفحتين (بما فيها الصور) ويولّد عمليات.
///  * الشريط السفلي: 4 تبويبات للمستخدم العادي، 6 للمالك.
class _MemoryTransport implements SyncTransport {
  final Map<String, List<Map<String, Object?>>> store =
      <String, List<Map<String, Object?>>>{};
  bool online = true;
  int pushes = 0;

  @override
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  }) async {
    if (!online) throw StateError('offline');
    pushes++;
    final box = store.putIfAbsent(userId, () => <Map<String, Object?>>[]);
    for (final op in ops) {
      if (!box.any((e) => e['op_id'] == op['op_id'])) box.add(op);
    }
    return ops.map((e) => e['op_id']! as String).toSet();
  }

  @override
  Future<PullResult> pull({required String userId, String? sinceHlc}) async {
    if (!online) throw StateError('offline');
    return PullResult(rows: List<Map<String, Object?>>.from(store[userId] ?? const []));
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const ownerUid = 'df401832-98cc-4bdd-a065-a106aed94645';

  late Directory root;
  late DatabaseService a;
  late DatabaseService b;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('hesabati_owner_sync_');
    a = DatabaseService(p.join(root.path, 'a.db'));
    b = DatabaseService(p.join(root.path, 'b.db'));
    await a.database;
    await b.database;
    await OwnerAccess.bind(await a.database, ownerUid);
    await OwnerAccess.bind(await b.database, ownerUid);
  });

  tearDown(() async {
    await a.close();
    await b.close();
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('1) المزامنة: عمليات الترقيم والسلع والصور تصل إلى جهاز المالك الثاني', () async {
    final transport = _MemoryTransport();
    final engineA = SyncEngine(service: a, transport: transport);
    final engineB = SyncEngine(service: b, transport: transport);

    final plates = PlatesRepository(a, ownerUid: ownerUid, recorder: OpRecorder(deviceId: 'dev-a'));
    final goods = GoodsRepository(a, ownerUid: ownerUid, recorder: OpRecorder(deviceId: 'dev-a'));

    final job = await plates.createJob(const PlateJobDraft(
      date: '2026-12-23',
      customerName: 'عبد الله',
      cin: 'BJ445566',
      plateNo: '7788-A-40',
      quality: PlateQuality.germanLayer,
      total: 1500,
      paid: 500,
    ));
    await plates.addPayment(jobUuid: job, amount: 400, date: '2026-12-24');
    final product = await goods.createItem(
      const GoodsDraft(
        name: 'أرز',
        category: 'غذائي',
        purchasePrice: 12,
        salePrice: 18,
        qty: 30,
        lowStock: 5,
      ),
      images: <GoodsImageInput>[
        GoodsImageInput(bytes: List<int>.generate(1024, (i) => (i * 3) % 256)),
      ],
    );
    await goods.updateQty(product, 22);

    final report = await engineA.syncNow(userId: ownerUid);
    expect(report.ok, isTrue);
    expect(report.pushed, greaterThan(0));

    final reportB = await engineB.syncNow(userId: ownerUid);
    expect(reportB.ok, isTrue);
    expect(reportB.applied, greaterThan(0));

    final platesB = PlatesRepository(b, ownerUid: ownerUid);
    final jobB = await platesB.get(job);
    expect(jobB, isNotNull);
    expect(jobB!.customerName, 'عبد الله');
    expect(jobB.paid, 900);
    expect(jobB.status, PlatePayStatus.deposit);
    expect(await platesB.payments(job), hasLength(2));

    final goodsB = GoodsRepository(b, ownerUid: ownerUid);
    final itemB = await goodsB.get(product);
    expect(itemB, isNotNull);
    expect(itemB!.qty, 22);
    final imagesB = await goodsB.images(product);
    expect(imagesB, hasLength(1));
    expect(imagesB.single.bytes.length, 1024, reason: 'الصورة تعود كما هي بعد المزامنة');

    // لا شيء من ذلك في الجداول المالية على الجهاز الثاني
    final dbB = await b.database;
    expect(await dbB.query('shop_days'), isEmpty);
    expect(await dbB.query('transfers'), isEmpty);
  });

  test('2) بلا إنترنت: لا يضيع شيء، ثم يُرفع بعد العودة', () async {
    final transport = _MemoryTransport()..online = false;
    final engineA = SyncEngine(service: a, transport: transport);
    final plates = PlatesRepository(a, ownerUid: ownerUid, recorder: OpRecorder(deviceId: 'dev-a'));

    final id = await plates.createJob(const PlateJobDraft(
      date: '2026-12-23',
      customerName: 'خديجة',
      cin: 'QQ1',
      plateNo: '9000-C-9',
      quality: PlateQuality.frenchPaint,
      total: 300,
      paid: 0,
    ));

    final offline = await engineA.syncNow(userId: ownerUid);
    expect(offline.ok, isFalse);
    expect((await plates.get(id))!.customerName, 'خديجة', reason: 'البيانات محلية دائماً');

    transport.online = true;
    final online = await engineA.syncNow(userId: ownerUid);
    expect(online.ok, isTrue);
    expect(online.pushed, greaterThan(0));

    final engineB = SyncEngine(service: b, transport: transport);
    await engineB.syncNow(userId: ownerUid);
    expect((await PlatesRepository(b, ownerUid: ownerUid).get(id)), isNotNull);
  });

  test('3) الاسترجاع: JSON يعيد الصفحتين والصور والمال، ويولّد عمليات مزامنة', () async {
    final plates = PlatesRepository(a, ownerUid: ownerUid);
    final goods = GoodsRepository(a, ownerUid: ownerUid);
    final shop = ShopRepository(a);
    await shop.saveDay(date: '2026-12-22', lacisToday: 1000, worker: 0, dailyProfit: 50);

    final job = await plates.createJob(const PlateJobDraft(
      date: '2026-12-23',
      customerName: 'سعاد',
      cin: 'ZZ77',
      plateNo: '4444-B-4',
      quality: PlateQuality.germanPaint,
      total: 700,
      paid: 700,
    ));
    final product = await goods.createItem(
      const GoodsDraft(name: 'صابون', category: 'تنظيف', purchasePrice: 4, salePrice: 7, qty: 12),
      images: <GoodsImageInput>[GoodsImageInput(bytes: List<int>.generate(256, (i) => i))],
    );

    final file = p.join(root.path, 'backup.json');
    await BackupRepository(a).exportJsonTo(file);

    final c = DatabaseService(p.join(root.path, 'c.db'));
    await c.database;
    final result = await BackupRepository(c).restoreFromFile(file);
    expect(result.source, 'json');

    final platesC = PlatesRepository(c, ownerUid: ownerUid);
    final goodsC = GoodsRepository(c, ownerUid: ownerUid);

    final restored = await platesC.get(job);
    expect(restored, isNotNull);
    expect(restored!.customerName, 'سعاد');
    expect(restored.status, PlatePayStatus.paid);
    expect(await platesC.payments(job), hasLength(1));

    final restoredItem = await goodsC.get(product);
    expect(restoredItem, isNotNull);
    expect(restoredItem!.qty, 12);
    final imgs = await goodsC.images(product);
    expect(imgs, hasLength(1));
    expect(imgs.single.bytes.length, 256);

    // المال يعود كما هو (لم تُمسّ الحسابات)
    final shopC = await ShopRepository(c).getDay('2026-12-22');
    expect(shopC.exists, isTrue);
    expect(shopC.lacisToday, 1000);

    // عمليات مزامنة وُلِّدت للصفوف المستعادة (لا تُرفع ناقصة)
    final dbC = await c.database;
    final ops = await dbC.query(
      '_ops',
      where: 'entity IN (?, ?, ?)',
      whereArgs: <Object?>['plate_jobs', 'goods_items', 'goods_images'],
    );
    expect(ops, isNotEmpty);

    // والحماية باقية: مستودع بلا هوية مالك لا يقرأ شيئاً
    expect(() => PlatesRepository(c, ownerUid: null).list(), throwsA(isA<OwnerDeniedException>()));

    await c.close();
  });

  test('4) النسخ الاحتياطي يشمل جداول المالك ويحفظ أعدادها في التحقق', () async {
    final goods = GoodsRepository(a, ownerUid: ownerUid);
    await goods.createItem(
      const GoodsDraft(name: 'منتج', category: 'س', purchasePrice: 1, salePrice: 2, qty: 5),
      images: <GoodsImageInput>[GoodsImageInput(bytes: List<int>.filled(64, 1))],
    );
    final file = p.join(root.path, 'counts.json');
    await BackupRepository(a).exportJsonTo(file);

    final c = DatabaseService(p.join(root.path, 'd.db'));
    await c.database;
    final result = await BackupRepository(c).restoreFromFile(file);
    expect(result.tableCounts['goods_items'], 1);
    expect(result.tableCounts['goods_images'], 1);
    await c.close();
  });

  testWidgets('5) التنقل: مستخدم عادي 4 تبويبات، المالك 6 (بلا ترقيم/سلع للعادي)', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        bottomNavigationBar: HesabatiBottomBar(
          activeIndex: 0,
          onSelect: (_) {},
          ownerMode: false,
        ),
      ),
    ));
    expect(find.text('الترقيم'), findsNothing);
    expect(find.text('السلع'), findsNothing);
    expect(tester.widget<HesabatiBottomBar>(find.byType(HesabatiBottomBar)).ownerMode, isFalse);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        bottomNavigationBar: HesabatiBottomBar(
          activeIndex: 4,
          onSelect: (_) {},
          ownerMode: true,
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('الترقيم'), findsOneWidget);
    expect(find.text('السلع'), findsOneWidget);
    expect(find.text('المحل'), findsOneWidget);
    expect(find.text('التقارير'), findsOneWidget);
  });
}
