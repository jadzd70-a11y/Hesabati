import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/goods_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R53 — السلع والمخزون: صور متعددة + رئيسية + حذف، تحديث الكمية بحركة مخزون،
/// البحث/الفلترة، والتنبيهات والإحصاءات.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const ownerUid = 'df401832-98cc-4bdd-a065-a106aed94645';

  late Directory dir;
  late DatabaseService service;
  late GoodsRepository repo;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_goods_');
    service = DatabaseService(p.join(dir.path, 'goods.db'));
    await service.database;
    repo = GoodsRepository(service, ownerUid: ownerUid);
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  GoodsImageInput img(int size, int seed) =>
      GoodsImageInput(bytes: List<int>.generate(size, (i) => (i + seed) % 256));

  test('1) إضافة منتوج بعدة صور: الأولى رئيسية، والصور تُخزَّن كاملة', () async {
    final id = await repo.createItem(
      const GoodsDraft(
        name: 'زيت الزيتون',
        category: 'مواد غذائية',
        purchasePrice: 60,
        salePrice: 80,
        qty: 25,
        lowStock: 5,
        description: 'علبة 1 لتر',
      ),
      images: <GoodsImageInput>[img(1200, 1), img(1500, 2), img(900, 3)],
    );

    final item = await repo.get(id);
    expect(item, isNotNull);
    expect(item!.name, 'زيت الزيتون');
    expect(item.qty, 25);
    expect(item.status, 'available');
    expect(item.isLow, isFalse);

    final images = await repo.images(id);
    expect(images, hasLength(3));
    expect(images.first.isMain, isTrue);
    expect(item.mainImageUuid, images.first.uuid);
    expect(images.first.bytes.length, 1200);
    expect(images[2].bytes.length, 900);
  });

  test('2) تغيير الصورة الرئيسية وحذف صورة (مع ترقية بديلة تلقائياً)', () async {
    final id = await repo.createItem(
      const GoodsDraft(name: 'عسل', category: 'غذائي', purchasePrice: 90, salePrice: 120, qty: 4),
      images: <GoodsImageInput>[img(500, 1), img(600, 2)],
    );
    var images = await repo.images(id);
    final second = images[1];

    await repo.setMainImage(id, second.uuid);
    images = await repo.images(id);
    expect(images.firstWhere((i) => i.uuid == second.uuid).isMain, isTrue);
    expect(images.where((i) => i.isMain), hasLength(1));
    expect((await repo.get(id))!.mainImageUuid, second.uuid);

    await repo.deleteImage(second.uuid);
    images = await repo.images(id);
    expect(images, hasLength(1));
    expect(images.single.isMain, isTrue);
    expect((await repo.get(id))!.mainImageUuid, images.single.uuid);
  });

  test('3) تحديث الكمية يكتب حركة مخزون ويحدّث الحالة والتنبيهات', () async {
    final id = await repo.createItem(
      const GoodsDraft(name: 'سكر', category: 'غذائي', purchasePrice: 8, salePrice: 10, qty: 10, lowStock: 3),
    );
    expect((await repo.moves(id)), hasLength(1), reason: 'الرصيد الافتتاحي حركة');

    await repo.updateQty(id, 3);
    var item = await repo.get(id);
    expect(item!.qty, 3);
    expect(item.isLow, isTrue);
    expect(item.isOut, isFalse);

    await repo.updateQty(id, 0);
    item = await repo.get(id);
    expect(item!.qty, 0);
    expect(item.isOut, isTrue);
    expect(item.status, 'out');

    final moves = await repo.moves(id);
    expect(moves.length, greaterThanOrEqualTo(3));
    expect(moves.first.qtyAfter, 0);

    expect(() => repo.updateQty(id, -2), throwsA(isA<HesabatiException>()));
  });

  test('4) منع القيم السالبة في الأثمان والكمية', () async {
    expect(
      () => repo.createItem(const GoodsDraft(name: 'سالب', category: '', purchasePrice: -1, salePrice: 5, qty: 1)),
      throwsA(isA<HesabatiException>()),
    );
    expect(
      () => repo.createItem(const GoodsDraft(name: 'سالب', category: '', purchasePrice: 1, salePrice: -5, qty: 1)),
      throwsA(isA<HesabatiException>()),
    );
    expect(
      () => repo.createItem(const GoodsDraft(name: 'سالب', category: '', purchasePrice: 1, salePrice: 5, qty: -1)),
      throwsA(isA<HesabatiException>()),
    );
    expect(
      () => repo.createItem(const GoodsDraft(name: '  ', category: '', purchasePrice: 1, salePrice: 5, qty: 1)),
      throwsA(isA<HesabatiException>()),
    );
  });

  test('5) البحث بالاسم والفلترة حسب التصنيف وحالة المخزون', () async {
    await repo.createItem(const GoodsDraft(name: 'شاي', category: 'غذائي', purchasePrice: 20, salePrice: 30, qty: 20));
    await repo.createItem(const GoodsDraft(name: 'شامبو', category: 'تنظيف', purchasePrice: 15, salePrice: 22, qty: 0));
    await repo.createItem(const GoodsDraft(name: 'شوكولاتة', category: 'غذائي', purchasePrice: 5, salePrice: 8, qty: 2, lowStock: 5));

    expect((await repo.list(query: 'شاي')).single.name, 'شاي');
    expect(await repo.list(category: 'تنظيف'), hasLength(1));
    expect((await repo.list(onlyOut: true)).single.name, 'شامبو');
    expect((await repo.list(onlyLow: true)).single.name, 'شوكولاتة');
    expect(await repo.list(category: 'غير موجود'), isEmpty);
    expect((await repo.categories()).toSet(), <String>{'غذائي', 'تنظيف'});
  });

  test('6) الإحصاءات والتنبيهات', () async {
    await repo.createItem(const GoodsDraft(name: 'أ', category: '', purchasePrice: 10, salePrice: 15, qty: 10, lowStock: 2));
    await repo.createItem(const GoodsDraft(name: 'ب', category: '', purchasePrice: 20, salePrice: 30, qty: 5, lowStock: 5));
    await repo.createItem(const GoodsDraft(name: 'ج', category: '', purchasePrice: 7, salePrice: 9, qty: 0));

    final stats = await repo.stats();
    expect(stats.products, 3);
    expect(stats.totalQty, 15);
    expect(stats.stockValue, 200); // 10*10 + 5*20 + 0*7
    expect(stats.outOfStock, 1);
    expect(stats.lowStock, 1);

    final alerts = await repo.alerts();
    expect(alerts.map((e) => e.name).toSet(), <String>{'ب', 'ج'});
  });

  test('7) الحذف يزيل الصور والحركات وكل شيء مربوط', () async {
    final id = await repo.createItem(
      const GoodsDraft(name: 'مؤقت', category: '', purchasePrice: 1, salePrice: 2, qty: 3),
      images: <GoodsImageInput>[img(300, 1), img(300, 2)],
    );
    await repo.updateQty(id, 1);
    await repo.deleteItem(id);

    final db = await service.database;
    expect(await repo.get(id), isNull);
    expect(await db.query('goods_images', where: 'goods_uuid = ?', whereArgs: <Object?>[id]), isEmpty);
    expect(await db.query('goods_stock_moves', where: 'goods_uuid = ?', whereArgs: <Object?>[id]), isEmpty);
  });

  test('8) تعدد منتجات بصور لا يخلط البيانات، والجداول المالية تبقى فارغة', () async {
    final a = await repo.createItem(
      const GoodsDraft(name: 'منتج أ', category: 'س', purchasePrice: 1, salePrice: 2, qty: 1),
      images: <GoodsImageInput>[img(400, 7)],
    );
    final b = await repo.createItem(
      const GoodsDraft(name: 'منتج ب', category: 'س', purchasePrice: 3, salePrice: 4, qty: 2),
      images: <GoodsImageInput>[img(700, 8)],
    );
    final ia = await repo.images(a);
    final ib = await repo.images(b);
    expect(ia.single.goodsUuid, a);
    expect(ib.single.goodsUuid, b);
    expect(ia.single.bytes.length, 400);
    expect(ib.single.bytes.length, 700);

    final db = await service.database;
    for (final table in <String>['shop_days', 'shop_expenses', 'home_income', 'transfers']) {
      expect(await db.query(table), isEmpty);
    }
  });

  test('9) الحدود: حجم الصورة وعدد الصور', () async {
    expect(
      () => repo.createItem(
        const GoodsDraft(name: 'كبير', category: '', purchasePrice: 1, salePrice: 2, qty: 1),
        images: <GoodsImageInput>[img(GoodsRepository.maxImageBytes + 1, 1)],
      ),
      throwsA(isA<HesabatiException>()),
    );

    final id = await repo.createItem(
      const GoodsDraft(name: 'متعدد', category: '', purchasePrice: 1, salePrice: 2, qty: 1),
      images: <GoodsImageInput>[
        for (var i = 0; i < GoodsRepository.maxImagesPerItem; i++) img(200, i),
      ],
    );
    expect(
      () => repo.addImage(id, img(200, 99)),
      throwsA(isA<HesabatiException>()),
    );
  });

  test('10) v4: زرع التصنيفات الافتراضية الثمانية مرّة واحدة فقط', () async {
    await repo.ensureDefaultCategories();
    final first = await repo.listCategories();
    expect(first, hasLength(kDefaultGoodsCategories.length));
    expect(first.map((g) => g.name).toList(), kDefaultGoodsCategories);
    expect(first.every((g) => g.isRoot), isTrue);

    // إعادة الزرع لا تُكرّر شيئاً.
    await repo.ensureDefaultCategories();
    expect(await repo.listCategories(), hasLength(kDefaultGoodsCategories.length));
  });

  test('11) v4: تصنيف فرعي + ربط منتوج بالتصنيف والمورّد + الفلترة الشجرية', () async {
    await repo.ensureDefaultCategories();
    final tree = await repo.categoryTree();
    final keys = tree.firstWhere((n) => n.name == 'المفاتيح ولوازمها');
    final subId = await repo.createCategory('مفاتيح سيارات', parentUuid: keys.uuid);

    final itemId = await repo.createItem(
      GoodsDraft(
        name: 'مفتاح ريموت',
        category: 'مفاتيح سيارات',
        categoryUuid: subId,
        supplier: 'شركة الأمان',
        purchasePrice: 150,
        salePrice: 220,
        qty: 3,
        lowStock: 1,
      ),
    );
    final item = (await repo.get(itemId))!;
    expect(item.categoryUuid, subId);
    expect(item.supplier, 'شركة الأمان');

    final treeAfter = await repo.categoryTree();
    final root = treeAfter.firstWhere((n) => n.uuid == keys.uuid);
    expect(root.children.map((g) => g.uuid), contains(subId));

    // فلترة بالتصنيف الرئيسي تُرجع منتوجات أبنائه أيضاً.
    final byRoot = await repo.list(categoryUuid: keys.uuid);
    expect(byRoot.map((g) => g.uuid), contains(itemId));
    final bySub = await repo.list(categoryUuid: subId);
    expect(bySub.map((g) => g.uuid), contains(itemId));
    final other = await repo.list(categoryUuid: treeAfter.firstWhere((n) => n.name == 'أخرى').uuid);
    expect(other, isEmpty);
  });

  test('12) v4: تعديل وحذف تصنيف — لا حذف لأي منتوج ولا تغيير للكمية', () async {
    await repo.ensureDefaultCategories();
    final tree = await repo.categoryTree();
    final rootId = tree.firstWhere((n) => n.name == 'أخرى').uuid;
    final subId = await repo.createCategory('متنوعة', parentUuid: rootId);

    final itemId = await repo.createItem(
      GoodsDraft(
        name: 'منتج',
        category: 'متنوعة',
        categoryUuid: subId,
        purchasePrice: 10,
        salePrice: 15,
        qty: 4,
        lowStock: 1,
      ),
    );

    await repo.renameCategory(subId, 'متنوعة 2');
    expect((await repo.listCategories()).any((g) => g.name == 'متنوعة 2'), isTrue);

    // حذف التصنيف: المنتوج يبقى، كميته لا تتغيّر، ويُفرَّغ فقط من التصنيف.
    await repo.deleteCategory(subId);
    final saved = await repo.get(itemId);
    expect(saved, isNotNull);
    expect(saved!.qty, 4);
    expect(saved.categoryUuid, '');
    expect((await repo.listCategories()).any((g) => g.uuid == subId), isFalse);
  });

  test('13) v4: تصنيف مكرّر يُرفض واسم فارغ يُرفض', () async {
    await repo.ensureDefaultCategories();
    await expectLater(repo.createCategory('أخرى'), throwsA(isA<HesabatiException>()));
    await expectLater(repo.createCategory('  '), throwsA(isA<HesabatiException>()));
  });

  test('14) v5: أصناف بأي عمق + نقل السلع بينها + البحث والتصفية', () async {
    await repo.ensureDefaultCategories();
    final tree = await repo.categoryTree();
    final root = tree.firstWhere((n) => n.name == 'الأقفال والحدادة');
    final sub = await repo.createCategory('أسطوانات', parentUuid: root.uuid);
    final subSub = await repo.createCategory('أسطوانة أوروبية', parentUuid: sub);

    final itemId = await repo.createItem(GoodsDraft(
      name: 'أسطوانة',
      category: 'أسطوانة أوروبية',
      categoryUuid: subSub,
      purchasePrice: 40,
      salePrice: 60,
      qty: 5,
    ));

    // الفلترة بالجذر تُرجع ما في الفروع العميقة.
    expect((await repo.list(categoryUuid: root.uuid)).map((g) => g.uuid), contains(itemId));
    expect((await repo.list(categoryUuid: sub.uuid)).map((g) => g.uuid), contains(itemId));
    expect((await repo.list(query: 'أسطوانة')).map((g) => g.uuid), contains(itemId));

    // نقل السلع من فرع إلى صنف آخر.
    final other = tree.firstWhere((n) => n.name == 'أخرى');
    final moved = await repo.moveItems(sub, other.uuid);
    expect(moved, 1);
    final after = (await repo.get(itemId))!;
    expect(after.categoryUuid, other.uuid);
    expect(after.category, 'أخرى');
    expect(after.qty, 5);
  });

  test('15) v5: حذف صنف يحتوي على سلع — نقلها إلى صنف مختار (لا حذف للسلع)', () async {
    await repo.ensureDefaultCategories();
    final tree = await repo.categoryTree();
    final target = tree.firstWhere((n) => n.name == 'المواد الاستهلاكية');
    final root = await repo.createCategory('صنف مؤقت');
    final sub = await repo.createCategory('فرع مؤقت', parentUuid: root);
    final itemId = await repo.createItem(GoodsDraft(
      name: 'سلعة مؤقتة',
      category: 'فرع مؤقت',
      categoryUuid: sub,
      purchasePrice: 10,
      salePrice: 15,
      qty: 7,
    ));

    await repo.deleteCategory(root, moveItemsTo: target.uuid);

    final saved = (await repo.get(itemId))!;
    expect(saved.categoryUuid, target.uuid);
    expect(saved.qty, 7);
    expect((await repo.listCategories()).any((g) => g.uuid == root || g.uuid == sub), isFalse);
  });

  test('16) v5: صورة الصنف تُحفظ وتُزال، والعدّ لكل صنف صحيح', () async {
    await repo.ensureDefaultCategories();
    final tree = await repo.categoryTree();
    final root = tree.firstWhere((n) => n.name == 'المفاتيح ولوازمها');

    await repo.setCategoryImage(root.uuid, List<int>.generate(40, (i) => i));
    var fresh = (await repo.listCategories()).firstWhere((g) => g.uuid == root.uuid);
    expect(fresh.imageB64, isNotEmpty);

    await repo.setCategoryImage(root.uuid, null);
    fresh = (await repo.listCategories()).firstWhere((g) => g.uuid == root.uuid);
    expect(fresh.imageB64, isEmpty);

    await repo.createItem(GoodsDraft(
      name: 'مفتاح',
      category: root.name,
      categoryUuid: root.uuid,
      purchasePrice: 5,
      salePrice: 8,
      qty: 2,
    ));
    final counts = await repo.itemCounts();
    expect(counts[root.uuid], 1);
  });

  test('17) v5: منع النقل إلى صنف داخل نفس الصنف المحذوف', () async {
    final root = await repo.createCategory('جذر');
    final sub = await repo.createCategory('فرع', parentUuid: root);
    await expectLater(
      repo.deleteCategory(root, moveItemsTo: sub),
      throwsA(isA<HesabatiException>()),
    );
    expect((await repo.listCategories()).length, 2);
  });
}
