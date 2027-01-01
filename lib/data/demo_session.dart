import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'app_database.dart';
import 'goods_repository.dart';
import 'plate_ledger_link.dart';
import 'plates_repository.dart';

/// جلسة «وضع التجربة» (Demo) — **كل شيء في الذاكرة فقط**.
///
/// * تُفتح قاعدة SQLite داخل الذاكرة (`:memory:`) ⇒ لا يُكتب أي شيء على القرص،
///   ولا يُلمس ملف بيانات المعاينة أو الإنتاج، ولا يُرسل شيء إلى Supabase.
/// * عند إغلاق التطبيق أو إيقاف الوضع تضيع كل بيانات التجربة نهائياً.
/// * تُزرع بيانات نموذجية (سلع بأدوار ترقيم، لوغوهات ماركات، عمليات) لتجربة
///   الواجهات والربط بلا أي أثر دائم.
class DemoSession {
  DemoSession._();

  static final DemoSession instance = DemoSession._();

  /// هوية المالك داخل جلسة التجربة (منفصلة عن أي هوية حقيقية).
  static const String demoOwnerUid = 'demo-owner';

  final ValueNotifier<bool> active = ValueNotifier<bool>(false);

  DatabaseService? _service;
  DatabaseService? get service => _service;

  PlatesRepository? get plates =>
      _service == null ? null : PlatesRepository(_service!, ownerUid: demoOwnerUid);

  GoodsRepository? get goods =>
      _service == null ? null : GoodsRepository(_service!, ownerUid: demoOwnerUid);

  bool _starting = false;

  /// تشغيل وضع التجربة (يُنشئ قاعدة في الذاكرة ويزرع بيانات نموذجية).
  Future<void> start() async {
    if (_service != null || _starting) return;
    _starting = true;
    DatabaseService? svc;
    try {
      svc = DatabaseService(':memory:');
      await svc.database; // ينشئ المخطط كاملاً داخل الذاكرة
      await _seed(svc);
      _service = svc;
      active.value = true;
    } catch (_) {
      // لا نترك قاعدة ذاكرة معلّقة إن فشل الزرع (مثلاً تاريخ يوم عطلة).
      if (svc != null) {
        try {
          await svc.close();
        } catch (_) {}
      }
      rethrow;
    } finally {
      _starting = false;
    }
  }

  /// إيقاف وضع التجربة والتخلص من كل بياناته (لا شيء يُحفظ).
  Future<void> stop() async {
    final svc = _service;
    _service = null;
    active.value = false;
    // لا يبقى أي أثر محاسبي للتجربة بعد إيقافها.
    PlateLedgerLink.reset();
    if (svc != null) {
      try {
        await svc.close();
      } catch (_) {
        // قاعدة الذاكرة تُهمل بأمان حتى لو فشل الإغلاق.
      }
    }
  }

  Future<void> toggle() async {
    if (active.value) {
      await stop();
    } else {
      await start();
    }
  }

  // ---------------------------- البيانات النموذجية ----------------------------

  static const String _pngRed =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
  static const String _pngBlue =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
  static const String _pngGreen =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==';
  static const String _pngGold =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGO4tswCAAQKAbUEkkB3AAAAAElFTkSuQmCC';

  List<int> _png(String b64) => base64Decode(b64);

  Future<void> _seed(DatabaseService svc) async {
    final goods = GoodsRepository(svc, ownerUid: demoOwnerUid);
    final plates = PlatesRepository(svc, ownerUid: demoOwnerUid);

    // هيكل مخزون الترقيم: صنف رئيسي «الترقيم» ← «لوحات الترقيم» و«الكاج».
    // المنتجات حقيقية في مخزون صفحة السلع (كمية + سعر شراء + بيانات كاملة).
    await goods.ensureDefaultCategories();
    final platesRoot = await goods.createCategory('الترقيم');
    final platesSub = await goods.createCategory('لوحات الترقيم', parentUuid: platesRoot);
    final cageSub = await goods.createCategory('الكاج', parentUuid: platesRoot);
    final logosSub = await goods.createCategory('شعارات ولوغوهات', parentUuid: platesRoot);
    final fixingsSub = await goods.createCategory('براغي ومواد التثبيت', parentUuid: platesRoot);

    // أنواع اللوحات: كل نوع منتج مستقل بمعرّفه وصورته وسعره ومخزونه،
    // ونوع اللوحة يُربط به عبر UUID (لا بالاسم) في استمارة الترقيم.
    Future<String> plateType(
      String name,
      PlateQuality quality,
      double buy,
      double sell,
      double qty,
      String image,
    ) =>
        goods.createItem(
          GoodsDraft(
            name: name,
            category: 'لوحات الترقيم',
            categoryUuid: platesSub,
            purchasePrice: buy,
            salePrice: sell,
            qty: qty,
            lowStock: 4,
            supplier: 'المورد المركزي',
            unit: 'لوحة',
            section: GoodsSection.plates,
            plateRole: GoodsPlateRole.plate,
            plateQuality: quality.name,
          ),
          images: <GoodsImageInput>[
            GoodsImageInput(bytes: _png(image), mime: 'image/png'),
          ],
        );

    final frenchLayer =
        await plateType('طبع قشر فرنسية', PlateQuality.frenchLayer, 45, 70, 24, _pngGreen);
    final germanLayer =
        await plateType('طبع قشر ألمانية', PlateQuality.germanLayer, 58, 90, 18, _pngBlue);
    final frenchPaint =
        await plateType('صباغة فرنسية', PlateQuality.frenchPaint, 52, 80, 15, _pngRed);
    final germanPaint =
        await plateType('صباغة ألمانية', PlateQuality.germanPaint, 65, 100, 10, _pngGold);
    await goods.createItem(GoodsDraft(
      name: 'كاج سيارة عادي',
      category: 'الكاج',
      categoryUuid: cageSub,
      purchasePrice: 30,
      salePrice: 50,
      qty: 18,
      lowStock: 4,
      section: GoodsSection.cages,
      plateRole: GoodsPlateRole.cageCar,
    ));
    await goods.createItem(GoodsDraft(
      name: 'كاج دراجة عادي',
      category: 'الكاج',
      categoryUuid: cageSub,
      purchasePrice: 22,
      salePrice: 40,
      qty: 12,
      lowStock: 3,
      section: GoodsSection.cages,
      plateRole: GoodsPlateRole.cageMoto,
    ));
    await goods.createItem(GoodsDraft(
      name: 'كاج بلوغو جاهز',
      category: 'الكاج',
      categoryUuid: cageSub,
      purchasePrice: 40,
      salePrice: 65,
      qty: 6,
      lowStock: 2,
      section: GoodsSection.cages,
      plateRole: GoodsPlateRole.cageLogo,
    ));
    await goods.createItem(GoodsDraft(
      name: 'براغي تثبيت',
      category: 'براغي ومواد التثبيت',
      categoryUuid: fixingsSub,
      purchasePrice: 2,
      salePrice: 4,
      qty: 100,
      lowStock: 20,
      section: GoodsSection.plates,
      plateRole: GoodsPlateRole.extra,
    ));
    await goods.createItem(GoodsDraft(
      name: 'حلقات تثبيت',
      category: 'براغي ومواد التثبيت',
      categoryUuid: fixingsSub,
      purchasePrice: 1,
      salePrice: 2,
      qty: 150,
      lowStock: 30,
      section: GoodsSection.plates,
      plateRole: GoodsPlateRole.extra,
    ));

    // شعارات الماركات: **منتجات في مخزون السلع** بصورها (لا مكتبة لوغو منفصلة).
    final dacia = await goods.createItem(
      GoodsDraft(
        name: 'شعار Dacia',
        category: 'شعارات ولوغوهات',
        categoryUuid: logosSub,
        purchasePrice: 18,
        salePrice: 30,
        qty: 12,
        lowStock: 3,
        section: GoodsSection.cages,
        plateRole: GoodsPlateRole.logo,
      ),
      images: <GoodsImageInput>[GoodsImageInput(bytes: _png(_pngGreen), mime: 'image/png')],
    );
    await goods.createItem(
      GoodsDraft(
        name: 'شعار Renault',
        category: 'شعارات ولوغوهات',
        categoryUuid: logosSub,
        purchasePrice: 18,
        salePrice: 30,
        qty: 9,
        lowStock: 3,
        section: GoodsSection.cages,
        plateRole: GoodsPlateRole.logo,
      ),
      images: <GoodsImageInput>[GoodsImageInput(bytes: _png(_pngBlue), mime: 'image/png')],
    );
    await goods.createItem(
      GoodsDraft(
        name: 'شعار Yamaha',
        category: 'شعارات ولوغوهات',
        categoryUuid: logosSub,
        purchasePrice: 15,
        salePrice: 26,
        qty: 7,
        lowStock: 2,
        section: GoodsSection.cages,
        plateRole: GoodsPlateRole.logo,
      ),
      images: <GoodsImageInput>[GoodsImageInput(bytes: _png(_pngRed), mime: 'image/png')],
    );

    // عمليات نموذجية (تُخصم من مخزون الذاكرة فقط).
    // كل عملية تختار نوع لوحتها وكاجها وشعارها بمعرّف المنتج نفسه.
    final carMats = await plates.resolveMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.logo,
      plateUuid: germanPaint,
      cageUuid: (await goods.list(section: GoodsSection.cages))
          .firstWhere((g) => g.plateRole == GoodsPlateRole.cageLogo)
          .uuid,
      logoUuid: dacia,
      extras: <PlateMaterialDraft>[
        PlateMaterialDraft(
          goodsUuid: (await goods.list(section: GoodsSection.plates))
              .firstWhere((g) => g.plateRole == GoodsPlateRole.extra)
              .uuid,
          qty: 1,
        ),
      ],
    );
    final seededCash1 = await plates.createJob(PlateJobDraft(
      date: _day(workingDayBack(DateTime.now(), 0)),
      customerName: 'سعيد بناني',
      cin: 'JK112233',
      phone: '0661234567',
      plateNo: '',
      quality: PlateQuality.germanPaint,
      total: 1200,
      paid: 700,
      vehicle: PlateVehicle.car,
      plateDigits: '45872',
      plateLetters: 'أ ب ج',
      plateLatin: 'A B C',
      platePrefecture: '6',
      cage: PlateCage.logo,
      plateKind: PlateKind.logo,
      logoUuid: dacia,
      brand: 'Dacia',
      model: 'Logan',
      installation: true,
      installationPrice: 120,
      paymentMethod: 'نقدي',
      materials: carMats,
    ));

    final motoMats = await plates.resolveMaterials(
      vehicle: PlateVehicle.motorcycle,
      cage: PlateCage.motorcycleNormal,
      plateUuid: frenchLayer,
      cageUuid: (await goods.list(section: GoodsSection.cages))
          .firstWhere((g) => g.plateRole == GoodsPlateRole.cageMoto)
          .uuid,
    );
    final seededBank = await plates.createJob(PlateJobDraft(
      date: _day(workingDayBack(DateTime.now(), 2)),
      customerName: 'فاطمة المنصوري',
      cin: 'CD654321',
      phone: '0612345678',
      plateNo: '',
      quality: PlateQuality.frenchLayer,
      total: 450,
      paid: 450,
      vehicle: PlateVehicle.motorcycle,
      plateDigits: '24680',
      plateLetters: 'د هـ',
      plateLatin: 'D E',
      platePrefecture: '12',
      cage: PlateCage.motorcycleNormal,
      brand: 'Yamaha',
      model: 'NMAX',
      paymentMethod: 'تحويل',
      materials: motoMats,
    ));

    final carNormal = await plates.resolveMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.carNormal,
      plateUuid: frenchPaint,
      cageUuid: (await goods.list(section: GoodsSection.cages))
          .firstWhere((g) => g.plateRole == GoodsPlateRole.cageCar)
          .uuid,
    );
    final seededCash2 = await plates.createJob(PlateJobDraft(
      date: _day(workingDayBack(DateTime.now(), 5)),
      customerName: 'يوسف العلوي',
      cin: 'EF789012',
      plateNo: '',
      quality: PlateQuality.frenchPaint,
      total: 800,
      paid: 200,
      vehicle: PlateVehicle.car,
      plateDigits: '13579',
      plateLetters: 'ز ح',
      plateLatin: 'G H',
      platePrefecture: 'فاس',
      cage: PlateCage.carNormal,
      brand: 'Renault',
      model: 'Clio',
      paymentMethod: 'شيك',
      materials: carNormal,
    ));

    // عملية رابعة بلوحة ألمانية مختلفة لإظهار عدم الخلط بين الأنواع.
    final germanMats = await plates.resolveMaterials(
      vehicle: PlateVehicle.car,
      cage: PlateCage.none,
      plateUuid: germanLayer,
    );
    await plates.createJob(PlateJobDraft(
      date: _day(workingDayBack(DateTime.now(), 8)),
      customerName: 'كريم الشرقاوي',
      cin: 'GH345678',
      phone: '0655443322',
      plateNo: '',
      quality: PlateQuality.germanLayer,
      total: 950,
      paid: 0,
      vehicle: PlateVehicle.car,
      plateDigits: '00127',
      plateLetters: 'ك ل',
      plateLatin: 'K L',
      platePrefecture: 'فاس',
      cage: PlateCage.none,
      brand: 'Peugeot',
      model: '208',
      paymentMethod: 'نقدي',
      materials: germanMats,
    ));

    // ترحيل المقبوض من عمليات التجربة إلى المحل (نقدي) والبنك (تحويل):
    // المقبوض فقط، والمتبقي يبقى مستحقّاً. لا تكرار لأنه يُرحَّل مرة واحدة.
    PlateLedgerLink.reset();
    final seededJobs = await plates.list();
    await PlateLedgerLink.syncAll(
      service: svc,
      jobs: seededJobs,
      methods: <String, String>{
        seededCash1: 'نقدي',
        seededBank: 'تحويل',
        seededCash2: 'نقدي',
      },
    );

    // صنف بلا سلع لاختبار الإدارة.
    await goods.createCategory('أقفال وحدادة');
  }

  /// يعيد يوماً غير أحد، بالرجوع للخلف عند الحاجة. `workingDays = 0` يعني
  /// آخر يوم عمل (اليوم نفسه إن لم يكن أحداً).
  @visibleForTesting
  static DateTime workingDayBack(DateTime from, int workingDays) {
    var d = DateTime(from.year, from.month, from.day);
    while (d.weekday == DateTime.sunday) {
      d = d.subtract(const Duration(days: 1));
    }
    var remaining = workingDays;
    while (remaining > 0) {
      d = d.subtract(const Duration(days: 1));
      if (d.weekday != DateTime.sunday) remaining--;
    }
    return d;
  }

  static String _day(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}
