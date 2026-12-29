import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/demo_session.dart';
import 'package:hesabati/data/goods_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/data/plate_ledger_link.dart';
import 'package:hesabati/data/plates_repository.dart';
import 'package:hesabati/ui/owner/plate_ref.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R53 — لوحة ترقيم السيارات: إضافة/تعديل/حذف، التسبيق والباقي وحالات الأداء،
/// البحث والفلترة، الإحصاءات حسب الفترة، ومنع المبالغ السالبة والتجاوز.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const ownerUid = 'df401832-98cc-4bdd-a065-a106aed94645';

  late Directory dir;
  late DatabaseService service;
  late PlatesRepository repo;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_plates_');
    service = DatabaseService(p.join(dir.path, 'plates.db'));
    await service.database;
    repo = PlatesRepository(service, ownerUid: ownerUid);
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  PlateJobDraft draft({
    String date = '2026-12-23',
    String name = 'أحمد العلوي',
    String cin = 'AB123456',
    String plate = '12345-A-6',
    PlateQuality quality = PlateQuality.frenchLayer,
    double total = 800,
    double paid = 0,
    String? notes,
  }) =>
      PlateJobDraft(
        date: date,
        customerName: name,
        cin: cin,
        plateNo: plate,
        quality: quality,
        total: total,
        paid: paid,
        notes: notes,
      );

  test('1) إضافة عملية: الباقي والحالة يُحسبان تلقائياً وسجل الأداءات صحيح', () async {
    final id = await repo.createJob(draft(total: 800, paid: 300));
    final job = await repo.get(id);
    expect(job, isNotNull);
    expect(job!.total, 800);
    expect(job.paid, 300);
    expect(job.remaining, 500);
    expect(job.status, PlatePayStatus.deposit);
    expect(job.plateNo, '12345-A-6');
    expect(job.quality, PlateQuality.frenchLayer);

    final pays = await repo.payments(id);
    expect(pays, hasLength(1));
    expect(pays.first.amount, 300);
  });

  test('2) الحالات الثلاث: غير مدفوع / تسبيق / مدفوع بالكامل', () async {
    final unpaid = await repo.createJob(draft(plate: '1-A-1', total: 500, paid: 0));
    final deposit = await repo.createJob(draft(plate: '2-A-2', total: 500, paid: 200));
    final paid = await repo.createJob(draft(plate: '3-A-3', total: 500, paid: 500));

    expect((await repo.get(unpaid))!.status, PlatePayStatus.unpaid);
    expect((await repo.get(deposit))!.status, PlatePayStatus.deposit);
    expect((await repo.get(paid))!.status, PlatePayStatus.paid);
    expect((await repo.get(paid))!.remaining, 0);

    expect((await repo.list(status: PlatePayStatus.deposit)).single.uuid, deposit);
    expect((await repo.list(status: PlatePayStatus.unpaid)).single.uuid, unpaid);
    expect((await repo.list(status: PlatePayStatus.paid)).single.uuid, paid);
  });

  test('3) منع المبالغ السالبة ومنع تجاوز المدفوع للثمن الإجمالي', () async {
    expect(
      () => repo.createJob(draft(total: -1)),
      throwsA(isA<HesabatiException>()),
    );
    expect(
      () => repo.createJob(draft(total: 100, paid: -5)),
      throwsA(isA<HesabatiException>()),
    );
    expect(
      () => repo.createJob(draft(total: 100, paid: 150)),
      throwsA(isA<HesabatiException>()),
    );
    expect(
      () => repo.createJob(draft(name: '  ')),
      throwsA(isA<HesabatiException>()),
    );
    expect(
      () => repo.createJob(draft(plate: '')),
      throwsA(isA<HesabatiException>()),
    );
  });

  test('4) الأداءات: إضافة دفعة ترفع المدفوع وتغيّر الحالة، وتُرفض الزيادة عن الإجمالي', () async {
    final id = await repo.createJob(draft(total: 1000, paid: 0));
    await repo.addPayment(jobUuid: id, amount: 400, date: '2026-12-23', note: 'دفعة أولى');
    var job = await repo.get(id);
    expect(job!.paid, 400);
    expect(job.remaining, 600);
    expect(job.status, PlatePayStatus.deposit);

    await repo.addPayment(jobUuid: id, amount: 600, date: '2026-12-24');
    job = await repo.get(id);
    expect(job!.paid, 1000);
    expect(job.remaining, 0);
    expect(job.status, PlatePayStatus.paid);
    expect(await repo.payments(id), hasLength(2));

    expect(
      () => repo.addPayment(jobUuid: id, amount: 1, date: '2026-12-24'),
      throwsA(isA<HesabatiException>()),
    );
    expect(
      () => repo.addPayment(jobUuid: id, amount: 0, date: '2026-12-24'),
      throwsA(isA<HesabatiException>()),
    );

    // حذف دفعة يعيد الحساب
    final pays = await repo.payments(id);
    await repo.deletePayment(pays.first.uuid);
    job = await repo.get(id);
    expect(job!.paid, 600);
    expect(job.status, PlatePayStatus.deposit);
  });

  test('5) تعديل العملية: تغيير الإجمالي والمدفوع مع مطابقة سجل الأداءات', () async {
    final id = await repo.createJob(draft(total: 600, paid: 200));
    await repo.updateJob(id, draft(total: 700, paid: 300, name: 'أحمد العلوي المحدّث'));
    var job = await repo.get(id);
    expect(job!.total, 700);
    expect(job.paid, 300);
    expect(job.customerName, 'أحمد العلوي المحدّث');
    expect(job.remaining, 400);

    // تقليل المدفوع لا يخلق مبالغ سالبة
    await repo.updateJob(id, draft(total: 700, paid: 100));
    job = await repo.get(id);
    expect(job!.paid, 100);
    final pays = await repo.payments(id);
    expect(pays.fold<double>(0, (s, e) => s + e.amount), 100);
    expect(pays.every((e) => e.amount > 0), isTrue);
  });

  test('6) حذف العملية يحذف أداءاتها ولا يمسّ غيرها', () async {
    final a = await repo.createJob(draft(plate: 'A-1', total: 100, paid: 50));
    final b = await repo.createJob(draft(plate: 'B-2', total: 200, paid: 100));
    await repo.deleteJob(a);
    expect(await repo.get(a), isNull);
    expect(await repo.payments(a), isEmpty);
    expect(await repo.get(b), isNotNull);

    final db = await service.database;
    final orphans = await db.query('plate_payments', where: 'job_uuid = ?', whereArgs: <Object?>[a]);
    expect(orphans, isEmpty);
  });

  test('7) البحث والفلترة (اسم/CIN/لوحة) وحسب الجودة', () async {
    await repo.createJob(draft(name: 'سعيد', cin: 'AA111', plate: '1000-A-1', quality: PlateQuality.germanLayer));
    await repo.createJob(draft(name: 'فاطمة', cin: 'BB222', plate: '2000-B-2', quality: PlateQuality.frenchPaint));
    await repo.createJob(draft(name: 'يوسف', cin: 'CC333', plate: '3000-C-3', quality: PlateQuality.germanPaint));

    expect((await repo.list(query: 'سعيد')).single.customerName, 'سعيد');
    expect((await repo.list(query: 'BB222')).single.customerName, 'فاطمة');
    expect((await repo.list(query: '3000')).single.customerName, 'يوسف');
    expect((await repo.list(quality: PlateQuality.germanLayer)).single.customerName, 'سعيد');
    expect(await repo.list(query: 'لا يوجد'), isEmpty);
  });

  test('8) الإحصاءات: العدد والمبيعات والمقبوض والمتبقي، وحسب الفترة', () async {
    await repo.createJob(draft(date: '2026-12-01', plate: '1', total: 1000, paid: 1000));
    await repo.createJob(draft(date: '2026-12-15', plate: '2', total: 500, paid: 200));
    await repo.createJob(draft(date: '2026-12-23', plate: '3', total: 300, paid: 0));

    final all = await repo.stats();
    expect(all.count, 3);
    expect(all.totalSales, 1800);
    expect(all.totalPaid, 1200);
    expect(all.totalRemaining, 600);

    final december = await repo.stats(from: '2026-12-01', to: '2026-12-31');
    expect(december.count, 3);

    final week = await repo.stats(from: '2026-12-20', to: '2026-12-31');
    expect(week.count, 1);
    expect(week.totalSales, 300);
    expect(week.totalRemaining, 300);
  });

  test('9) الجداول المالية لا تتأثر بعمليات الترقيم', () async {
    await repo.createJob(draft(total: 900, paid: 900));
    final db = await service.database;
    for (final table in <String>['shop_days', 'transfers', 'home_income', 'openings']) {
      expect(await db.query(table), isEmpty, reason: '$table يجب أن يبقى فارغاً');
    }
  });

  test('10) كل تعديل يُسجَّل في سجل المزامنة', () async {
    final id = await repo.createJob(draft(total: 300, paid: 100));
    await repo.addPayment(jobUuid: id, amount: 100, date: '2026-12-24');
    await repo.updateJob(id, draft(total: 300, paid: 250));
    await repo.deleteJob(id);

    final db = await service.database;
    final ops = await db.query('_ops', where: 'entity IN (?, ?)', whereArgs: <Object?>['plate_jobs', 'plate_payments']);
    expect(ops, isNotEmpty);
    final types = ops.map((o) => o['op_type']).toSet();
    expect(types.contains('insert'), isTrue);
    expect(types.contains('update'), isTrue);
    expect(types.contains('delete'), isTrue);
    // ولا عملية واحدة في كيانات الدفتر المالي
    final financial = await db.query(
      '_ops',
      where: 'entity IN (?, ?, ?)',
      whereArgs: <Object?>['shop_days', 'transfers', 'openings'],
    );
    expect(financial, isEmpty);
  });

  test('10) v4: نوع المركبة وأرقام/حروف/عمالة اللوحة والكاج والتركيب تُحفظ وتعود', () async {
    final id = await repo.createJob(
      const PlateJobDraft(
        date: '2026-12-23',
        customerName: 'يوسف الإدريسي',
        cin: 'CD987654',
        plateNo: '',
        quality: PlateQuality.germanPaint,
        total: 1200,
        paid: 400,
        vehicle: PlateVehicle.motorcycle,
        plateDigits: '48213',
        plateLetters: 'أ ب ج',
        platePrefecture: '6',
        cage: PlateCage.motorcycleNormal,
        installation: true,
      ),
    );
    final job = await repo.get(id);
    expect(job, isNotNull);
    expect(job!.vehicle, PlateVehicle.motorcycle);
    expect(job.plateDigits, '48213');
    expect(job.plateLetters, 'أ ب ج');
    expect(job.platePrefecture, '6');
    expect(job.cage, PlateCage.motorcycleNormal);
    expect(job.installation, isTrue);
    expect(job.quality, PlateQuality.germanPaint);
    // النص الموحّد يُبنى من الأجزاء حين يُترك الحقل النصي فارغاً.
    expect(job.plateNo.contains('48213'), isTrue);
    expect(job.plateNo.contains('6'), isTrue);
    expect(job.digitsText, '48213');
    expect(job.prefectureText, '6');
  });

  test('11) v4: نوع/كاج مختلفان لكل عملية، والقيم القديمة تبقى افتراضية (سيارة/بدون كاج)', () async {
    final car = await repo.createJob(
      const PlateJobDraft(
        date: '2026-12-23',
        customerName: 'سيارة',
        cin: '',
        plateNo: '54321-ب-40',
        quality: PlateQuality.frenchPaint,
        total: 500,
        paid: 500,
        vehicle: PlateVehicle.car,
        plateDigits: '54321',
        plateLetters: 'ب',
        platePrefecture: '40',
        cage: PlateCage.carNormal,
      ),
    );
    final bike = await repo.createJob(
      const PlateJobDraft(
        date: '2026-12-23',
        customerName: 'دراجة',
        cin: '',
        plateNo: '',
        quality: PlateQuality.germanLayer,
        total: 300,
        paid: 0,
        vehicle: PlateVehicle.motorcycle,
        plateDigits: '777',
      ),
    );
    final a = await repo.get(car);
    final b = await repo.get(bike);
    expect(a!.vehicle, PlateVehicle.car);
    expect(a.cage, PlateCage.carNormal);
    expect(a.installation, isFalse);
    expect(b!.vehicle, PlateVehicle.motorcycle);
    expect(b.cage, PlateCage.none);
    expect(b.plateLetters, '');
    // الكاج المتاح لكل نوع مركبة.
    expect(PlateCage.forVehicle(PlateVehicle.car), contains(PlateCage.carNormal));
    expect(PlateCage.forVehicle(PlateVehicle.car), isNot(contains(PlateCage.motorcycleNormal)));
    expect(PlateCage.forVehicle(PlateVehicle.motorcycle), contains(PlateCage.motorcycleNormal));
  });

  test('12) v4: تعديل عملية يحفظ الأجزاء الجديدة دون المساس بالمبالغ', () async {
    final id = await repo.createJob(draft(total: 900, paid: 200));
    await repo.updateJob(
      id,
      const PlateJobDraft(
        date: '2026-12-24',
        customerName: 'أحمد العلوي',
        cin: 'AB123456',
        plateNo: '',
        quality: PlateQuality.germanLayer,
        total: 900,
        paid: 200,
        vehicle: PlateVehicle.motorcycle,
        plateDigits: '13579',
        plateLetters: 'ج د',
        platePrefecture: 'فاس',
        cage: PlateCage.motorcycleNormal,
        installation: true,
      ),
    );
    final job = (await repo.get(id))!;
    expect(job.total, 900);
    expect(job.paid, 200);
    expect(job.remaining, 700);
    expect(job.vehicle, PlateVehicle.motorcycle);
    expect(job.plateDigits, '13579');
    expect(job.platePrefecture, 'فاس');
    expect(job.cage, PlateCage.motorcycleNormal);
    expect(job.installation, isTrue);
  });

  test('13) v5: مواد من المخزون — خصم تلقائي + تكلفة + حركة مخزون', () async {
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final plateItem = await goods.createItem(const GoodsDraft(
      name: 'لوحة معدنية',
      category: 'مواد',
      purchasePrice: 50,
      salePrice: 70,
      qty: 10,
    ));
    final cageItem = await goods.createItem(const GoodsDraft(
      name: 'كاج عادي',
      category: 'مواد',
      purchasePrice: 30,
      salePrice: 45,
      qty: 5,
    ));

    final id = await repo.createJob(PlateJobDraft(
      date: '2026-12-23',
      customerName: 'أحمد',
      cin: 'AB1',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 900,
      paid: 0,
      vehicle: PlateVehicle.car,
      plateDigits: '12345',
      platePrefecture: '6',
      materials: <PlateMaterialDraft>[
        PlateMaterialDraft(goodsUuid: plateItem, qty: 2),
        PlateMaterialDraft(goodsUuid: cageItem, qty: 1),
      ],
    ));

    final job = (await repo.get(id))!;
    expect(job.materialsCost, 130); // 2×50 + 1×30
    expect((await goods.get(plateItem))!.qty, 8);
    expect((await goods.get(cageItem))!.qty, 4);

    final mats = await repo.materials(id);
    expect(mats, hasLength(2));
    expect(mats.map((m) => m.jobUuid).toSet(), <String>{id});

    // حركة شراء افتتاحية + حركة استهلاك الترقيم.
    final moves = await goods.moves(plateItem);
    expect(moves, hasLength(2));
    expect(
      moves.any((m) => m.delta == -2 && (m.reason ?? '').contains('استهلاك ترقيم')),
      isTrue,
    );
  });

  test('14) v5: لا خصم مزدوج عند تعديل العملية أو إعادة الحفظ بنفس المواد', () async {
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final item = await goods.createItem(const GoodsDraft(
      name: 'لوحة معدنية',
      category: '',
      purchasePrice: 40,
      salePrice: 60,
      qty: 10,
    ));

    List<PlateMaterialDraft> mats(double qty) =>
        <PlateMaterialDraft>[PlateMaterialDraft(goodsUuid: item, qty: qty)];

    final id = await repo.createJob(PlateJobDraft(
      date: '2026-12-23',
      customerName: 'سعاد',
      cin: '',
      plateNo: '',
      quality: PlateQuality.germanPaint,
      total: 500,
      paid: 0,
      plateDigits: '55555',
      materials: mats(3),
    ));
    expect((await goods.get(item))!.qty, 7);

    // نفس المواد مرّة أخرى: الفارق صفر ⇒ لا خصم جديد ولا حركة جديدة.
    await repo.updateJob(id, PlateJobDraft(
      date: '2026-12-23',
      customerName: 'سعاد',
      cin: '',
      plateNo: '',
      quality: PlateQuality.germanPaint,
      total: 500,
      paid: 0,
      plateDigits: '55555',
      materials: mats(3),
    ));
    expect((await goods.get(item))!.qty, 7);
    expect(await goods.moves(item), hasLength(2));

    // تخفيض الكمية إلى 1: يُرجَع الفارق فقط.
    await repo.updateJob(id, PlateJobDraft(
      date: '2026-12-23',
      customerName: 'سعاد',
      cin: '',
      plateNo: '',
      quality: PlateQuality.germanPaint,
      total: 500,
      paid: 0,
      plateDigits: '55555',
      materials: mats(1),
    ));
    expect((await goods.get(item))!.qty, 9);
    expect((await repo.get(id))!.materialsCost, 40);
    // شراء افتتاحي + استهلاك + إرجاع الفارق.
    expect(await goods.moves(item), hasLength(3));
  });

  test('15) v5/R61: منع استهلاك أكثر من المتوفر دائماً — لا مخزون سالب', () async {
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final item = await goods.createItem(const GoodsDraft(
      name: 'كاج بلوغو',
      category: '',
      purchasePrice: 80,
      salePrice: 120,
      qty: 1,
    ));

    await expectLater(
      repo.createJob(PlateJobDraft(
        date: '2026-12-23',
        customerName: 'رفض',
        cin: '',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 300,
        paid: 0,
        plateDigits: '77777',
        materials: <PlateMaterialDraft>[PlateMaterialDraft(goodsUuid: item, qty: 2)],
      )),
      throwsA(isA<HesabatiException>()),
    );
    expect((await goods.get(item))!.qty, 1);
    expect(await repo.list(), isEmpty); // لم تُحفظ عملية ولا خصم.

    // حتى مع allowNegative: true (بقايا الواجهة القديمة) يُرفض الخصم السالب.
    await expectLater(
      repo.createJob(PlateJobDraft(
        date: '2026-12-23',
        customerName: 'سماح مرفوض',
        cin: '',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 300,
        paid: 0,
        plateDigits: '77777',
        allowNegative: true,
        materials: <PlateMaterialDraft>[PlateMaterialDraft(goodsUuid: item, qty: 2)],
      )),
      throwsA(isA<HesabatiException>()),
    );
    expect((await goods.get(item))!.qty, 1);
    expect(await repo.list(), isEmpty);

    // عملية في حدود المتوفر تُقبل وتُصفّر المخزون.
    final id = await repo.createJob(PlateJobDraft(
      date: '2026-12-23',
      customerName: 'مسموح',
      cin: '',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 300,
      paid: 0,
      plateDigits: '77777',
      materials: <PlateMaterialDraft>[PlateMaterialDraft(goodsUuid: item, qty: 1)],
    ));
    expect((await goods.get(item))!.qty, 0);
    expect((await repo.get(id))!.materialsCost, 80);
  });

  test('16) v5: حذف العملية يعيد المواد إلى المخزون', () async {
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final item = await goods.createItem(const GoodsDraft(
      name: 'لوحة',
      category: '',
      purchasePrice: 25,
      salePrice: 40,
      qty: 4,
    ));
    final id = await repo.createJob(PlateJobDraft(
      date: '2026-12-23',
      customerName: 'حذف',
      cin: '',
      plateNo: '',
      quality: PlateQuality.frenchPaint,
      total: 200,
      paid: 0,
      plateDigits: '11111',
      materials: <PlateMaterialDraft>[PlateMaterialDraft(goodsUuid: item, qty: 3)],
    ));
    expect((await goods.get(item))!.qty, 1);

    await repo.deleteJob(id);
    expect((await goods.get(item))!.qty, 4);
    expect(await repo.materials(id), isEmpty);
    expect(await repo.list(), isEmpty);
  });

  test('17) v5: لوغوهات — إضافة، افتراضي للسيارة/الدراجة، تعديل، حذف', () async {
    final carLogo = await repo.addLogo(
      name: 'لوغو الشركة',
      bytes: List<int>.generate(64, (i) => i),
      makeDefault: true,
      vehicle: PlateVehicle.car,
    );
    final motoLogo = await repo.addLogo(
      name: 'لوغو الدراجة',
      bytes: List<int>.generate(32, (i) => i + 1),
    );
    expect(await repo.logos(), hasLength(2));
    expect((await repo.defaultLogo(PlateVehicle.car))!.uuid, carLogo);
    expect(await repo.defaultLogo(PlateVehicle.motorcycle), isNull);

    await repo.setDefaultLogo(motoLogo, PlateVehicle.motorcycle);
    expect((await repo.defaultLogo(PlateVehicle.motorcycle))!.uuid, motoLogo);
    // تعيين افتراضي جديد للسيارة يلغي القديم.
    await repo.setDefaultLogo(motoLogo, PlateVehicle.car);
    expect((await repo.defaultLogo(PlateVehicle.car))!.uuid, motoLogo);
    expect((await repo.defaultLogo(PlateVehicle.motorcycle))!.uuid, motoLogo);

    await repo.renameLogo(motoLogo, 'لوغو جديد');
    expect((await repo.logo(motoLogo))!.name, 'لوغو جديد');

    await repo.deleteLogo(motoLogo);
    expect(await repo.logo(motoLogo), isNull);
    expect(await repo.logos(), hasLength(1));
  });

  test('18) v6: عدد اللوحات تلقائي (سيارة 2 / دراجة 1) واستهلاك محسوب', () {
    expect(PlatesRepository.plateCountFor(PlateVehicle.car), 2);
    expect(PlatesRepository.plateCountFor(PlateVehicle.motorcycle), 1);

    final car = PlatesRepository.autoMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.carNormal,
      plateGoods: 'plate-1',
      cageGoods: 'cage-1',
    );
    expect(car, hasLength(2));
    expect(car.first.qty, 2);
    expect(car.first.role, PlateMaterialRole.plate);
    expect(car.last.qty, 2);
    expect(car.last.role, PlateMaterialRole.cage);

    final moto = PlatesRepository.autoMaterials(
      vehicle: PlateVehicle.motorcycle,
      cage: PlateCage.motorcycleNormal,
      plateGoods: 'plate-1',
      cageGoods: 'cage-1',
    );
    expect(moto.map((m) => m.qty), <double>[1, 1]);

    // بدون كاج ⇒ لا مادة كاج إطلاقاً.
    final noCage = PlatesRepository.autoMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.none,
      plateGoods: 'plate-1',
      cageGoods: 'cage-1',
    );
    expect(noCage, hasLength(1));
    expect(noCage.single.role, PlateMaterialRole.plate);

    // بلوغو ⇒ مادة لوغو بعدد اللوحات.
    final logo = PlatesRepository.autoMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.logo,
      plateGoods: 'plate-1',
      cageGoods: 'cage-1',
      logoGoods: 'logo-1',
      extras: <PlateMaterialDraft>[
        PlateMaterialDraft(goodsUuid: 'screw-1', qty: 4),
      ],
    );
    expect(logo, hasLength(4));
    expect(logo[2].qty, 2);
    expect(logo[2].role, PlateMaterialRole.logo);
    expect(logo.last.role, PlateMaterialRole.extra);
  });

  test('19) v6: الحروف العربية واللاتينية مرتبطة (أ/A، ب/B…)', () {
    expect(latinForArabicLetters('أ ب ج'), 'A B C');
    expect(arabicForLatinLetters('A B C'), 'أ ب ج');
    expect(platePairFor('ب')!.lat, 'B');
    expect(platePairFor('D')!.ar, 'د');
    expect(latinForArabicLetters('أ ب ج'), isNot('A C B'));
    expect(kPlateLetterPairs.length, greaterThanOrEqualTo(26));
    expect(kPlatePrefectures.contains('6'), isTrue);
  });

  test('20) v6: ماركة السيارة تحدد اللوغو المقترح', () async {
    final dacia = await repo.addLogo(
      name: 'Dacia',
      bytes: List<int>.generate(32, (i) => i),
    );
    final renault = await repo.addLogo(
      name: 'Renault',
      bytes: List<int>.generate(32, (i) => i + 2),
      makeDefault: true,
      vehicle: PlateVehicle.car,
    );
    final logos = await repo.logos();
    expect(
      PlatesRepository.suggestLogo(logos: logos, vehicle: PlateVehicle.car, brand: 'Dacia')!.uuid,
      dacia,
    );
    // ماركة بلا لوغو ⇒ الافتراضي للسيارة.
    expect(
      PlatesRepository.suggestLogo(logos: logos, vehicle: PlateVehicle.car, brand: 'Fiat')!.uuid,
      renault,
    );
  });

  test('21) v6: ماركة جديدة تُضاف يدوياً وتُحفظ لكل نوع مركبة', () async {
    await repo.addBrand('Tesla', PlateVehicle.car);
    final carBrands = await repo.brands(vehicle: PlateVehicle.car);
    expect(carBrands.contains('Tesla'), isTrue);
    expect(carBrands.contains('Dacia'), isTrue);
    final motoBrands = await repo.brands(vehicle: PlateVehicle.motorcycle);
    expect(motoBrands.contains('Tesla'), isFalse);
    expect(motoBrands.contains('Yamaha'), isTrue);
    // لا تكرار.
    await repo.addBrand('tesla', PlateVehicle.car);
    final again = await repo.brands(vehicle: PlateVehicle.car);
    expect(again.where((b) => b.toLowerCase() == 'tesla'), hasLength(1));
  });

  test('22) v6: تغيير المركبة/الكاج يعيد حساب الاستهلاك بلا خصم مزدوج', () async {
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final plateItem = await goods.createItem(const GoodsDraft(
      name: 'لوحة', category: '', purchasePrice: 50, salePrice: 70, qty: 10,
    ));
    final cageItem = await goods.createItem(const GoodsDraft(
      name: 'كاج', category: '', purchasePrice: 30, salePrice: 45, qty: 8,
    ));

    final carMats = PlatesRepository.autoMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.carNormal,
      plateGoods: plateItem,
      cageGoods: cageItem,
    );
    final id = await repo.createJob(PlateJobDraft(
      date: '2027-04-01',
      customerName: 'سيارة',
      cin: 'C1',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 900,
      paid: 0,
      plateDigits: '45780',
      vehicle: PlateVehicle.car,
      cage: PlateCage.carNormal,
      materials: carMats,
    ));
    expect((await goods.get(plateItem))!.qty, 8); // 10 − 2
    expect((await goods.get(cageItem))!.qty, 6); // 8 − 2
    expect((await repo.get(id))!.plateCount, 2);

    // إعادة الحفظ بنفس المواد ⇒ لا خصم إضافي.
    await repo.updateJob(id, PlateJobDraft(
      date: '2027-04-01',
      customerName: 'سيارة',
      cin: 'C1',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 900,
      paid: 0,
      plateDigits: '45780',
      vehicle: PlateVehicle.car,
      cage: PlateCage.carNormal,
      materials: carMats,
    ));
    expect((await goods.get(plateItem))!.qty, 8);

    // تحويل إلى دراجة ⇒ لوحة واحدة وكاج واحد ⇒ إرجاع الفارق.
    final motoMats = PlatesRepository.autoMaterials(
      vehicle: PlateVehicle.motorcycle,
      cage: PlateCage.motorcycleNormal,
      plateGoods: plateItem,
      cageGoods: cageItem,
    );
    await repo.updateJob(id, PlateJobDraft(
      date: '2027-04-01',
      customerName: 'سيارة',
      cin: 'C1',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 900,
      paid: 0,
      plateDigits: '45780',
      vehicle: PlateVehicle.motorcycle,
      cage: PlateCage.motorcycleNormal,
      materials: motoMats,
    ));
    expect((await goods.get(plateItem))!.qty, 9);
    expect((await goods.get(cageItem))!.qty, 7);
    final job = (await repo.get(id))!;
    expect(job.vehicle, PlateVehicle.motorcycle);
    expect(job.plateCount, 1);
  });

  test('23) v6: بدون كاج لا يُخصم كاج، ونقص المخزون يوقف الحفظ برسالة واضحة', () async {
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final plateItem = await goods.createItem(const GoodsDraft(
      name: 'لوحة', category: '', purchasePrice: 50, salePrice: 70, qty: 5,
    ));
    final cageItem = await goods.createItem(const GoodsDraft(
      name: 'كاج', category: '', purchasePrice: 30, salePrice: 45, qty: 5,
    ));

    final noCage = PlatesRepository.autoMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.none,
      plateGoods: plateItem,
      cageGoods: cageItem,
    );
    await repo.createJob(PlateJobDraft(
      date: '2027-04-02',
      customerName: 'بدون كاج',
      cin: 'C2',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 700,
      paid: 0,
      plateDigits: '11122',
      vehicle: PlateVehicle.car,
      cage: PlateCage.none,
      materials: noCage,
    ));
    expect((await goods.get(plateItem))!.qty, 3);
    expect((await goods.get(cageItem))!.qty, 5);

    // نقص واضح في رسالة الرفض (المطلوب 10 والمتوفر 3).
    final tooMany = <PlateMaterialDraft>[
      PlateMaterialDraft(goodsUuid: plateItem, qty: 10, role: PlateMaterialRole.plate),
    ];
    late String message;
    try {
      await repo.createJob(PlateJobDraft(
        date: '2027-04-02',
        customerName: 'نقص',
        cin: 'C3',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 700,
        paid: 0,
        plateDigits: '11123',
        vehicle: PlateVehicle.car,
        cage: PlateCage.none,
        materials: tooMany,
      ));
    } catch (e) {
      message = '$e';
    }
    expect(message, contains('لا تكفي'));
    expect(message, contains('لوحة'));
    expect((await goods.get(plateItem))!.qty, 3); // لا خصم جزئي.
  });

  test('24) v6: بيانات الزبون/المركبة والتركيب تُحفظ، والأرصدة المالية لا تُمس', () async {
    final id = await repo.createJob(const PlateJobDraft(
      date: '2027-04-03',
      customerName: 'يوسف',
      cin: 'K123456',
      plateNo: '',
      quality: PlateQuality.germanLayer,
      total: 1200,
      paid: 400,
      plateDigits: '45872',
      plateLetters: 'أ ب ج',
      plateLatin: 'A B C',
      platePrefecture: '6',
      vehicle: PlateVehicle.car,
      cage: PlateCage.logo,
      paymentMethod: 'تحويل',
      brand: 'Dacia',
      model: 'Logan',
      phone: '0612345678',
      installation: true,
      installationPrice: 150,
    ));
    final job = (await repo.get(id))!;
    expect(job.brand, 'Dacia');
    expect(job.model, 'Logan');
    expect(job.phone, '0612345678');
    expect(job.installationPrice, 150);
    expect(job.installation, isTrue);
    expect(job.plateCount, 2);
    expect(job.plateLetters, 'أ ب ج');
    expect(job.plateLatin, 'A B C');
    expect(job.remaining, 800);
    final pays = await repo.payments(id);
    expect(pays, hasLength(1));
    expect(pays.single.note ?? '', contains('تحويل'));

    // لا مساس بجداول المحل/البيت/البنك.
    final db = await service.database;
    for (final table in <String>['shop_days', 'shop_expenses', 'shop_goods', 'home_income', 'home_expenses', 'transfers']) {
      final rows = await db.query(table, limit: 1);
      expect(rows, isEmpty, reason: table);
    }
  });

  test('25) v6: اختيار ماركة سيارة وحفظها وظهورها في التفاصيل', () async {
    final id = await repo.createJob(const PlateJobDraft(
      date: '2027-05-01',
      customerName: 'ماركة',
      cin: 'M1',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 500,
      paid: 0,
      plateDigits: '12345',
      plateLetters: 'أ ب ج',
      plateLatin: 'A B C',
      platePrefecture: '6',
      brand: 'Peugeot',
      model: '208',
    ));
    final job = (await repo.get(id))!;
    expect(job.brand, 'Peugeot');
    expect(job.model, '208');
    final listed = await repo.list(query: 'ماركة');
    expect(listed.single.brand, 'Peugeot');

    // الماركة المضافة يدوياً تبقى متاحة في القائمة.
    await repo.addBrand('Sandero Stepway', PlateVehicle.car);
    final brands = await repo.brands(vehicle: PlateVehicle.car);
    expect(brands.contains('Sandero Stepway'), isTrue);
    expect(brands.contains('Toyota'), isTrue);
  });

  test('26) v6/R62: أرقام التسجيل من 0 إلى 99999 (5 أرقام كحد أقصى)', () {
    expect(sanitizePlateDigits('123456'), '12345');
    expect(sanitizePlateDigits('12a34-56'), '12345');
    expect(sanitizePlateDigits('abc'), '');
    expect(sanitizePlateDigits('١٢٣٤٥'), ''); // أرقام هندية مرفوضة
    expect(isValidPlateDigits('12345'), isTrue);
    expect(isValidPlateDigits('1234'), isTrue); // مقبول: أقل من خمسة أرقام
    expect(isValidPlateDigits('123456'), isFalse);
    expect(isValidPlateDigits('12 45'), isFalse);
  });

  test('27) v6: الحروف العربية واللاتينية تُحفظ معاً وتظهر في اللوحة', () async {
    final id = await repo.createJob(const PlateJobDraft(
      date: '2027-05-02',
      customerName: 'حروف',
      cin: 'H1',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 400,
      paid: 0,
      plateDigits: '45872',
      plateLetters: 'أ ب ج',
      plateLatin: 'A B C',
      platePrefecture: '6',
      brand: 'Dacia',
    ));
    final job = (await repo.get(id))!;
    expect(job.plateLetters, 'أ ب ج');
    expect(job.plateLatin, 'A B C');
    expect(job.lettersText, 'أ ب ج');
    // الحروف اللاتينية مرتبطة بالعربية وليست نصاً حرّاً.
    expect(latinForArabicLetters(job.plateLetters), job.plateLatin);
    expect(platePairFor('ج')!.lat, 'C');
  });

  test('28) v6: العمالة تُحفظ وتظهر في اللوحة والمعاينة', () async {
    final id = await repo.createJob(const PlateJobDraft(
      date: '2027-05-03',
      customerName: 'عمالة',
      cin: 'P1',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 400,
      paid: 0,
      plateDigits: '24680',
      plateLetters: 'د هـ',
      plateLatin: 'D E',
      platePrefecture: 'فاس',
      brand: 'Renault',
    ));
    final job = (await repo.get(id))!;
    expect(job.platePrefecture, 'فاس');
    expect(job.prefectureText, 'فاس');
    expect(kPlatePrefectures.contains('فاس'), isTrue);
  });

  test('29) v7: المواد تُدار من السلع بالأدوار وتُستهلك تلقائياً حسب المركبة', () async {
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final plateGoods = await goods.createItem(const GoodsDraft(
      name: 'لوحة خام',
      category: 'مواد',
      purchasePrice: 50,
      salePrice: 70,
      qty: 10,
      plateRole: GoodsPlateRole.plate,
    ));
    final cageCarGoods = await goods.createItem(const GoodsDraft(
      name: 'كاج سيارة',
      category: 'مواد',
      purchasePrice: 30,
      salePrice: 45,
      qty: 10,
      plateRole: GoodsPlateRole.cageCar,
    ));
    final cageMotoGoods = await goods.createItem(const GoodsDraft(
      name: 'كاج دراجة',
      category: 'مواد',
      purchasePrice: 20,
      salePrice: 35,
      qty: 10,
      plateRole: GoodsPlateRole.cageMoto,
    ));

    // سيارة + كاج ⇒ لوحتان + كاجان (كاج السيارة فقط).
    final carMats = await repo.resolveMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.carNormal,
      plateUuid: plateGoods,
      cageUuid: cageCarGoods,
    );
    expect(carMats, hasLength(2));
    expect(carMats.first.qty, 2);
    expect(carMats.map((m) => m.goodsUuid).contains(cageMotoGoods), isFalse);

    final carId = await repo.createJob(PlateJobDraft(
      date: '2027-05-04',
      customerName: 'سيارة',
      cin: 'C9',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 900,
      paid: 0,
      plateDigits: '11111',
      cage: PlateCage.carNormal,
      vehicle: PlateVehicle.car,
      materials: carMats,
    ));
    expect((await goods.get(plateGoods))!.qty, 8);
    expect((await goods.get(cageCarGoods))!.qty, 8);
    expect((await goods.get(cageMotoGoods))!.qty, 10);

    // دراجة + كاج ⇒ لوحة واحدة + كاج واحد (كاج الدراجة فقط).
    final motoMats = await repo.resolveMaterials(
      vehicle: PlateVehicle.motorcycle,
      cage: PlateCage.motorcycleNormal,
      plateUuid: plateGoods,
      cageUuid: cageMotoGoods,
    );
    expect(motoMats, hasLength(2));
    expect(motoMats.first.qty, 1);
    await repo.createJob(PlateJobDraft(
      date: '2027-05-05',
      customerName: 'دراجة',
      cin: 'M9',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 500,
      paid: 0,
      plateDigits: '22222',
      cage: PlateCage.motorcycleNormal,
      vehicle: PlateVehicle.motorcycle,
      materials: motoMats,
    ));
    expect((await goods.get(plateGoods))!.qty, 7);
    expect((await goods.get(cageMotoGoods))!.qty, 9);
    expect((await goods.get(cageCarGoods))!.qty, 8);

    // بدون كاج ⇒ لا استهلاك كاج على الإطلاق.
    final noCage = await repo.resolveMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.none,
      plateUuid: plateGoods,
    );
    expect(noCage, hasLength(1));

    // لا مخزون ثانٍ: كل المواد مرتبطة بسلع المخزون نفسها.
    final db = await service.database;
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE '%stock%'",
    );
    expect(tables.length, 1);
    expect(await repo.materials(carId), hasLength(2));
  });

  test('30) v7: تعديل العملية لا يخصم مرتين، والحذف يعيد الكميات', () async {
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final plateGoods = await goods.createItem(const GoodsDraft(
      name: 'لوحة خام',
      category: 'مواد',
      purchasePrice: 40,
      salePrice: 60,
      qty: 10,
      plateRole: GoodsPlateRole.plate,
    ));
    final mats = await repo.resolveMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.none,
      plateUuid: plateGoods,
    );
    expect(mats.single.goodsUuid, plateGoods);

    PlateJobDraft draft() => PlateJobDraft(
          date: '2027-05-06',
          customerName: 'تعديل',
          cin: 'U1',
          plateNo: '',
          quality: PlateQuality.frenchLayer,
          total: 600,
          paid: 0,
          plateDigits: '33333',
          vehicle: PlateVehicle.car,
          cage: PlateCage.none,
          materials: mats,
        );

    final id = await repo.createJob(draft());
    expect((await goods.get(plateGoods))!.qty, 8);
    await repo.updateJob(id, draft());
    expect((await goods.get(plateGoods))!.qty, 8); // بلا خصم مزدوج
    await repo.deleteJob(id);
    expect((await goods.get(plateGoods))!.qty, 10); // إرجاع كامل
    expect((await goods.get(plateGoods))!.qty, (await goods.get(plateGoods))!.qty);
  });

  test('31) demo: وضع التجربة يكتب في الذاكرة فقط ولا يمس قاعدة الجهاز', () async {
    // قاعدة الجهاز (الملف) تبقى فارغة قبل التجربة.
    expect(await repo.list(), isEmpty);
    final fileGoods = GoodsRepository(service, ownerUid: ownerUid);
    final realItem = await fileGoods.createItem(const GoodsDraft(
      name: 'سلعة حقيقية',
      category: 'مواد',
      purchasePrice: 10,
      salePrice: 20,
      qty: 5,
    ));
    final before = (await fileGoods.get(realItem))!.qty;

    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      expect(demo.active.value, isTrue);
      expect(demo.plates, isNotNull);
      final demoPlates = demo.plates!;
      final demoGoods = demo.goods!;
      final demoItems = await demoGoods.list();
      expect(demoItems, isNotEmpty);
      final plateItem = demoItems.firstWhere((g) => g.plateRole == GoodsPlateRole.plate);
      final cageItem = demoItems.firstWhere((g) => g.plateRole == GoodsPlateRole.cageCar);

      final mats = await demoPlates.resolveMaterials(
        vehicle: PlateVehicle.car,
        cage: PlateCage.carNormal,
        plateUuid: plateItem.uuid,
        cageUuid: cageItem.uuid,
      );
      final plateMat = mats.firstWhere((m) => m.role == GoodsPlateRole.plate);
      expect(plateMat.qty, 2);
      expect(mats.where((m) => m.role == PlateMaterialRole.cage).first.qty, 2);
      final id = await demoPlates.createJob(PlateJobDraft(
        date: '2027-06-01',
        customerName: 'تجربة',
        cin: 'D1',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 900,
        paid: 400,
        plateDigits: '55555',
        plateLetters: 'أ ب',
        plateLatin: 'A B',
        platePrefecture: '6',
        brand: 'Dacia',
        cage: PlateCage.carNormal,
        materials: mats,
      ));
      expect((await demoPlates.get(id))!.customerName, 'تجربة');
      expect((await demoGoods.get(plateItem.uuid))!.qty, plateItem.qty - 2);

      // قاعدة الجهاز الحقيقية لم تتغيّر إطلاقاً.
      expect(await repo.list(), isEmpty);
      expect((await fileGoods.get(realItem))!.qty, before);
      final db = await service.database;
      expect(await db.query('plate_jobs'), isEmpty);
      expect(await db.query('plate_materials'), isEmpty);
      expect(await db.query('plate_brands', where: "owner_uid = ?", whereArgs: ['demo-owner']), isEmpty);
    } finally {
      await DemoSession.instance.stop();
    }
    expect(DemoSession.instance.active.value, isFalse);
    expect(await repo.list(), isEmpty);
  });

  test('32) demo: بيانات نموذجية (ماركة/لوغو/مواد/عمليات) وتقرير المواد', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final jobs = await plates.list();
      expect(jobs.length, greaterThanOrEqualTo(3));
      expect(jobs.where((j) => j.vehicle == PlateVehicle.car).length, greaterThanOrEqualTo(2));
      expect(jobs.where((j) => j.vehicle == PlateVehicle.motorcycle).length, greaterThanOrEqualTo(1));

      // الشعارات صارت منتجات في السلع (لا مكتبة لوغو منفصلة).
      final logoOptions = await plates.goodsOptions(
        section: GoodsSection.cages,
        roles: const <String>[GoodsPlateRole.logo],
      );
      expect(logoOptions.map((l) => l.name), contains('شعار Dacia'));
      expect(
        PlatesRepository.suggestGoodsLogo(options: logoOptions, brand: 'Dacia')!.name,
        'شعار Dacia',
      );

      final usage = await plates.materialUsage();
      expect(usage, isNotEmpty);
      expect(usage.first.jobLabel, isNotEmpty);
      expect(usage.fold<double>(0, (a, u) => a + u.cost), greaterThan(0));

      // ماركة Dacia موجودة في قائمة الماركات المتاحة.
      final brands = await plates.brands(vehicle: PlateVehicle.car);
      expect(brands, contains('Dacia'));

      // هيكل مخزون الترقيم: صنف رئيسي «الترقيم» ← «لوحات الترقيم» و«الكاج».
      final goods = demo.goods!;
      final tree = await goods.categoryTree();
      final platesRoot = tree.firstWhere((n) => n.name == 'الترقيم');
      expect(
          platesRoot.children.map((n) => n.name),
          containsAll(<String>[
            'لوحات الترقيم',
            'الكاج',
            'شعارات ولوغوهات',
            'براغي ومواد التثبيت',
          ]));
      final items = await goods.list();
      final plateProduct = items.firstWhere((g) => g.plateRole == GoodsPlateRole.plate);
      expect(plateProduct.qty, greaterThan(0));
      expect(plateProduct.purchasePrice, greaterThan(0));
      expect(plateProduct.category, 'لوحات الترقيم');
      final cageProduct = items.firstWhere((g) => g.plateRole == GoodsPlateRole.cageCar);
      expect(cageProduct.category, 'الكاج');
      expect(items.where((g) => g.plateRole == GoodsPlateRole.logo), hasLength(3));
      expect(items.where((g) => g.plateRole == GoodsPlateRole.cageLogo), hasLength(1));
      expect(
        items.where((g) => g.plateRole == GoodsPlateRole.extra).map((g) => g.category).toSet(),
        <String>{'براغي ومواد التثبيت'},
      );
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('33) الربط المحاسبي (تجربة): نقدي→المحل، بنكي→البنك، بلا تكرار ولا مستحقات', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final svc = demo.service!;
      final plates = demo.plates!;
      final shop = ShopRepository(svc);
      final ledger = LedgerRepository(svc);

      // الأساس بعد بيانات التجربة النموذجية (المقبوض فقط دخل الأرصدة).
      final shop0 = await shop.shopBalance();
      final bank0 = await ledger.bankBalance();
      expect(shop0, greaterThan(0));
      expect(bank0, greaterThan(0));
      // الدخل البنكي مرّ عبر البيت ثم نُقل داخلياً ⇒ رصيد البيت صفر (لا دخل مزدوج).
      expect(await ledger.homeBalance(), 0.0);

      final id = await plates.createJob(const PlateJobDraft(
        date: '2027-06-02',
        customerName: 'زبون نقدي',
        cin: 'N1',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 500,
        paid: 100,
        plateDigits: '11111',
        plateLetters: 'أ',
        plateLatin: 'A',
        platePrefecture: '6',
        cage: PlateCage.none,
        paymentMethod: 'نقدي',
      ));
      var job = (await plates.get(id))!;
      await PlateLedgerLink.sync(service: svc, job: job);
      expect(await shop.shopBalance(), shop0 + 100);
      // المتبقي (400) مستحقّ لا يدخل أي رصيد.
      expect(await ledger.bankBalance(), bank0);

      // تعديل المقبوض 100 ← 150: يُضاف الفرق 50 مرة واحدة فقط.
      await plates.updateJob(
        id,
        const PlateJobDraft(
          date: '2027-06-02',
          customerName: 'زبون نقدي',
          cin: 'N1',
          plateNo: '',
          quality: PlateQuality.frenchLayer,
          total: 500,
          paid: 150,
          plateDigits: '11111',
          plateLetters: 'أ',
          plateLatin: 'A',
          platePrefecture: '6',
          cage: PlateCage.none,
          paymentMethod: 'نقدي',
        ),
      );
      job = (await plates.get(id))!;
      await PlateLedgerLink.sync(service: svc, job: job);
      await PlateLedgerLink.sync(service: svc, job: job); // نداء مكرر بلا أثر
      expect(await shop.shopBalance(), shop0 + 150);

      // تخفيض المقبوض 150 ← 120 يُرجع الفرق فقط.
      await PlateLedgerLink.sync(service: svc, job: job, collectedOverride: 120);
      expect(await shop.shopBalance(), shop0 + 120);

      // عملية بنكية جديدة: البنك يرتفع، والبيت يبقى صفراً، والمحل لا يتغيّر.
      final id2 = await plates.createJob(const PlateJobDraft(
        date: '2027-06-03',
        customerName: 'زبون بنكي',
        cin: 'N2',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 800,
        paid: 300,
        plateDigits: '22222',
        plateLetters: 'ب',
        plateLatin: 'B',
        platePrefecture: '1',
        cage: PlateCage.none,
        paymentMethod: 'تحويل',
      ));
      job = (await plates.get(id2))!;
      await PlateLedgerLink.sync(service: svc, job: job, method: 'تحويل');
      expect(await ledger.bankBalance(), bank0 + 300);
      expect(await ledger.homeBalance(), 0.0);
      expect(await shop.shopBalance(), shop0 + 120);

      // تكلفة المواد لا تُسجَّل مصروفاً ثانياً في المحل.
      final day = await shop.getDay('2027-06-02');
      expect(day.expensesTotal, 0.0);
      expect(day.goodsTotal, 0.0);

      // المتبقي الكلي مستحقّ وغير محتسب في الأرصدة.
      final all = await plates.list();
      final remaining = all.fold<double>(0, (a, j) => a + j.remaining);
      expect(remaining, greaterThan(0));
    } finally {
      await DemoSession.instance.stop();
    }
    // إيقاف التجربة يمحو الترحيل والبيانات معاً.
    expect(PlateLedgerLink.log, isEmpty);
    expect(DemoSession.instance.service, isNull);
  });

  test('34) حذف صنف فيه سلع: يُطلب النقل ولا تُحذف أي سلعة', () async {
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final src = await goods.createCategory('صنف مؤقت');
    final dst = await goods.createCategory('صنف بديل');
    final item = await goods.createItem(GoodsDraft(
      name: 'سلعة تنتقل',
      category: 'صنف مؤقت',
      categoryUuid: src,
      purchasePrice: 10,
      salePrice: 20,
      qty: 1,
    ));
    await goods.deleteCategory(src, moveItemsTo: dst);
    final moved = await goods.get(item);
    expect(moved, isNotNull);
    expect(moved!.categoryUuid, dst);
    expect(moved.category, 'صنف بديل');
    expect(moved.qty, 1);
  });

  test('35) مخزون الترقيم نفسه: خصم تلقائي عند الإضافة، الفرق عند التعديل، واسترجاع عند الحذف', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;
      final items = await goods.list();
      final plate = items.firstWhere((g) => g.plateRole == GoodsPlateRole.plate);
      final cage = items.firstWhere((g) => g.plateRole == GoodsPlateRole.cageCar);
      final plate0 = plate.qty;
      final cage0 = cage.qty;

      // لا مخزون منفصلاً: المنتج نفسه من صفحة السلع.
      final resolved = await plates.resolveMaterials(
        vehicle: PlateVehicle.car,
        cage: PlateCage.carNormal,
        plateUuid: plate.uuid,
        cageUuid: cage.uuid,
      );
      final plateDraft = resolved.firstWhere((m) => m.role == PlateMaterialRole.plate);
      expect(plateDraft.goodsUuid, plate.uuid);
      expect(plateDraft.qty, 2); // سيارة = لوحتان

      final id = await plates.createJob(PlateJobDraft(
        date: '2027-07-01',
        customerName: 'صاحب مخزون',
        cin: 'K1',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 900,
        paid: 900,
        vehicle: PlateVehicle.car,
        plateDigits: '33333',
        plateLetters: 'أ ب',
        plateLatin: 'A B',
        platePrefecture: '6',
        cage: PlateCage.carNormal,
        materials: resolved,
      ));
      expect((await goods.get(plate.uuid))!.qty, plate0 - 2);
      expect((await goods.get(cage.uuid))!.qty, cage0 - 2);

      // تعديل بزيادة لوحة وكاج ⇒ يُخصم الفرق فقط.
      await plates.updateJob(
        id,
        PlateJobDraft(
          date: '2027-07-01',
          customerName: 'صاحب مخزون',
          cin: 'K1',
          plateNo: '',
          quality: PlateQuality.frenchLayer,
          total: 1200,
          paid: 900,
          vehicle: PlateVehicle.car,
          plateDigits: '33333',
          plateLetters: 'أ ب',
          plateLatin: 'A B',
          platePrefecture: '6',
          cage: PlateCage.carNormal,
          materials: <PlateMaterialDraft>[
            for (final m in resolved)
              m.copyWith(qty: m.qty + (m.role == PlateMaterialRole.extra ? 0 : 1)),
          ],
        ),
      );
      expect((await goods.get(plate.uuid))!.qty, plate0 - 3);
      expect((await goods.get(cage.uuid))!.qty, cage0 - 3);

      // حذف العملية ⇒ تُسترجع الكميات كاملة.
      await plates.deleteJob(id);
      expect((await goods.get(plate.uuid))!.qty, plate0);
      expect((await goods.get(cage.uuid))!.qty, cage0);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('36) خيارات الأقسام الثلاثة من نفس المخزون: صور/وحدات/أسعار/أدوار', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;

      final platesSection = await plates.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.plate],
      );
      expect(platesSection.length, 4);
      expect(platesSection.map((p) => p.name),
          containsAll(<String>['طبع قشر فرنسية', 'طبع قشر ألمانية', 'صباغة فرنسية', 'صباغة ألمانية']));
      final french = platesSection.firstWhere((p) => p.name == 'طبع قشر فرنسية');
      expect(french.unit, 'لوحة');
      expect(french.plateQuality, PlateQuality.frenchLayer.name);
      expect(french.qty, (await goods.get(french.goodsUuid))!.qty);

      final cages = await plates.goodsOptions(
        section: GoodsSection.cages,
        roles: const <String>[
          GoodsPlateRole.cageCar,
          GoodsPlateRole.cageMoto,
          GoodsPlateRole.cageLogo,
        ],
      );
      expect(cages.any((c) => c.role == GoodsPlateRole.cageCar), isTrue);
      expect(cages.any((c) => c.role == GoodsPlateRole.cageMoto), isTrue);
      expect(cages.any((c) => c.role == GoodsPlateRole.cageLogo), isTrue);

      final logos = await plates.goodsOptions(
        section: GoodsSection.cages,
        roles: const <String>[GoodsPlateRole.logo],
      );
      final dacia = logos.firstWhere((o) => o.name == 'شعار Dacia');
      expect(dacia.imageB64, isNotEmpty);
      expect(dacia.purchasePrice, 18);

      final goodsOnly = await goods.list(section: GoodsSection.goods);
      expect(goodsOnly.any((g) => g.plateRole == GoodsPlateRole.plate), isFalse);
      final all = await goods.list();
      expect(all.length, greaterThan(goodsOnly.length)); // نفس المخزون، عرض مختلف
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('37) تعديل منتج في السلع ينعكس فوراً، والتكلفة التاريخية لا تتغيّر', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;
      final plate = (await goods.list()).firstWhere((g) => g.plateRole == GoodsPlateRole.plate);
      final cage = (await goods.list()).firstWhere((g) => g.plateRole == GoodsPlateRole.cageCar);
      final oldPrice = plate.purchasePrice;

      // عملية قبل تعديل الثمن.
      final plan = await plates.resolveMaterials(
        vehicle: PlateVehicle.car,
        cage: PlateCage.carNormal,
        plateUuid: plate.uuid,
        cageUuid: cage.uuid,
      );
      final id = await plates.createJob(PlateJobDraft(
        date: '2027-08-01',
        customerName: 'تاريخ التكلفة',
        cin: 'H1',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 900,
        paid: 900,
        vehicle: PlateVehicle.car,
        plateDigits: '44444',
        plateLetters: 'أ ب',
        plateLatin: 'A B',
        platePrefecture: '6',
        cage: PlateCage.carNormal,
        materials: plan,
      ));
      final before = (await plates.materials(id))
          .firstWhere((m) => m.goodsUuid == plate.uuid)
          .unitCost;
      expect(before, oldPrice);

      // تغيير الثمن من صفحة السلع (المصدر الوحيد).
      await goods.updateItem(
        plate.uuid,
        GoodsDraft(
          name: plate.name,
          category: plate.category,
          categoryUuid: plate.categoryUuid,
          purchasePrice: oldPrice + 10,
          salePrice: plate.salePrice,
          qty: plate.qty,
          lowStock: plate.lowStock,
          unit: plate.unit,
          section: plate.section,
          plateRole: plate.plateRole,
          plateQuality: plate.plateQuality,
        ),
      );
      final planAfter = await plates.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.plate],
      );
      expect(
        planAfter.firstWhere((r) => r.goodsUuid == plate.uuid).purchasePrice,
        oldPrice + 10,
      );
      // العملية القديمة تحتفظ بتكلفتها التاريخية.
      final after = (await plates.materials(id))
          .firstWhere((m) => m.goodsUuid == plate.uuid)
          .unitCost;
      expect(after, oldPrice);
      final usage = await plates.materialUsage();
      expect(usage.any((u) => u.name == plate.name), isTrue);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('38) لا مخزون سالب: عملية تتجاوز المتوفر تُرفض ولا تُخصم أي كمية', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;
      final plate = (await goods.list()).firstWhere((g) => g.plateRole == GoodsPlateRole.plate);
      final cage = (await goods.list()).firstWhere((g) => g.plateRole == GoodsPlateRole.cageCar);
      final plan = await plates.resolveMaterials(
        vehicle: PlateVehicle.car,
        cage: PlateCage.carNormal,
        plateUuid: plate.uuid,
        cageUuid: cage.uuid,
      );
      final plateDraft = plan.firstWhere((m) => m.role == PlateMaterialRole.plate);
      final before = (await goods.get(plateDraft.goodsUuid))!.qty;
      final jobsBefore = (await plates.list()).length;

      // نطلب أكثر من المتوفر بكثير.
      final tooMuch = <PlateMaterialDraft>[
        for (final m in plan)
          m.goodsUuid == plateDraft.goodsUuid
              ? PlateMaterialDraft(
                  goodsUuid: m.goodsUuid,
                  qty: before + 50,
                  role: m.role,
                )
              : m,
      ];
      await expectLater(
        plates.createJob(PlateJobDraft(
          date: '2027-08-02',
          customerName: 'نقص مخزون',
          cin: 'H2',
          plateNo: '',
          quality: PlateQuality.frenchLayer,
          total: 500,
          paid: 0,
          vehicle: PlateVehicle.car,
          plateDigits: '55555',
          plateLetters: 'أ ب',
          plateLatin: 'A B',
          platePrefecture: '6',
          cage: PlateCage.carNormal,
          materials: tooMuch,
          allowNegative: true,
        )),
        throwsA(anything),
      );
      expect((await goods.get(plateDraft.goodsUuid))!.qty, before);
      expect((await plates.list()).length, jobsBefore);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('39) تبديل الكاج عند التعديل: استرجاع القديم وخصم الجديد ثم الرجوع', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;
      final items = await goods.list();
      final plate = items.firstWhere((g) => g.plateRole == GoodsPlateRole.plate);
      final cageCar = items.firstWhere((g) => g.plateRole == GoodsPlateRole.cageCar);
      final cageLogo = items.firstWhere((g) => g.plateRole == GoodsPlateRole.cageLogo);
      final logo = items.firstWhere((g) => g.plateRole == GoodsPlateRole.logo);
      final car0 = cageCar.qty;
      final logoCage0 = cageLogo.qty;
      final logo0 = logo.qty;

      final plan = await plates.resolveMaterials(
        vehicle: PlateVehicle.car,
        cage: PlateCage.carNormal,
        plateUuid: plate.uuid,
        cageUuid: cageCar.uuid,
      );
      final id = await plates.createJob(PlateJobDraft(
        date: '2027-08-03',
        customerName: 'تبديل الكاج',
        cin: 'H3',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 700,
        paid: 0,
        vehicle: PlateVehicle.car,
        plateDigits: '66666',
        plateLetters: 'أ ب',
        plateLatin: 'A B',
        platePrefecture: '6',
        cage: PlateCage.carNormal,
        materials: plan,
      ));
      expect((await goods.get(cageCar.uuid))!.qty, car0 - 2);

      // تبديل إلى كاج بلوغو + شعار Dacia.
      final nextPlan = await plates.resolveMaterials(
        vehicle: PlateVehicle.car,
        cage: PlateCage.logo,
        plateUuid: plate.uuid,
        cageUuid: cageLogo.uuid,
        logoUuid: logo.uuid,
      );
      await plates.updateJob(
        id,
        PlateJobDraft(
          date: '2027-08-03',
          customerName: 'تبديل الكاج',
          cin: 'H3',
          plateNo: '',
          quality: PlateQuality.frenchLayer,
          total: 700,
          paid: 0,
          vehicle: PlateVehicle.car,
          plateDigits: '66666',
          plateLetters: 'أ ب',
          plateLatin: 'A B',
          platePrefecture: '6',
          cage: PlateCage.logo,
          logoUuid: logo.uuid,
          materials: nextPlan,
        ),
      );
      expect((await goods.get(cageCar.uuid))!.qty, car0); // استُرجع الكاج القديم
      expect((await goods.get(cageLogo.uuid))!.qty, logoCage0 - 2);
      expect((await goods.get(logo.uuid))!.qty, logo0 - 2);

      // الرجوع إلى كاج عادي.
      await plates.updateJob(
        id,
        PlateJobDraft(
          date: '2027-08-03',
          customerName: 'تبديل الكاج',
          cin: 'H3',
          plateNo: '',
          quality: PlateQuality.frenchLayer,
          total: 700,
          paid: 0,
          vehicle: PlateVehicle.car,
          plateDigits: '66666',
          plateLetters: 'أ ب',
          plateLatin: 'A B',
          platePrefecture: '6',
          cage: PlateCage.carNormal,
          materials: plan,
        ),
      );
      expect((await goods.get(cageCar.uuid))!.qty, car0 - 2);
      expect((await goods.get(cageLogo.uuid))!.qty, logoCage0);
      expect((await goods.get(logo.uuid))!.qty, logo0);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('40) وحدة القياس تُحفظ في السلع وتظهر في خيارات الترقيم', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final id = await goods.createItem(GoodsDraft(
        name: 'شريط لاصق',
        category: 'المواد الاستهلاكية',
        purchasePrice: 6,
        salePrice: 10,
        qty: 40,
        unit: 'علبة',
        section: GoodsSection.plates,
        plateRole: GoodsPlateRole.extra,
      ));
      final item = await goods.get(id);
      expect(item!.unit, 'علبة');
      expect(item.section, GoodsSection.plates);
      final options = await demo.plates!.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.extra],
      );
      final row = options.firstWhere((r) => r.goodsUuid == id);
      expect(row.unit, 'علبة');
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('41) كل حركة مخزون مرتبطة برقم العملية وتاريخها والمنتج الأصلي', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;
      final plate = (await goods.list()).firstWhere((g) => g.plateRole == GoodsPlateRole.plate);
      final cage = (await goods.list()).firstWhere((g) => g.plateRole == GoodsPlateRole.cageMoto);
      final plan = await plates.resolveMaterials(
        vehicle: PlateVehicle.motorcycle,
        cage: PlateCage.motorcycleNormal,
        plateUuid: plate.uuid,
        cageUuid: cage.uuid,
      );
      final plateDraft = plan.firstWhere((m) => m.role == PlateMaterialRole.plate);
      final id = await plates.createJob(PlateJobDraft(
        date: '2027-08-04',
        customerName: 'تتبّع الحركات',
        cin: 'H4',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 400,
        paid: 0,
        vehicle: PlateVehicle.motorcycle,
        plateDigits: '77777',
        plateLetters: 'أ',
        plateLatin: 'A',
        platePrefecture: '6',
        cage: PlateCage.motorcycleNormal,
        materials: plan,
      ));
      final moves = await plates.stockMovesForJob(id);
      expect(moves, isNotEmpty);
      for (final m in moves) {
        expect(m['ref_uuid'], id);
        expect(m['ref_type'], 'plate_job');
        expect((m['ref_label'] as String?) ?? '', isNotEmpty);
        expect((m['goods_uuid'] as String?) ?? '', isNotEmpty);
        expect((m['created_at'] as String?) ?? '', isNotEmpty);
        expect((m['delta'] as num) < 0, isTrue);
      }
      final plateMove = moves.firstWhere((m) => m['goods_uuid'] == plateDraft.goodsUuid);
      expect((plateMove['delta'] as num), -1); // دراجة = لوحة واحدة
      expect((await goods.get(plateDraft.goodsUuid))!.qty,
          (plateMove['qty_after'] as num).toDouble());

      // الحذف يُسجّل حركة إرجاع بنفس المرجع.
      await plates.deleteJob(id);
      final afterDelete = await plates.stockMovesForJob(id);
      expect(afterDelete.any((m) => (m['delta'] as num) > 0), isTrue);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('42) استعمال قطعتين من الفرنسية ينقص الفرنسية فقط', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;
      final french = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.frenchLayer.name);
      final german = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.germanLayer.name);
      final f0 = french.qty, g0 = german.qty;

      final mats = await plates.resolveMaterials(
        vehicle: PlateVehicle.car,
        cage: PlateCage.none,
        plateUuid: french.uuid,
      );
      final id = await plates.createJob(PlateJobDraft(
        date: '2027-09-01',
        customerName: 'فرنسية',
        cin: 'F1',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 500,
        paid: 0,
        vehicle: PlateVehicle.car,
        plateDigits: '01001',
        plateLetters: 'أ ب',
        plateLatin: 'A B',
        platePrefecture: '6',
        cage: PlateCage.none,
        materials: mats,
      ));
      expect((await goods.get(french.uuid))!.qty, f0 - 2);
      expect((await goods.get(german.uuid))!.qty, g0);
      final used = await plates.materials(id);
      expect(used, hasLength(1));
      expect(used.single.goodsUuid, french.uuid);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('43) استعمال قطعتين من الألمانية ينقص الألمانية فقط (إصلاح الخصم المتبادل)', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;
      final french = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.frenchLayer.name);
      final german = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.germanLayer.name);
      final f0 = french.qty, g0 = german.qty;

      final mats = await plates.resolveMaterials(
        vehicle: PlateVehicle.car,
        cage: PlateCage.none,
        plateUuid: german.uuid,
      );
      final id = await plates.createJob(PlateJobDraft(
        date: '2027-09-02',
        customerName: 'ألمانية',
        cin: 'F2',
        plateNo: '',
        quality: PlateQuality.germanLayer,
        total: 600,
        paid: 0,
        vehicle: PlateVehicle.car,
        plateDigits: '01002',
        plateLetters: 'أ ب',
        plateLatin: 'A B',
        platePrefecture: '6',
        cage: PlateCage.none,
        materials: mats,
      ));
      expect((await goods.get(german.uuid))!.qty, g0 - 2);
      expect((await goods.get(french.uuid))!.qty, f0); // لم تُمس الفرنسية
      final used = await plates.materials(id);
      expect(used.single.goodsUuid, german.uuid);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('44) الصباغة الفرنسية لا تمس الصباغة الألمانية', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final frenchPaint = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.frenchPaint.name);
      final germanPaint = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.germanPaint.name);
      final fp0 = frenchPaint.qty, gp0 = germanPaint.qty;
      final mats = await demo.plates!.resolveMaterials(
        vehicle: PlateVehicle.motorcycle,
        cage: PlateCage.none,
        plateUuid: frenchPaint.uuid,
      );
      await demo.plates!.createJob(PlateJobDraft(
        date: '2027-09-03',
        customerName: 'صباغة',
        cin: 'F3',
        plateNo: '',
        quality: PlateQuality.frenchPaint,
        total: 400,
        paid: 0,
        vehicle: PlateVehicle.motorcycle,
        plateDigits: '01003',
        plateLetters: 'ج',
        plateLatin: 'C',
        platePrefecture: '12',
        cage: PlateCage.none,
        materials: mats,
      ));
      expect((await goods.get(frenchPaint.uuid))!.qty, fp0 - 1);
      expect((await goods.get(germanPaint.uuid))!.qty, gp0);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('45) الكاج العادي لا يمس الكاج باللوغو', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final items = await goods.list();
      final plate = items.firstWhere((g) => g.plateQuality == PlateQuality.frenchLayer.name);
      final normal = items.firstWhere((g) => g.plateRole == GoodsPlateRole.cageCar);
      final logoCage = items.firstWhere((g) => g.plateRole == GoodsPlateRole.cageLogo);
      final logo = items.firstWhere((g) => g.plateRole == GoodsPlateRole.logo);
      final n0 = normal.qty, lc0 = logoCage.qty, l0 = logo.qty;

      final mats = await demo.plates!.resolveMaterials(
        vehicle: PlateVehicle.car,
        cage: PlateCage.carNormal,
        plateUuid: plate.uuid,
        cageUuid: normal.uuid,
      );
      await demo.plates!.createJob(PlateJobDraft(
        date: '2027-09-04',
        customerName: 'كاج عادي',
        cin: 'F4',
        plateNo: '',
        quality: PlateQuality.frenchLayer,
        total: 700,
        paid: 0,
        vehicle: PlateVehicle.car,
        plateDigits: '01004',
        plateLetters: 'د',
        plateLatin: 'D',
        platePrefecture: '6',
        cage: PlateCage.carNormal,
        materials: mats,
      ));
      expect((await goods.get(normal.uuid))!.qty, n0 - 2);
      expect((await goods.get(logoCage.uuid))!.qty, lc0);
      expect((await goods.get(logo.uuid))!.qty, l0);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('46) عمليتان بمنتجين مختلفين لا تؤديان إلى خصم متبادل', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;
      final french = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.frenchLayer.name);
      final german = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.germanLayer.name);
      final f0 = french.qty, g0 = german.qty;

      final fMats = await plates.resolveMaterials(
          vehicle: PlateVehicle.car, cage: PlateCage.none, plateUuid: french.uuid);
      final gMats = await plates.resolveMaterials(
          vehicle: PlateVehicle.car, cage: PlateCage.none, plateUuid: german.uuid);
      await plates.createJob(PlateJobDraft(
        date: '2027-09-05', customerName: 'أ', cin: 'F5', plateNo: '',
        quality: PlateQuality.frenchLayer, total: 500, paid: 0,
        vehicle: PlateVehicle.car, plateDigits: '01005', plateLetters: 'أ', plateLatin: 'A',
        platePrefecture: '6', cage: PlateCage.none, materials: fMats,
      ));
      await plates.createJob(PlateJobDraft(
        date: '2027-09-06', customerName: 'ب', cin: 'F6', plateNo: '',
        quality: PlateQuality.germanLayer, total: 600, paid: 0,
        vehicle: PlateVehicle.car, plateDigits: '01006', plateLetters: 'ب', plateLatin: 'B',
        platePrefecture: '6', cage: PlateCage.none, materials: gMats,
      ));
      expect((await goods.get(french.uuid))!.qty, f0 - 2);
      expect((await goods.get(german.uuid))!.qty, g0 - 2);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('47) تعديل العملية: استرجاع المنتج القديم وخصم الجديد، والحذف يُرجع الكل', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;
      final french = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.frenchLayer.name);
      final german = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.germanLayer.name);
      final f0 = french.qty, g0 = german.qty;

      final mats = await plates.resolveMaterials(
          vehicle: PlateVehicle.car, cage: PlateCage.none, plateUuid: french.uuid);
      final id = await plates.createJob(PlateJobDraft(
        date: '2027-09-07', customerName: 'تعديل', cin: 'F7', plateNo: '',
        quality: PlateQuality.frenchLayer, total: 500, paid: 0,
        vehicle: PlateVehicle.car, plateDigits: '01007', plateLetters: 'ج', plateLatin: 'C',
        platePrefecture: '6', cage: PlateCage.none, materials: mats,
      ));
      expect((await goods.get(french.uuid))!.qty, f0 - 2);

      final switched = await plates.resolveMaterials(
          vehicle: PlateVehicle.car, cage: PlateCage.none, plateUuid: german.uuid);
      await plates.updateJob(id, PlateJobDraft(
        date: '2027-09-07', customerName: 'تعديل', cin: 'F7', plateNo: '',
        quality: PlateQuality.germanLayer, total: 700, paid: 0,
        vehicle: PlateVehicle.car, plateDigits: '01007', plateLetters: 'ج', plateLatin: 'C',
        platePrefecture: '6', cage: PlateCage.none, materials: switched,
      ));
      expect((await goods.get(french.uuid))!.qty, f0); // استُرجعت الفرنسية
      expect((await goods.get(german.uuid))!.qty, g0 - 2);
      final used = await plates.materials(id);
      expect(used.single.goodsUuid, german.uuid); // المادة القديمة حُذفت من العملية

      await plates.deleteJob(id);
      expect((await goods.get(french.uuid))!.qty, f0);
      expect((await goods.get(german.uuid))!.qty, g0);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('48) لا خصم مكرر عند الحفظ أو إعادة الفتح أو إعادة الحفظ بنفس المواد', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final plates = demo.plates!;
      final goods = demo.goods!;
      final german = (await goods.list()).firstWhere(
          (g) => g.plateQuality == PlateQuality.germanPaint.name);
      final g0 = german.qty;
      final mats = await plates.resolveMaterials(
          vehicle: PlateVehicle.motorcycle, cage: PlateCage.none, plateUuid: german.uuid);
      PlateJobDraft draft() => PlateJobDraft(
            date: '2027-09-08', customerName: 'تكرار', cin: 'F8', plateNo: '',
            quality: PlateQuality.germanPaint, total: 800, paid: 0,
            vehicle: PlateVehicle.motorcycle, plateDigits: '01008',
            plateLetters: 'د', plateLatin: 'D', platePrefecture: '6',
            cage: PlateCage.none, materials: mats,
          );
      final id = await plates.createJob(draft());
      expect((await goods.get(german.uuid))!.qty, g0 - 1);

      // إعادة حفظ نفس العملية مرتين: لا خصم إضافي.
      await plates.updateJob(id, draft());
      await plates.updateJob(id, draft());
      expect((await goods.get(german.uuid))!.qty, g0 - 1);
      expect(await plates.materials(id), hasLength(1));

      // إعادة الفتح لا تغيّر أي كمية.
      await plates.get(id);
      expect((await goods.get(german.uuid))!.qty, g0 - 1);

      await plates.deleteJob(id);
      expect((await goods.get(german.uuid))!.qty, g0);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('49) أرقام اللوحة: 0..99999 مع أصفار بادئة وخمسة أرقام كحد أقصى', () {
    expect(isValidPlateDigits('0'), isTrue);
    expect(isValidPlateDigits('00000'), isTrue);
    expect(isValidPlateDigits('00127'), isTrue);
    expect(isValidPlateDigits('99999'), isTrue);
    expect(isValidPlateDigits('100000'), isFalse);
    expect(isValidPlateDigits('123456'), isFalse);
    expect(isValidPlateDigits('12a45'), isFalse);
    expect(sanitizePlateDigits('0012345'), '00123');
    expect(sanitizePlateDigits('007'), '007');
  });

  test('50) منتج جديد في قسم الترقيم (بلا نوع استعمال) يظهر فوراً كاختيار لوحة', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final before = (await plates.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.plate],
      )).length;

      final id = await goods.createItem(GoodsDraft(
        name: 'طبع قشر إيطالية',
        category: 'لوحات الترقيم',
        purchasePrice: 70,
        salePrice: 110,
        qty: 5,
        unit: 'لوحة',
        section: GoodsSection.plates,
      ));

      final saved = await goods.get(id);
      expect(saved!.section, GoodsSection.plates);
      expect(saved.plateRole, GoodsPlateRole.plate); // يُضبط تلقائياً

      final after = await plates.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.plate],
      );
      expect(after.length, before + 1);
      expect(after.map((o) => o.goodsUuid), contains(id));
      expect(after.where((o) => o.goodsUuid == id), hasLength(1)); // بلا تكرار
      expect(after.firstWhere((o) => o.goodsUuid == id).unit, 'لوحة');
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('51) منتج جديد في قسم الكاج (بلا نوع استعمال) يظهر فوراً كاختيار كاج', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final before = (await plates.goodsOptions(
        section: GoodsSection.cages,
        roles: const <String>[GoodsPlateRole.cageCar],
      )).length;

      final id = await goods.createItem(GoodsDraft(
        name: 'كاج سيارة مطلي',
        category: 'الكاج',
        purchasePrice: 48,
        salePrice: 75,
        qty: 7,
        section: GoodsSection.cages,
      ));
      final saved = await goods.get(id);
      expect(saved!.section, GoodsSection.cages);
      expect(saved.plateRole, GoodsPlateRole.cageCar);

      final after = await plates.goodsOptions(
        section: GoodsSection.cages,
        roles: const <String>[GoodsPlateRole.cageCar],
      );
      expect(after.length, before + 1);
      expect(after.map((o) => o.goodsUuid), contains(id));
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('52) المنتجات القديمة المُصنَّفة خطأً تُنقل للقسم الصحيح دون تغيير البيانات', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final db = await demo.service!.database;
      final id = await goods.createItem(GoodsDraft(
        name: 'لوحة قديمة',
        category: 'لوحات الترقيم',
        purchasePrice: 44,
        salePrice: 66,
        qty: 9,
        unit: 'لوحة',
      ));
      final images = <GoodsImageInput>[
        GoodsImageInput(bytes: <int>[1, 2, 3, 4], mime: 'image/png'),
      ];
      await goods.addImage(id, images.first, makeMain: true);
      // نحاكي صفاً قديماً حُفظ في «السلع» رغم أنه منتج ترقيم.
      await db.update(
        'goods_items',
        <String, Object?>{'section': 'goods', 'plate_role': GoodsPlateRole.plate},
        where: 'uuid = ?',
        whereArgs: <Object?>[id],
      );

      final res = await goods.normalizeSections();
      expect(res.total, greaterThanOrEqualTo(1));

      final item = await goods.get(id);
      expect(item!.section, GoodsSection.plates);
      expect(item.uuid, id); // نفس المعرّف
      expect(item.qty, 9);
      expect(item.purchasePrice, 44);
      expect(item.salePrice, 66);
      expect(item.unit, 'لوحة');
      expect(await goods.images(id), hasLength(1)); // الصورة لم تُمس
      expect((await goods.list()).where((g) => g.uuid == id), hasLength(1)); // لا تكرار
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('53) لا فقدان ولا تكرار للمنتجات القديمة بعد التصحيح', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final before = await goods.list();
      final snapshot = <String, List<Object>>{
        for (final g in before) g.uuid: <Object>[g.qty, g.purchasePrice, g.salePrice, g.unit],
      };

      await goods.normalizeSections();
      final after = await goods.list();
      expect(after.length, before.length);
      expect(after.map((g) => g.uuid).toSet(), snapshot.keys.toSet());
      for (final g in after) {
        expect(<Object>[g.qty, g.purchasePrice, g.salePrice, g.unit], snapshot[g.uuid]);
      }
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('54) عملية كاملة بمنتج جديد تُخصم منه وحده دون المنتجات القديمة', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final oldItems = await goods.list();
      final oldFrench = oldItems.firstWhere(
          (g) => g.plateQuality == PlateQuality.frenchLayer.name);
      final oldCage = oldItems.firstWhere(
          (g) => g.plateRole == GoodsPlateRole.cageCar);
      final f0 = oldFrench.qty, c0 = oldCage.qty;

      final newPlate = await goods.createItem(GoodsDraft(
        name: 'طبع قشر إسبانية',
        category: 'لوحات الترقيم',
        purchasePrice: 60,
        salePrice: 95,
        qty: 4,
        unit: 'لوحة',
        section: GoodsSection.plates,
        plateQuality: PlateQuality.germanPaint.name,
      ));
      final newCage = await goods.createItem(GoodsDraft(
        name: 'كاج فاخر',
        category: 'الكاج',
        purchasePrice: 55,
        salePrice: 85,
        qty: 3,
        section: GoodsSection.cages,
        plateRole: GoodsPlateRole.cageCar,
      ));

      final options = await plates.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.plate],
      );
      expect(options.map((o) => o.goodsUuid), contains(newPlate));
      final cageOptions = await plates.goodsOptions(
        section: GoodsSection.cages,
        roles: const <String>[GoodsPlateRole.cageCar],
      );
      expect(cageOptions.map((o) => o.goodsUuid), contains(newCage));

      final mats = await plates.resolveMaterials(
        vehicle: PlateVehicle.car,
        cage: PlateCage.carNormal,
        plateUuid: newPlate,
        cageUuid: newCage,
      );
      final id = await plates.createJob(PlateJobDraft(
        date: '2027-10-01', customerName: 'منتج جديد', cin: 'N1', plateNo: '',
        quality: PlateQuality.germanPaint, total: 800, paid: 0,
        vehicle: PlateVehicle.car, plateDigits: '00012',
        plateLetters: 'أ ب', plateLatin: 'A B', platePrefecture: '6',
        cage: PlateCage.carNormal, materials: mats,
      ));
      expect((await goods.get(newPlate))!.qty, 2); // 4 - 2
      expect((await goods.get(newCage))!.qty, 1);  // 3 - 2
      expect((await goods.get(oldFrench.uuid))!.qty, f0); // لم تُمس
      expect((await goods.get(oldCage.uuid))!.qty, c0);

      final used = await plates.materials(id);
      expect(used.map((m) => m.goodsUuid).toSet(), <String>{newPlate, newCage});

      await plates.deleteJob(id);
      expect((await goods.get(newPlate))!.qty, 4);
      expect((await goods.get(newCage))!.qty, 3);
      expect((await goods.get(oldFrench.uuid))!.qty, f0);
      expect((await goods.get(oldCage.uuid))!.qty, c0);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('55) حفظ المنتج من النموذج يحفظ القسم ونوع اللوحة فعلياً', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final id = await goods.createItem(GoodsDraft(
        name: 'منتج اختبار النموذج',
        category: 'لوحات الترقيم',
        purchasePrice: 30,
        salePrice: 50,
        qty: 2,
        section: GoodsSection.plates,
        plateQuality: PlateQuality.frenchPaint.name,
      ));
      final saved = await goods.get(id);
      expect(saved!.section, GoodsSection.plates);
      expect(saved.plateQuality, PlateQuality.frenchPaint.name);

      // تعديل القسم لاحقاً ينقل المنتج دون تغيير المعرّف أو الكمية.
      await goods.updateItem(
        id,
        GoodsDraft(
          name: saved.name,
          category: 'الكاج',
          purchasePrice: saved.purchasePrice,
          salePrice: saved.salePrice,
          qty: saved.qty,
          unit: saved.unit,
          section: GoodsSection.cages,
          plateRole: GoodsPlateRole.cageLogo,
        ),
      );
      final moved = await goods.get(id);
      expect(moved!.section, GoodsSection.cages);
      expect(moved.uuid, id);
      expect(moved.qty, 2);
      expect(moved.purchasePrice, 30);
      final options = await demo.plates!.goodsOptions(
        section: GoodsSection.cages,
        roles: const <String>[GoodsPlateRole.cageLogo],
      );
      expect(options.map((o) => o.goodsUuid), contains(id));
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('56) نوع لوحة جديد يُضاف من التطبيق ويظهر في المنتجات وفي عملية الترقيم', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;

      final type = await goods.addPlateType('طبع قشر إسبانية');
      expect(type.builtin, isFalse);
      final types = await goods.plateTypes();
      expect(types.map((t) => t.name), contains('طبع قشر إسبانية'));
      expect(types.where((t) => t.builtin), hasLength(4)); // المدمجة لم تُمس

      final id = await goods.createItem(GoodsDraft(
        name: 'طبع قشر إسبانية',
        category: 'لوحات الترقيم',
        purchasePrice: 60,
        salePrice: 95,
        qty: 6,
        section: GoodsSection.plates,
        plateQuality: type.key,
        vehicleType: 'car',
      ));
      final options = await plates.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.plate],
      );
      final opt = options.firstWhere((o) => o.goodsUuid == id);
      expect(opt.plateQuality, type.key);

      final jobId = await plates.createJob(PlateJobDraft(
        date: '2027-10-02', customerName: 'نوع جديد', cin: 'N2', plateNo: '',
        quality: PlateQuality.frenchLayer, total: 700, paid: 100,
        vehicle: PlateVehicle.car, plateDigits: '00077', plateLetters: 'أ ب',
        plateLatin: 'A B', platePrefecture: '6', cage: PlateCage.none,
        plateType: 'طبع قشر إسبانية',
        materials: <PlateMaterialDraft>[
          PlateMaterialDraft(goodsUuid: id, qty: 2, role: PlateMaterialRole.plate),
        ],
      ));
      final job = await plates.get(jobId);
      expect(job!.plateType, 'طبع قشر إسبانية');
      expect((await goods.get(id))!.qty, 4);

      // النوع المخصّص يبقى بعد إعادة فتح القاعدة (صف محفوظ، لا ذكرى).
      final reloaded = await GoodsRepository(demo.service!, ownerUid: DemoSession.demoOwnerUid)
          .plateTypes();
      expect(reloaded.map((t) => t.name), contains('طبع قشر إسبانية'));
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('57) كاج Renault لا يختلط بكاج BMW: الخصم بمعرّف المنتج فقط', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final renault = await goods.createItem(GoodsDraft(
        name: 'كاج Renault',
        category: 'الكاج',
        purchasePrice: 45,
        salePrice: 70,
        qty: 10,
        section: GoodsSection.cages,
        plateRole: GoodsPlateRole.cageLogo,
        cageType: 'brand',
        brand: 'Renault',
      ));
      final bmw = await goods.createItem(GoodsDraft(
        name: 'كاج BMW',
        category: 'الكاج',
        purchasePrice: 55,
        salePrice: 85,
        qty: 8,
        section: GoodsSection.cages,
        plateRole: GoodsPlateRole.cageLogo,
        cageType: 'brand',
        brand: 'BMW',
      ));
      expect((await goods.get(renault))!.brand, 'Renault');
      expect((await goods.get(bmw))!.brand, 'BMW');

      await plates.createJob(PlateJobDraft(
        date: '2027-10-03', customerName: 'رينو', cin: 'N3', plateNo: '',
        quality: PlateQuality.frenchLayer, total: 500, paid: 500,
        vehicle: PlateVehicle.car, plateDigits: '00088', plateLetters: 'أ ب',
        plateLatin: 'A B', platePrefecture: '6', cage: PlateCage.logo,
        materials: <PlateMaterialDraft>[
          PlateMaterialDraft(goodsUuid: renault, qty: 2, role: PlateMaterialRole.cage),
        ],
      ));
      expect((await goods.get(renault))!.qty, 8);
      expect((await goods.get(bmw))!.qty, 8); // لم يُمس إطلاقاً
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('58) الكمية الفارغة = غير محددة: لا تُعدّ نافدة ولا تُخصم', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final before = await goods.stats();
      final id = await goods.createItem(GoodsDraft(
        name: 'لوحة بلا كمية',
        category: 'لوحات الترقيم',
        purchasePrice: 40,
        salePrice: 70,
        qty: 0,
        qtyDefined: false,
        section: GoodsSection.plates,
      ));
      final item = await goods.get(id);
      expect(item!.qtyDefined, isFalse);
      expect(item.isUnknownQty, isTrue);
      expect(item.isOut, isFalse); // ليست «نفدت» بل «غير محددة»
      expect(item.isLow, isFalse);
      final after = await goods.stats();
      expect(after.products, before.products + 1);
      expect(after.outOfStock, before.outOfStock); // لم تُحسب نافدة

      final options = await plates.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.plate],
      );
      final opt = options.firstWhere((o) => o.goodsUuid == id);
      expect(opt.qtyDefined, isFalse);

      await expectLater(
        plates.createJob(PlateJobDraft(
          date: '2027-10-04', customerName: 'بلا كمية', cin: 'N4', plateNo: '',
          quality: PlateQuality.frenchLayer, total: 400, paid: 0,
          vehicle: PlateVehicle.car, plateDigits: '00099', plateLetters: 'أ ب',
          plateLatin: 'A B', platePrefecture: '6', cage: PlateCage.none,
          materials: <PlateMaterialDraft>[
            PlateMaterialDraft(goodsUuid: id, qty: 2, role: PlateMaterialRole.plate),
          ],
        )),
        throwsA(predicate((e) => '$e'.contains('غير محددة'))),
      );
      expect((await goods.get(id))!.qty, 0);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('59) الأسعار وثمن التركيب اختيارية وتُحفظ وتظهر في الاستمارة', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final id = await goods.createItem(GoodsDraft(
        name: 'لوحة بلا أسعار',
        category: 'لوحات الترقيم',
        purchasePrice: 0,
        salePrice: 0,
        installPrice: 35,
        qty: 3,
        section: GoodsSection.plates,
        vehicleType: 'motorcycle',
        plateQuality: 'germanLayer',
      ));
      final item = await goods.get(id);
      expect(item!.purchasePrice, 0);
      expect(item.salePrice, 0);
      expect(item.installPrice, 35);
      expect(item.vehicleType, 'motorcycle');

      final options = await plates.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.plate],
      );
      final opt = options.firstWhere((o) => o.goodsUuid == id);
      expect(opt.installPrice, 35);
      expect(opt.plateQuality, 'germanLayer');
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('60) تعديل منتج قائم يحافظ على UUID والكمية ولا يُنشئ نسخة', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final id = await goods.createItem(GoodsDraft(
        name: 'منتج قديم',
        category: 'السلع',
        purchasePrice: 20,
        salePrice: 30,
        qty: 5,
      ));
      final beforeCount = (await goods.list()).length;
      await goods.updateItem(id, GoodsDraft(
        name: 'منتج قديم',
        category: 'السلع',
        purchasePrice: 22,
        salePrice: 33,
        qty: 5,
        section: GoodsSection.cages,
        plateRole: GoodsPlateRole.cageCar,
        cageType: 'chrome',
        vehicleType: 'car',
        installPrice: 12,
      ));
      final after = await goods.list();
      expect(after.length, beforeCount); // بلا تكرار
      final item = await goods.get(id);
      expect(item!.uuid, id);
      expect(item.section, GoodsSection.cages);
      expect(item.cageType, 'chrome');
      expect(item.installPrice, 12);
      expect(item.qty, 5); // الكمية لم تتغيّر بالسالب
      expect(await goods.purchases(), isNotEmpty); // سجل الشراء محفوظ
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('61) الأسعار القديمة والكمية والصور لا تتغيّر عند تغيير نوع/قسم المنتج', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final id = await goods.createItem(GoodsDraft(
        name: 'منتج صور',
        category: 'السلع',
        purchasePrice: 12,
        salePrice: 18,
        qty: 4,
      ), images: <GoodsImageInput>[
        GoodsImageInput(bytes: <int>[9, 8, 7]),
      ]);
      final before = (await goods.get(id))!;
      await goods.updateItem(id, GoodsDraft(
        name: before.name,
        category: before.category,
        purchasePrice: before.purchasePrice,
        salePrice: before.salePrice,
        qty: before.qty,
        section: GoodsSection.plates,
        plateRole: GoodsPlateRole.plate,
        plateQuality: 'frenchLayer',
        vehicleType: 'car',
      ));
      final after = (await goods.get(id))!;
      expect(after.uuid, before.uuid);
      expect(after.qty, 4);
      expect(after.purchasePrice, 12);
      expect(after.salePrice, 18);
      expect(await goods.images(id), hasLength(1)); // الصورة محفوظة
      final opts = await demo.plates!.goodsOptions(
        section: GoodsSection.plates,
        roles: const <String>[GoodsPlateRole.plate],
      );
      expect(opts.map((o) => o.goodsUuid), contains(id));
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('62) كاج عادي وكرومي: كل واحد منتج مستقل ويُخصم المختار فقط', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final normal = await goods.createItem(GoodsDraft(
        name: 'كاج عادي اختبار',
        category: 'الكاج',
        purchasePrice: 30,
        salePrice: 50,
        qty: 10,
        section: GoodsSection.cages,
        plateRole: GoodsPlateRole.cageCar,
        cageType: 'normal',
        vehicleType: 'car',
      ));
      final chrome = await goods.createItem(GoodsDraft(
        name: 'كاج كرومي اختبار',
        category: 'الكاج',
        purchasePrice: 60,
        salePrice: 95,
        qty: 6,
        section: GoodsSection.cages,
        plateRole: GoodsPlateRole.cageCar,
        cageType: 'chrome',
        vehicleType: 'car',
      ));
      expect((await goods.get(normal))!.cageType, 'normal');
      expect((await goods.get(chrome))!.cageType, 'chrome');

      await plates.createJob(PlateJobDraft(
        date: '2027-10-05', customerName: 'كرومي', cin: 'C1', plateNo: '',
        quality: PlateQuality.frenchLayer, total: 600, paid: 600,
        vehicle: PlateVehicle.car, plateDigits: '00111', plateLetters: 'أ ب',
        plateLatin: 'A B', platePrefecture: '6', cage: PlateCage.carNormal,
        materials: <PlateMaterialDraft>[
          PlateMaterialDraft(goodsUuid: chrome, qty: 2, role: PlateMaterialRole.cage),
        ],
      ));
      expect((await goods.get(chrome))!.qty, 4);
      expect((await goods.get(normal))!.qty, 10); // العادي لم يُمس
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('63) كاج BMW لا يظهر ولا يُخصم لكاج Renault (ماركة المركبة)', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final renault = await goods.createItem(GoodsDraft(
        name: 'كاج Renault', category: 'الكاج', purchasePrice: 40, salePrice: 70,
        qty: 5, section: GoodsSection.cages, plateRole: GoodsPlateRole.cageLogo,
        cageType: 'brand', brand: 'Renault', vehicleType: 'car',
      ));
      final bmw = await goods.createItem(GoodsDraft(
        name: 'كاج BMW', category: 'الكاج', purchasePrice: 50, salePrice: 80,
        qty: 5, section: GoodsSection.cages, plateRole: GoodsPlateRole.cageLogo,
        cageType: 'brand', brand: 'BMW', vehicleType: 'car',
      ));
      await plates.createJob(PlateJobDraft(
        date: '2027-10-06', customerName: 'رينو', cin: 'C2', plateNo: '',
        quality: PlateQuality.frenchLayer, total: 700, paid: 700,
        vehicle: PlateVehicle.car, brand: 'Renault', plateDigits: '00222',
        plateLetters: 'أ ب', plateLatin: 'A B', platePrefecture: '6',
        cage: PlateCage.logo,
        materials: <PlateMaterialDraft>[
          PlateMaterialDraft(goodsUuid: renault, qty: 2, role: PlateMaterialRole.cage),
        ],
      ));
      expect((await goods.get(renault))!.qty, 3);
      expect((await goods.get(bmw))!.qty, 5);
      final opts = await plates.goodsOptions(section: GoodsSection.cages);
      expect(opts.firstWhere((o) => o.goodsUuid == bmw).brand, 'BMW');
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('64) الكمية الفارغة تُحفظ NULL في القاعدة وليست صفراً', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final id = await goods.createItem(GoodsDraft(
        name: 'منتج بلا كمية', category: 'السلع', purchasePrice: 10, salePrice: 15,
        qty: 0, qtyDefined: false,
      ));
      final db = await demo.service!.database;
      final rows = await db.query('goods_items',
          columns: <String>['qty', 'qty_defined', 'status'],
          where: 'uuid = ?', whereArgs: <Object?>[id]);
      expect(rows.single['qty'], isNull);
      expect(rows.single['qty_defined'], 0);
      final item = await goods.get(id);
      expect(item!.qtyDefined, isFalse);
      expect(item.isOut, isFalse);
      expect(item.isUnknownQty, isTrue);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('65) تبديل نوع اللوحة في التعديل يُرجع الفرنسية ويخصم الألمانية', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final french = await goods.createItem(GoodsDraft(
        name: 'فرنسية اختبار', category: 'لوحات الترقيم', purchasePrice: 40,
        salePrice: 70, qty: 10, section: GoodsSection.plates,
        plateQuality: 'frenchLayer', vehicleType: 'car',
      ));
      final german = await goods.createItem(GoodsDraft(
        name: 'ألمانية اختبار', category: 'لوحات الترقيم', purchasePrice: 50,
        salePrice: 90, qty: 10, section: GoodsSection.plates,
        plateQuality: 'germanLayer', vehicleType: 'car',
      ));
      final jobId = await plates.createJob(PlateJobDraft(
        date: '2027-10-07', customerName: 'تبديل', cin: 'C3', plateNo: '',
        quality: PlateQuality.frenchLayer, total: 800, paid: 0,
        vehicle: PlateVehicle.car, plateDigits: '00333', plateLetters: 'أ ب',
        plateLatin: 'A B', platePrefecture: '6', cage: PlateCage.none,
        materials: <PlateMaterialDraft>[
          PlateMaterialDraft(goodsUuid: french, qty: 2, role: PlateMaterialRole.plate),
        ],
      ));
      expect((await goods.get(french))!.qty, 8);
      expect((await goods.get(german))!.qty, 10);

      await plates.updateJob(jobId, PlateJobDraft(
        date: '2027-10-07', customerName: 'تبديل', cin: 'C3', plateNo: '',
        quality: PlateQuality.germanLayer, total: 800, paid: 0,
        vehicle: PlateVehicle.car, plateDigits: '00333', plateLetters: 'أ ب',
        plateLatin: 'A B', platePrefecture: '6', cage: PlateCage.none,
        materials: <PlateMaterialDraft>[
          PlateMaterialDraft(goodsUuid: german, qty: 2, role: PlateMaterialRole.plate),
        ],
      ));
      expect((await goods.get(french))!.qty, 10); // رجعت الفرنسية
      expect((await goods.get(german))!.qty, 8);  // خُصمت الألمانية
      final mats = await plates.materials(jobId);
      expect(mats.single.goodsUuid, german);
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('66) إعادة حفظ نفس العملية لا تُخصم مرتين', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final id = await goods.createItem(GoodsDraft(
        name: 'لوحة تكرار', category: 'لوحات الترقيم', purchasePrice: 30,
        salePrice: 60, qty: 9, section: GoodsSection.plates,
      ));
      final draft = PlateJobDraft(
        date: '2027-10-08', customerName: 'تكرار', cin: 'C4', plateNo: '',
        quality: PlateQuality.frenchLayer, total: 500, paid: 0,
        vehicle: PlateVehicle.car, plateDigits: '00444', plateLetters: 'أ ب',
        plateLatin: 'A B', platePrefecture: '6', cage: PlateCage.none,
        materials: <PlateMaterialDraft>[
          PlateMaterialDraft(goodsUuid: id, qty: 2, role: PlateMaterialRole.plate),
        ],
      );
      final jobId = await plates.createJob(draft);
      await plates.updateJob(jobId, draft);
      await plates.updateJob(jobId, draft);
      expect((await goods.get(id))!.qty, 7); // 9 - 2 فقط
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('67) المورد يُحفظ مع كل توريد ولا يتغيّر تاريخياً بتغيّر المورد', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final supplierA = await goods.addSupplier('مورد الاختبار أ');
      final supplierB = await goods.addSupplier('مورد الاختبار ب');
      final id = await goods.createItem(GoodsDraft(
        name: 'منتج مورد', category: 'السلع', purchasePrice: 10, salePrice: 20,
        qty: 2, supplier: supplierA,
      ));
      await goods.addStock(
        goodsUuid: id, qty: 3, date: '2027-10-09', unitCost: 12, supplier: supplierA);
      await goods.addStock(
        goodsUuid: id, qty: 1, date: '2027-10-10', unitCost: 13, supplier: supplierB);
      final purchases = (await goods.purchases())
          .where((p) => p.goodsUuid == id && p.supplier.isNotEmpty)
          .toList();
      expect(purchases.map((p) => p.supplier), contains(supplierA));
      expect(purchases.map((p) => p.supplier), contains(supplierB));
      expect((await goods.get(id))!.qty, 6);
      expect(await goods.suppliers(), contains(supplierA));
    } finally {
      await DemoSession.instance.stop();
    }
  });

  test('68) حذف العملية يُرجع كل المواد المستهلكة (بدون كاج محدد)', () async {
    await DemoSession.instance.start();
    try {
      final demo = DemoSession.instance;
      final goods = demo.goods!;
      final plates = demo.plates!;
      final plate = await goods.createItem(GoodsDraft(
        name: 'لوحة حذف', category: 'لوحات الترقيم', purchasePrice: 30,
        salePrice: 60, qty: 5, section: GoodsSection.plates,
      ));
      final jobId = await plates.createJob(PlateJobDraft(
        date: '2027-10-11', customerName: 'حذف', cin: 'C5', plateNo: '',
        quality: PlateQuality.frenchLayer, total: 400, paid: 100,
        vehicle: PlateVehicle.motorcycle, plateDigits: '00555', plateLetters: 'أ',
        plateLatin: 'A', platePrefecture: '6', cage: PlateCage.none,
        materials: <PlateMaterialDraft>[
          PlateMaterialDraft(goodsUuid: plate, qty: 1, role: PlateMaterialRole.plate),
        ],
      ));
      expect((await goods.get(plate))!.qty, 4);
      await plates.deleteJob(jobId);
      expect((await goods.get(plate))!.qty, 5);
    } finally {
      await DemoSession.instance.stop();
    }
  });
}
