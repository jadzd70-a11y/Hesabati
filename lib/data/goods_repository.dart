/// السلع والمخزون — صفحة المالك الثانية. مستقلة تماماً عن المحل/البيت/البنك.
///
/// * كل صف مرتبط بهوية المالك (`owner_uid`).
/// * الصور تُحفظ داخل القاعدة (base64) ⇒ تُشفَّر مع القاعدة، تُزامَن داخل
///   الحمولة المشفّرة، وتعود مع النسخ الاحتياطي/الاسترجاع.
/// * الكمية تُحدَّث عبر حركة مخزون مسجّلة (`goods_stock_moves`) + عملية مزامنة.
/// * لا شيء هنا يدخل في أي رصيد أو ربح أو تقرير مالي عادي.
library;

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../core/ids.dart';
import '../sync/op_log.dart';
import '../sync/op_recorder.dart';
import 'app_database.dart';
import 'owner_access.dart';

double _r2(double v) => (v * 100).roundToDouble() / 100;

class GoodsItem {
  final String uuid;
  final String name;
  final String category;
  final double purchasePrice;
  final double salePrice;
  final double qty;
  final double lowStock;
  final String? description;
  final String? notes;
  final String status; // 'available' | 'out'
  final String? mainImageUuid;
  final String createdAt;
  final String updatedAt;

  /// التصنيف الهرمي (uuid) + المورّد — أعمدة v4 الإضافية.
  final String categoryUuid;
  final String supplier;

  /// نوع استعمال السلعة في الترقيم: plate / cage_car / cage_moto / logo /
  /// extra / '' (بلا).
  final String plateRole;

  /// وحدة القياس كما تُعرض في السلع والترقيم (قطعة/علبة/متر/كغ…).
  final String unit;

  /// قسم صفحة السلع: goods / plates / cages — عرض لنفس المخزون.
  final String section;

  /// نوع اللوحة المرتبط بهذا المنتج (مفتاح نوع مدمج أو نوع مخصّص).
  final String plateQuality;

  /// ثمن خدمة التركيب المقترح (0 = غير محدّد).
  final double installPrice;

  /// false = الكمية غير محددة (حقل فارغ)، true = كمية حقيقية (قد تكون 0).
  final bool qtyDefined;

  /// car / motorcycle لمنتجات الترقيم والكاج.
  final String vehicleType;

  /// normal / chrome / brand لمنتجات الكاج.
  final String cageType;

  /// ماركة الكاج عند النوع «ماركات».
  final String brand;

  /// تصميم الكاج (وصف حر يضيفه المستخدم).
  final String cageDesign;

  const GoodsItem({
    required this.uuid,
    required this.name,
    required this.category,
    required this.purchasePrice,
    required this.salePrice,
    required this.qty,
    required this.lowStock,
    this.description,
    this.notes,
    required this.status,
    this.mainImageUuid,
    required this.createdAt,
    required this.updatedAt,
    this.categoryUuid = '',
    this.supplier = '',
    this.plateRole = '',
    this.unit = 'قطعة',
    this.section = GoodsSection.goods,
    this.plateQuality = '',
    this.installPrice = 0,
    this.qtyDefined = true,
    this.vehicleType = '',
    this.cageType = '',
    this.brand = '',
    this.cageDesign = '',
  });

  bool get isOut => qtyDefined && qty <= 0;
  bool get isLow => qtyDefined && qty > 0 && qty <= lowStock;
  bool get isUnknownQty => !qtyDefined;
  double get stockValue => _r2(qty * purchasePrice);

  factory GoodsItem.fromRow(Map<String, Object?> row) {
    final qty = ((row['qty'] as num?) ?? 0).toDouble();
    return GoodsItem(
      uuid: row['uuid'] as String? ?? '',
      name: row['name'] as String? ?? '',
      category: row['category'] as String? ?? '',
      purchasePrice: ((row['purchase_price'] as num?) ?? 0).toDouble(),
      salePrice: ((row['sale_price'] as num?) ?? 0).toDouble(),
      qty: qty,
      lowStock: ((row['low_stock'] as num?) ?? 1).toDouble(),
      description: row['description'] as String?,
      notes: row['notes'] as String?,
      status: (row['status'] as String?) ?? (qty > 0 ? 'available' : 'out'),
      mainImageUuid: row['main_image_uuid'] as String?,
      createdAt: row['created_at'] as String? ?? '',
      updatedAt: row['updated_at'] as String? ?? '',
      categoryUuid: row['category_uuid'] as String? ?? '',
      supplier: row['supplier'] as String? ?? '',
      plateRole: row['plate_role'] as String? ?? '',
      unit: (row['unit'] as String?)?.trim().isNotEmpty == true
          ? (row['unit'] as String).trim()
          : 'قطعة',
      section: (row['section'] as String?)?.trim().isNotEmpty == true
          ? (row['section'] as String).trim()
          : GoodsSection.goods,
      plateQuality: row['plate_quality'] as String? ?? '',
      installPrice: ((row['install_price'] as num?) ?? 0).toDouble(),
      qtyDefined: ((row['qty_defined'] as num?) ?? 1) != 0,
      vehicleType: row['vehicle_type'] as String? ?? '',
      cageType: row['cage_type'] as String? ?? '',
      brand: row['brand'] as String? ?? '',
      cageDesign: row['cage_design'] as String? ?? '',
    );
  }
}

class GoodsImage {
  final String uuid;
  final String goodsUuid;
  final String dataB64;
  final String mime;
  final int sortOrder;
  final bool isMain;
  final String createdAt;

  const GoodsImage({
    required this.uuid,
    required this.goodsUuid,
    required this.dataB64,
    required this.mime,
    required this.sortOrder,
    required this.isMain,
    required this.createdAt,
  });

  factory GoodsImage.fromRow(Map<String, Object?> row) => GoodsImage(
        uuid: row['uuid'] as String? ?? '',
        goodsUuid: row['goods_uuid'] as String? ?? '',
        dataB64: row['data_b64'] as String? ?? '',
        mime: row['mime'] as String? ?? 'image/jpeg',
        sortOrder: ((row['sort_order'] as num?) ?? 0).toInt(),
        isMain: ((row['is_main'] as num?) ?? 0) != 0,
        createdAt: row['created_at'] as String? ?? '',
      );

  /// بايتات الصورة (فارغة عند تلف البيانات).
  List<int> get bytes {
    try {
      return base64Decode(dataB64);
    } catch (_) {
      return const <int>[];
    }
  }
}

class GoodsStockMove {
  final String uuid;
  final String goodsUuid;
  final double delta;
  final double qtyAfter;
  final String? reason;
  final String createdAt;

  const GoodsStockMove({
    required this.uuid,
    required this.goodsUuid,
    required this.delta,
    required this.qtyAfter,
    this.reason,
    required this.createdAt,
  });

  factory GoodsStockMove.fromRow(Map<String, Object?> row) => GoodsStockMove(
        uuid: row['uuid'] as String? ?? '',
        goodsUuid: row['goods_uuid'] as String? ?? '',
        delta: ((row['delta'] as num?) ?? 0).toDouble(),
        qtyAfter: ((row['qty_after'] as num?) ?? 0).toDouble(),
        reason: row['reason'] as String?,
        createdAt: row['created_at'] as String? ?? '',
      );
}

/// عملية شراء/توريد مخزون: الكمية، ثمن الشراء للوحدة، تاريخ الشراء وملاحظة.
///
/// صفحة السلع لإدارة **المشتريات والمخزون فقط** — لا تسجيل بيع فيها ولا خصم
/// تلقائي بسبب بيع. المبيعات اليومية تُسجَّل في المحل كما هو معتاد.
///
/// التفاصيل تُحفظ داخل `goods_stock_moves.reason` بصيغة `شراء|<json>`:
/// لا عمود جديد ولا جدول جديد، فتبقى المزامنة والاسترجاع كما هما، ويبقى ثمن
/// الشراء التاريخي ثابتاً لا يتغيّر بتغيّر السعر الحالي.
class GoodsPurchase {
  final String moveUuid;
  final String goodsUuid;
  final String date;
  final double qty;
  final double unitCost;
  final String? note;

  /// اسم المورد **وقت التوريد** (لقطة تاريخية لا تتغيّر بتغيّر المورد الحالي).
  final String supplier;

  const GoodsPurchase({
    required this.moveUuid,
    required this.goodsUuid,
    required this.date,
    required this.qty,
    required this.unitCost,
    this.note,
    this.supplier = '',
  });

  double get amount => _r2(qty * unitCost);

  static const String reasonPrefix = 'شراء|';

  static GoodsPurchase? parse(GoodsStockMove move) {
    final raw = move.reason ?? '';
    if (!raw.startsWith(reasonPrefix)) return null;
    try {
      final map = jsonDecode(raw.substring(reasonPrefix.length)) as Map<String, dynamic>;
      final qty = (map['qty'] as num?)?.toDouble() ?? move.delta;
      return GoodsPurchase(
        moveUuid: move.uuid,
        goodsUuid: move.goodsUuid,
        date: (map['date'] as String?)?.isNotEmpty == true
            ? map['date'] as String
            : (move.createdAt.length >= 10 ? move.createdAt.substring(0, 10) : move.createdAt),
        qty: qty,
        unitCost: (map['unit'] as num?)?.toDouble() ?? 0,
        note: map['note'] as String?,
        supplier: map['supplier'] as String? ?? '',
      );
    } catch (_) {
      return null;
    }
  }

  static String encode({
    required double qty,
    required double unitCost,
    required String date,
    String? note,
    String supplier = '',
  }) =>
      reasonPrefix +
      jsonEncode(<String, Object?>{
        'qty': _r2(qty),
        'unit': _r2(unitCost),
        'date': date,
        'note': note,
        'supplier': supplier.trim(),
      });
}

/// نصّ مقروء لحركة مخزون: يخفي الحمولة التقنية ويُظهر وصفاً عربياً.
String goodsMoveLabel(GoodsStockMove move) {
  final raw = move.reason ?? '';
  final purchase = GoodsPurchase.parse(move);
  if (purchase != null) {
    final q = purchase.qty == purchase.qty.roundToDouble()
        ? purchase.qty.toInt().toString()
        : purchase.qty.toStringAsFixed(2);
    return 'شراء/توريد ($q)';
  }
  return raw.isEmpty ? (move.delta >= 0 ? 'توريد' : 'تعديل كمية') : raw;
}

class GoodsDraft {
  final String name;
  final String category;
  final double purchasePrice;

  /// ثمن البيع **مرجعي فقط** — لا يُسجَّل بيع من صفحة السلع.
  final double salePrice;
  final double qty;
  final double lowStock;
  final String? description;
  final String? notes;

  /// وحدة القياس (قطعة افتراضياً).
  final String unit;

  /// تاريخ شراء الكمية الافتتاحية (YYYY-MM-DD؛ فارغ = اليوم).
  final String purchaseDate;

  /// التصنيف الهرمي (uuid) والمورّد.
  final String categoryUuid;
  final String supplier;

  /// نوع الاستعمال في الترقيم (يُدار من صفحة السلع فقط).
  final String plateRole;

  /// القسم المعروض (السلع / الترقيم / الكاج).
  final String section;

  /// نوع اللوحة المرتبط بالمنتج — مفتاح نوع (مدمج أو مخصّص).
  final String plateQuality;

  /// ثمن خدمة التركيب المقترح (اختياري).
  final double installPrice;

  /// false = الكمية غير محددة (حقل فارغ).
  final bool qtyDefined;

  /// car / motorcycle / '' (للسلع العامة).
  final String vehicleType;

  /// normal / chrome / brand / '' (للسلع العامة).
  final String cageType;

  /// ماركة الكاج (اختياري، عند النوع «ماركات»).
  final String brand;

  /// تصميم الكاج (اختياري).
  final String cageDesign;

  const GoodsDraft({
    required this.name,
    required this.category,
    required this.purchasePrice,
    required this.salePrice,
    required this.qty,
    this.lowStock = 1,
    this.unit = 'قطعة',
    this.description,
    this.notes,
    this.purchaseDate = '',
    this.categoryUuid = '',
    this.supplier = '',
    this.plateRole = '',
    this.section = GoodsSection.goods,
    this.plateQuality = '',
    this.installPrice = 0,
    this.qtyDefined = true,
    this.vehicleType = '',
    this.cageType = '',
    this.brand = '',
    this.cageDesign = '',
  });
}

/// أقسام صفحة السلع الثلاثة — واجهات عرض وتصنيف لنفس قاعدة المخزون.
class GoodsSection {
  const GoodsSection._();
  static const String goods = 'goods';
  static const String plates = 'plates';
  static const String cages = 'cages';

  static const List<String> all = <String>[goods, plates, cages];

  static String label(String section) => switch (section) {
        plates => 'الترقيم',
        cages => 'الكاج',
        _ => 'السلع',
      };
}

/// أنواع استعمال السلعة في الترقيم — تُضبط من صفحة السلع فقط.
class GoodsPlateRole {
  const GoodsPlateRole._();
  static const String none = '';
  static const String plate = 'plate';
  static const String cageCar = 'cage_car';
  static const String cageMoto = 'cage_moto';

  /// كاج بلوغو (إطار الشعار) — منتج مستقل عن شعار الماركة.
  static const String cageLogo = 'cage_logo';

  /// شعار ماركة (Dacia/Renault/Yamaha…) يُستهلك لوحتان منه في كاج بلوغو.
  static const String logo = 'logo';
  static const String extra = 'extra';

  static const List<String> all = <String>[plate, cageCar, cageMoto, cageLogo, logo, extra];

  static String label(String role) => switch (role) {
        plate => 'مادة لوحة',
        cageCar => 'كاج سيارة',
        cageMoto => 'كاج دراجة',
        cageLogo => 'كاج بلوغو',
        logo => 'شعار ماركة',
        extra => 'مادة إضافية',
        _ => 'غير مخصّصة',
      };
}

/// أول عشرة أحرف من تاريخ ISO (بلا وقت).
String isoDay(String iso) => iso.length >= 10 ? iso.substring(0, 10) : iso;

/// صورة مُدخلة (بايتات خام من المعرض) قبل الحفظ.
class GoodsImageInput {
  final List<int> bytes;
  final String mime;
  const GoodsImageInput({required this.bytes, this.mime = 'image/jpeg'});
}

/// نوع لوحة: مفتاح + اسم معروض + هل هو مدمج.
class PlateTypeOption {
  final String key;
  final String name;
  final bool builtin;
  const PlateTypeOption({required this.key, required this.name, required this.builtin});
}

/// نوع كاج: مفتاح + اسم + تفعيل + هل هو مدمج.
class CageTypeOption {
  final String key;
  final String name;
  final bool active;
  final bool builtin;
  const CageTypeOption({
    required this.key,
    required this.name,
    this.active = true,
    required this.builtin,
  });
}

/// نتيجة تصحيح تصنيف المنتجات القائمة (بلا حذف أو إعادة إنشاء).
class GoodsNormalizeResult {
  final int movedToPlates;
  final int movedToCages;
  final int roleFixed;
  const GoodsNormalizeResult({
    this.movedToPlates = 0,
    this.movedToCages = 0,
    this.roleFixed = 0,
  });

  int get total => movedToPlates + movedToCages + roleFixed;
}

class GoodsStats {
  final int products;
  final double totalQty;
  final double stockValue;
  final int outOfStock;
  final int lowStock;

  const GoodsStats({
    required this.products,
    required this.totalQty,
    required this.stockValue,
    required this.outOfStock,
    required this.lowStock,
  });

  static const GoodsStats empty = GoodsStats(
    products: 0,
    totalQty: 0,
    stockValue: 0,
    outOfStock: 0,
    lowStock: 0,
  );
}

/// تصنيف سلعة (يدعم التصنيفات الفرعية: `parentUuid` فارغ = تصنيف رئيسي).
class GoodsCategory {
  final String uuid;
  final String parentUuid;
  final String name;
  final int sortOrder;

  /// صورة الصنف (base64) — تُعرض في بطاقة الصنف.
  final String imageB64;

  const GoodsCategory({
    required this.uuid,
    required this.name,
    this.parentUuid = '',
    this.sortOrder = 0,
    this.imageB64 = '',
  });

  bool get isRoot => parentUuid.isEmpty;

  factory GoodsCategory.fromRow(Map<String, Object?> row) => GoodsCategory(
        uuid: row['uuid'] as String? ?? '',
        parentUuid: row['parent_uuid'] as String? ?? '',
        name: row['name'] as String? ?? '',
        sortOrder: ((row['sort_order'] as num?) ?? 0).toInt(),
        imageB64: row['image_b64'] as String? ?? '',
      );
}

/// التصنيفات الافتراضية الثمانية — تُزرع مرّة واحدة لكل مالك.
const List<String> kDefaultGoodsCategories = <String>[
  'المفاتيح ولوازمها',
  'الأقفال والحدادة',
  'ريموتات ومفاتيح السيارات الإلكترونية',
  'قطع غيار الأجهزة المنزلية',
  'الأدوات ومعدات العمل',
  'اللوازم الكهربائية والإلكترونية',
  'المواد الاستهلاكية',
  'أخرى',
];

/// شجرة تصنيفات جاهزة للعرض (بأي عمق): صنف + أبناؤه.
class GoodsCategoryNode {
  final GoodsCategory category;
  final List<GoodsCategoryNode> children;
  const GoodsCategoryNode(this.category, this.children);

  String get name => category.name;
  String get uuid => category.uuid;
  String get imageB64 => category.imageB64;
  bool get isRoot => category.isRoot;

  /// عدد الفروع (بأي عمق) تحت هذا الصنف.
  int get subCount => children.fold<int>(children.length, (sum, c) => sum + c.subCount);

  Iterable<GoodsCategoryNode> flatten() sync* {
    yield this;
    for (final child in children) {
      yield* child.flatten();
    }
  }
}

class GoodsRepository {
  GoodsRepository(this.service, {this.ownerUid, this.recorder});

  final DatabaseService service;
  final String? ownerUid;
  final OpRecorder? recorder;

  static const String entityItems = 'goods_items';
  static const String entityImages = 'goods_images';
  static const String entityMoves = 'goods_stock_moves';

  /// حدّ أقصى لحجم الصورة الواحدة قبل الترميز (2 ميغابايت).
  static const int maxImageBytes = 2 * 1024 * 1024;
  static const int maxImagesPerItem = 8;

  void _requireOwner() {
    if (ownerUid == null || ownerUid!.isEmpty) {
      throw const OwnerDeniedException('صفحة السلع خاصّة بمالك التطبيق فقط');
    }
  }

  OpRecorder get _rec => recorder ?? OpRecorder();

  // ---------------- قراءة ----------------

  Future<List<GoodsItem>> list({
    String query = '',
    String? category,
    String? categoryUuid,
    bool onlyLow = false,
    bool onlyOut = false,
    String section = '',
    int limit = 300,
  }) async {
    _requireOwner();
    final db = await service.database;
    final where = <String>['owner_uid = ?'];
    final args = <Object?>[ownerUid];
    final q = query.trim();
    if (q.isNotEmpty) {
      where.add('name LIKE ?');
      args.add('%$q%');
    }
    if (category != null && category.isNotEmpty) {
      where.add('category = ?');
      args.add(category);
    }
    if (categoryUuid != null && categoryUuid.isNotEmpty) {
      final ids = await descendantIds(categoryUuid);
      _legacyNames = <String, String>{
        for (final g in await listCategories()) g.uuid: g.name,
      };
      where.add('(category_uuid IN (${List<String>.filled(ids.length, '?').join(',')}) '
          "OR (category_uuid = '' AND category IN (${List<String>.filled(ids.length, '?').join(',')})))");
      args.addAll(ids);
      args.addAll(ids.map((id) => _legacyNames[id] ?? ''));
    }
    if (section.isNotEmpty) {
      where.add('section = ?');
      args.add(section);
    }
    if (onlyOut) {
      where.add('qty_defined = 1 AND qty <= 0');
    }
    if (onlyLow) {
      where.add('qty_defined = 1 AND qty > 0 AND qty <= low_stock');
    }
    final rows = await db.query(
      'goods_items',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'created_at DESC',
      limit: limit,
    );
    return rows.map(GoodsItem.fromRow).toList(growable: false);
  }

  Future<GoodsItem?> get(String uuid) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'goods_items',
      where: 'uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[uuid, ownerUid],
      limit: 1,
    );
    return rows.isEmpty ? null : GoodsItem.fromRow(rows.first);
  }

  Future<List<GoodsImage>> images(String goodsUuid) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'goods_images',
      where: 'goods_uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[goodsUuid, ownerUid],
      orderBy: 'is_main DESC, sort_order ASC, created_at ASC',
    );
    return rows.map(GoodsImage.fromRow).toList(growable: false);
  }

  Future<List<GoodsStockMove>> moves(String goodsUuid) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'goods_stock_moves',
      where: 'goods_uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[goodsUuid, ownerUid],
      orderBy: 'created_at DESC',
      limit: 100,
    );
    return rows.map(GoodsStockMove.fromRow).toList(growable: false);
  }

  Future<List<String>> categories() async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.rawQuery(
      'SELECT DISTINCT category FROM goods_items WHERE owner_uid = ? AND category <> \'\' ORDER BY category ASC',
      <Object?>[ownerUid],
    );
    return rows.map((r) => r['category'] as String? ?? '').where((c) => c.isNotEmpty).toList(growable: false);
  }

  /// خريطة (uuid → الاسم) للأسماء القديمة المخزّنة نصياً، لتصفية السلع القديمة.
  Map<String, String> _legacyNames = <String, String>{};

  /// كل التصنيفات مرتّبة، وشجرة جاهزة للعرض.
  Future<List<GoodsCategory>> listCategories() async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'goods_categories',
      where: 'owner_uid = ?',
      whereArgs: <Object?>[ownerUid],
      orderBy: 'sort_order ASC, created_at ASC',
    );
    final list = rows.map(GoodsCategory.fromRow).toList(growable: false);
    _legacyNames = <String, String>{for (final g in list) g.uuid: g.name};
    return list;
  }

  /// شجرة كاملة بأي عمق: جذور + فروعها الفرعية.
  Future<List<GoodsCategoryNode>> categoryTree() async {
    final all = await listCategories();
    final byParent = <String, List<GoodsCategory>>{};
    for (final g in all) {
      (byParent[g.parentUuid] ??= <GoodsCategory>[]).add(g);
    }
    List<GoodsCategoryNode> build(String parent) => <GoodsCategoryNode>[
          for (final g in byParent[parent] ?? const <GoodsCategory>[])
            GoodsCategoryNode(g, build(g.uuid)),
        ];
    return build('');
  }

  /// زرع التصنيفات الافتراضية مرّة واحدة لكل مالك (لا تمسّ تصنيفات موجودة).
  Future<void> ensureDefaultCategories() async {
    _requireOwner();
    final db = await service.database;
    final existing = await db.query('goods_categories',
        columns: <String>['uuid'], where: 'owner_uid = ?', whereArgs: <Object?>[ownerUid], limit: 1);
    if (existing.isNotEmpty) return;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      var order = 0;
      for (final name in kDefaultGoodsCategories) {
        final uuid = uuidV4();
        final row = <String, Object?>{
          'uuid': uuid,
          'owner_uid': ownerUid,
          'parent_uuid': '',
          'name': name,
          'sort_order': order++,
          'created_at': now,
        };
        await txn.insert('goods_categories', row, conflictAlgorithm: ConflictAlgorithm.ignore);
        await _rec.record(txn, entity: 'goods_categories', entityKey: uuid, type: OpType.insert, after: row);
      }
    });
    await listCategories();
  }

  /// إضافة تصنيف (رئيسي أو فرعي).
  Future<String> createCategory(String name, {String parentUuid = ''}) async {
    _requireOwner();
    final clean = name.trim();
    if (clean.isEmpty) throw const HesabatiException('اسم التصنيف مطلوب');
    final db = await service.database;
    final dupe = await db.query('goods_categories',
        columns: <String>['uuid'],
        where: 'owner_uid = ? AND parent_uuid = ? AND name = ?',
        whereArgs: <Object?>[ownerUid, parentUuid, clean],
        limit: 1);
    if (dupe.isNotEmpty) throw const HesabatiException('هذا التصنيف موجود مسبقاً');
    final siblings = await db.query('goods_categories',
        columns: <String>['sort_order'],
        where: 'owner_uid = ? AND parent_uuid = ?',
        whereArgs: <Object?>[ownerUid, parentUuid]);
    final nextOrder = siblings.isEmpty
        ? 0
        : siblings.map((r) => ((r['sort_order'] as num?) ?? 0).toInt()).reduce((a, b) => a > b ? a : b) + 1;
    final uuid = uuidV4();
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final row = <String, Object?>{
        'uuid': uuid,
        'owner_uid': ownerUid,
        'parent_uuid': parentUuid,
        'name': clean,
        'sort_order': nextOrder,
        'created_at': now,
      };
      await txn.insert('goods_categories', row);
      await _rec.record(txn, entity: 'goods_categories', entityKey: uuid, type: OpType.insert, after: row);
      await service.audit(txn, 'goods_categories', 'create', clean);
    });
    _legacyNames[uuid] = clean;
    return uuid;
  }

  Future<void> renameCategory(String uuid, String name) async {
    _requireOwner();
    final clean = name.trim();
    if (clean.isEmpty) throw const HesabatiException('اسم التصنيف مطلوب');
    final db = await service.database;
    await db.transaction((txn) async {
      final before = await txn.query('goods_categories',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid], limit: 1);
      if (before.isEmpty) throw const HesabatiException('التصنيف غير موجود');
      await txn.update('goods_categories', <String, Object?>{'name': clean},
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      final after = await txn.query('goods_categories',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid], limit: 1);
      await _rec.record(txn, entity: 'goods_categories', entityKey: uuid, type: OpType.update,
          before: before.first, after: after.isEmpty ? null : after.first);
      await service.audit(txn, 'goods_categories', 'update', clean);
    });
    _legacyNames[uuid] = clean;
  }

  /// كل الأصناف المتحدرة (بأي عمق) من صنف، بما فيه هو.
  Future<List<String>> descendantIds(String uuid) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'goods_categories',
      columns: <String>['uuid', 'parent_uuid'],
      where: 'owner_uid = ?',
      whereArgs: <Object?>[ownerUid],
    );
    final children = <String, List<String>>{};
    for (final r in rows) {
      final parent = (r['parent_uuid'] as String?) ?? '';
      (children[parent] ??= <String>[]).add(r['uuid'] as String? ?? '');
    }
    final out = <String>[uuid];
    final stack = <String>[uuid];
    while (stack.isNotEmpty) {
      final current = stack.removeLast();
      for (final child in children[current] ?? const <String>[]) {
        if (out.contains(child)) continue;
        out.add(child);
        stack.add(child);
      }
    }
    return out;
  }

  /// عدد السلع مباشرةً في كل صنف (uuid → عدد).
  Future<Map<String, int>> itemCounts() async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.rawQuery(
      'SELECT category_uuid, COUNT(*) AS c FROM goods_items '
      'WHERE owner_uid = ? AND category_uuid <> \'\' GROUP BY category_uuid',
      <Object?>[ownerUid],
    );
    return <String, int>{
      for (final r in rows)
        (r['category_uuid'] as String? ?? ''): ((r['c'] as num?) ?? 0).toInt(),
    };
  }

  /// الصورة المختارة لصنف (base64) — فارغة = بلا صورة.
  Future<void> setCategoryImage(String uuid, List<int>? bytes, {String mime = 'image/jpeg'}) async {
    _requireOwner();
    if (bytes != null && bytes.length > maxImageBytes) {
      throw const HesabatiException('حجم الصورة كبير جداً (الحد 2 ميغابايت)');
    }
    final db = await service.database;
    await db.transaction((txn) async {
      final before = await txn.query('goods_categories',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid], limit: 1);
      if (before.isEmpty) throw const HesabatiException('التصنيف غير موجود');
      final value = bytes == null || bytes.isEmpty ? '' : base64Encode(bytes);
      await txn.update('goods_categories', <String, Object?>{'image_b64': value},
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      await _rec.record(txn, entity: 'goods_categories', entityKey: uuid, type: OpType.update,
          before: before.first, after: <String, Object?>{...before.first, 'image_b64': value});
    });
  }

  /// نقل كل سلع صنف (وفروعه) إلى صنف آخر (أو إلى «بلا صنف»).
  Future<int> moveItems(String fromUuid, String toUuid) async {
    _requireOwner();
    final ids = await descendantIds(fromUuid);
    final db = await service.database;
    Map<String, Object?>? target;
    if (toUuid.isNotEmpty) {
      final rows = await db.query('goods_categories',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[toUuid, ownerUid], limit: 1);
      if (rows.isNotEmpty) target = rows.first;
    }
    final name = (target?['name'] as String?) ?? '';
    final now = DateTime.now().toIso8601String();
    final marks = List<String>.filled(ids.length, '?').join(',');
    final args = <Object?>[toUuid, name, now, ownerUid, ...ids];
    final res = await db.rawUpdate(
      'UPDATE goods_items SET category_uuid = ?, category = ?, updated_at = ? '
      'WHERE owner_uid = ? AND category_uuid IN ($marks)',
      args,
    );
    return res;
  }

  /// حذف تصنيف: تُنقل التصنيفات الفرعية إلى الأب، وتُفرَّغ السلع من التصنيف
  /// (لا تُحذف أي سلعة ولا يُمسّ أي رصيد).
  Future<void> deleteCategory(String uuid, {String? moveItemsTo}) async {
    _requireOwner();
    final ids = await descendantIds(uuid);
    if (moveItemsTo != null && ids.contains(moveItemsTo)) {
      throw const HesabatiException('لا يمكن النقل إلى صنف داخل نفس الصنف المحذوف');
    }
    final db = await service.database;
    await db.transaction((txn) async {
      final before = await txn.query('goods_categories',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid], limit: 1);
      if (before.isEmpty) throw const HesabatiException('التصنيف غير موجود');
      final parent = before.first['parent_uuid'] as String? ?? '';
      // الفروع المباشرة تصعد إلى الأب (لا تُحذف).
      await txn.update('goods_categories', <String, Object?>{'parent_uuid': parent},
          where: 'owner_uid = ? AND parent_uuid = ?', whereArgs: <Object?>[ownerUid, uuid]);
      // سلع هذا الصنف وفروعه: تُنقل إلى الصنف المختار أو تبقى بلا صنف.
      final now = DateTime.now().toIso8601String();
      final targetUuid = moveItemsTo ?? '';
      String targetName = '';
      if (targetUuid.isNotEmpty) {
        final t = await txn.query('goods_categories',
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[targetUuid, ownerUid], limit: 1);
        if (t.isEmpty) throw const HesabatiException('الصنف الهدف غير موجود');
        targetName = t.first['name'] as String? ?? '';
      }
      final marks = List<String>.filled(ids.length, '?').join(',');
      await txn.rawUpdate(
        'UPDATE goods_items SET category_uuid = ?, category = ?, updated_at = ? '
        'WHERE owner_uid = ? AND category_uuid IN ($marks)',
        <Object?>[targetUuid, targetName, now, ownerUid, ...ids],
      );
      // حذف الصنف وكل فروعه (بعد ترحيل سلعها).
      await txn.delete('goods_categories',
          where: 'owner_uid = ? AND uuid IN ($marks)', whereArgs: <Object?>[ownerUid, ...ids]);
      await _rec.record(txn, entity: 'goods_categories', entityKey: uuid, type: OpType.delete, before: before.first);
      await service.audit(txn, 'goods_categories', 'delete', before.first['name'] as String? ?? '');
    });
    _legacyNames.remove(uuid);
  }

  /// سلع الترقيم (بحسب دورها) — تُدار من صفحة السلع وتُستهلك عند الحفظ.
  Future<List<GoodsItem>> listByPlateRoles(List<String> roles) async {
    _requireOwner();
    if (roles.isEmpty) return const <GoodsItem>[];
    final db = await service.database;
    final marks = List<String>.filled(roles.length, '?').join(',');
    final rows = await db.query(
      'goods_items',
      where: 'owner_uid = ? AND plate_role IN ($marks)',
      whereArgs: <Object?>[ownerUid, ...roles],
      orderBy: 'name COLLATE NOCASE ASC',
    );
    return rows.map(GoodsItem.fromRow).toList(growable: false);
  }

  /// تصحيح آمن لتصنيف المنتجات القائمة **دون إعادة إنشاء أو حذف**:
  ///  * منتج في «السلع» وله دور ترقيم/كاج ⇒ يُنقل إلى قسمه الصحيح.
  ///  * منتج في «الترقيم»/«الكاج» بلا دور صالح ⇒ يُضبط دوره الافتراضي.
  /// الكميات والأسعار والصور والمعرّفات لا تُمس إطلاقاً.
  Future<GoodsNormalizeResult> normalizeSections() async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'goods_items',
      columns: <String>['uuid', 'section', 'plate_role'],
      where: 'owner_uid = ?',
      whereArgs: <Object?>[ownerUid],
    );
    var toPlates = 0, toCages = 0, roleFixed = 0;
    await db.transaction((txn) async {
      for (final r in rows) {
        final uuid = r['uuid'] as String? ?? '';
        var section = (r['section'] as String?) ?? GoodsSection.goods;
        var role = (r['plate_role'] as String?) ?? '';
        final oldSection = section;
        final oldRole = role;
        if (section == GoodsSection.goods && role.isNotEmpty) {
          section = (role == GoodsPlateRole.plate || role == GoodsPlateRole.extra)
              ? GoodsSection.plates
              : GoodsSection.cages;
        }
        if (section == GoodsSection.plates &&
            role != GoodsPlateRole.plate &&
            role != GoodsPlateRole.extra) {
          role = GoodsPlateRole.plate;
        }
        if (section == GoodsSection.cages &&
            role != GoodsPlateRole.cageCar &&
            role != GoodsPlateRole.cageMoto &&
            role != GoodsPlateRole.cageLogo &&
            role != GoodsPlateRole.logo) {
          role = GoodsPlateRole.cageCar;
        }
        if (section == GoodsSection.goods) role = GoodsPlateRole.none;
        if (section == oldSection && role == oldRole) continue;
        await txn.update(
          'goods_items',
          <String, Object?>{'section': section, 'plate_role': role},
          where: 'uuid = ? AND owner_uid = ?',
          whereArgs: <Object?>[uuid, ownerUid],
        );
        if (oldSection == GoodsSection.goods && section == GoodsSection.plates) {
          toPlates++;
        } else if (oldSection == GoodsSection.goods && section == GoodsSection.cages) {
          toCages++;
        } else {
          roleFixed++;
        }
      }
    });
    return GoodsNormalizeResult(
      movedToPlates: toPlates,
      movedToCages: toCages,
      roleFixed: roleFixed,
    );
  }

  // ---------------- أنواع الكاج (مدمجة + مضافة) ----------------

  /// أنواع الكاج المدمجة — تبقى متاحة دائماً.
  static const List<String> builtinCageTypeKeys = <String>['normal', 'chrome', 'brand'];
  static const List<String> builtinCageTypeLabels = <String>['عادي', 'كرومي', 'ماركات'];

  /// أنواع الكاج المتاحة: المدمجة ثم المضافة (مع حالة التفعيل).
  Future<List<CageTypeOption>> cageTypes({bool includeInactive = true}) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'cage_types',
      where: 'owner_uid = ?',
      whereArgs: <Object?>[ownerUid],
      orderBy: 'sort_order ASC, name COLLATE NOCASE ASC',
    );
    return <CageTypeOption>[
      for (var i = 0; i < builtinCageTypeKeys.length; i++)
        CageTypeOption(
          key: builtinCageTypeKeys[i],
          name: builtinCageTypeLabels[i],
          builtin: true,
        ),
      for (final r in rows)
        if (includeInactive || ((r['active'] as num?) ?? 1) != 0)
          CageTypeOption(
            key: r['key'] as String? ?? '',
            name: r['name'] as String? ?? '',
            active: ((r['active'] as num?) ?? 1) != 0,
            builtin: false,
          ),
    ];
  }

  Future<CageTypeOption> addCageType(String name) async {
    _requireOwner();
    final clean = name.trim();
    if (clean.isEmpty) throw const HesabatiException('اسم نوع الكاج مطلوب');
    final db = await service.database;
    final dupe = await db.query(
      'cage_types',
      where: 'owner_uid = ? AND name = ? COLLATE NOCASE',
      whereArgs: <Object?>[ownerUid, clean],
      limit: 1,
    );
    if (dupe.isNotEmpty) {
      return CageTypeOption(
        key: dupe.first['key'] as String? ?? '',
        name: dupe.first['name'] as String? ?? clean,
        active: ((dupe.first['active'] as num?) ?? 1) != 0,
        builtin: false,
      );
    }
    final existing = await db.query('cage_types',
        columns: <String>['sort_order'], where: 'owner_uid = ?', whereArgs: <Object?>[ownerUid]);
    final next = existing.isEmpty
        ? 0
        : existing
                .map((r) => ((r['sort_order'] as num?) ?? 0).toInt())
                .reduce((a, b) => a > b ? a : b) +
            1;
    final uuid = uuidV4();
    final key = 'custom_$uuid';
    await db.insert('cage_types', <String, Object?>{
      'uuid': uuid,
      'owner_uid': ownerUid,
      'key': key,
      'name': clean,
      'active': 1,
      'sort_order': next,
      'created_at': DateTime.now().toIso8601String(),
    });
    return CageTypeOption(key: key, name: clean, builtin: false);
  }

  Future<void> renameCageType(String key, String name) async {
    _requireOwner();
    final clean = name.trim();
    if (clean.isEmpty) throw const HesabatiException('اسم نوع الكاج مطلوب');
    if (builtinCageTypeKeys.contains(key)) {
      throw const HesabatiException('الأنواع المدمجة لا تُعدّل');
    }
    final db = await service.database;
    await db.update(
      'cage_types',
      <String, Object?>{'name': clean},
      where: 'key = ? AND owner_uid = ?',
      whereArgs: <Object?>[key, ownerUid],
    );
  }

  Future<void> setCageTypeActive(String key, bool active) async {
    _requireOwner();
    final db = await service.database;
    await db.update(
      'cage_types',
      <String, Object?>{'active': active ? 1 : 0},
      where: 'key = ? AND owner_uid = ?',
      whereArgs: <Object?>[key, ownerUid],
    );
  }

  /// حذف نوع كاج **غير مستعمل** فقط؛ لا يُحذف أي منتج.
  Future<void> deleteCageType(String key) async {
    _requireOwner();
    if (builtinCageTypeKeys.contains(key)) {
      throw const HesabatiException('الأنواع المدمجة تُعطَّل ولا تُحذف');
    }
    final db = await service.database;
    final used = await db.query(
      'goods_items',
      columns: <String>['uuid'],
      where: 'owner_uid = ? AND cage_type = ?',
      whereArgs: <Object?>[ownerUid, key],
      limit: 1,
    );
    if (used.isNotEmpty) {
      throw const HesabatiException(
        'هذا النوع مستعمل في منتجات موجودة. عطّله بدل حذفه، أو غيّر نوع تلك المنتجات أولاً.',
      );
    }
    await db.delete('cage_types',
        where: 'key = ? AND owner_uid = ?', whereArgs: <Object?>[key, ownerUid]);
  }

  // ---------------- الموردون ----------------

  /// قائمة الموردين: المحفوظون + الأسماء المستعملة سابقاً في المنتجات.
  Future<List<String>> suppliers() async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'goods_suppliers',
      columns: <String>['name'],
      where: 'owner_uid = ?',
      whereArgs: <Object?>[ownerUid],
    );
    final used = await db.rawQuery(
      'SELECT DISTINCT supplier FROM goods_items '
      'WHERE owner_uid = ? AND supplier IS NOT NULL AND supplier <> \'\'',
      <Object?>[ownerUid],
    );
    final out = <String>[];
    final seen = <String>{};
    for (final r in <Map<String, Object?>>[...rows, ...used]) {
      final name = (r['name'] ?? r['supplier'] ?? '').toString().trim();
      if (name.isEmpty) continue;
      if (seen.add(name.toLowerCase())) out.add(name);
    }
    out.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return out;
  }

  /// إضافة مورد جديد للقائمة (لا يعدّل منتجات قديمة).
  Future<String> addSupplier(String name) async {
    _requireOwner();
    final clean = name.trim();
    if (clean.isEmpty) throw const HesabatiException('اسم المورد مطلوب');
    final db = await service.database;
    final dupe = await db.query(
      'goods_suppliers',
      where: 'owner_uid = ? AND name = ? COLLATE NOCASE',
      whereArgs: <Object?>[ownerUid, clean],
      limit: 1,
    );
    if (dupe.isNotEmpty) return dupe.first['name'] as String? ?? clean;
    await db.insert('goods_suppliers', <String, Object?>{
      'uuid': uuidV4(),
      'owner_uid': ownerUid,
      'name': clean,
      'created_at': DateTime.now().toIso8601String(),
    });
    return clean;
  }

  // ---------------- أنواع اللوحات (مدمجة + مضافة من المستخدم) ----------------

  /// الأنواع المدمجة الأربعة — تبقى دائماً متاحة ولا تُحذف.
  static const List<String> builtinPlateTypeLabels = <String>[
    'طبع قشر فرنسية',
    'طبع قشر ألمانية',
    'صباغة فرنسية',
    'صباغة ألمانية',
  ];

  /// أنواع اللوحات المتاحة: المدمجة ثم ما أضافه المستخدم (مرتبة).
  Future<List<PlateTypeOption>> plateTypes() async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'plate_types',
      where: 'owner_uid = ?',
      whereArgs: <Object?>[ownerUid],
      orderBy: 'sort_order ASC, name COLLATE NOCASE ASC',
    );
    return <PlateTypeOption>[
      for (var i = 0; i < builtinPlateTypeLabels.length; i++)
        PlateTypeOption(
          key: _builtinTypeKeys[i],
          name: builtinPlateTypeLabels[i],
          builtin: true,
        ),
      for (final r in rows)
        PlateTypeOption(
          key: r['key'] as String? ?? '',
          name: r['name'] as String? ?? '',
          builtin: false,
        ),
    ];
  }

  static const List<String> _builtinTypeKeys = <String>[
    'frenchLayer',
    'germanLayer',
    'frenchPaint',
    'germanPaint',
  ];

  /// إضافة نوع لوحة جديد (يظهر فوراً في استمارة السلع واستمارة الترقيم).
  Future<PlateTypeOption> addPlateType(String name) async {
    _requireOwner();
    final clean = name.trim();
    if (clean.isEmpty) throw const HesabatiException('اسم نوع اللوحة مطلوب');
    final db = await service.database;
    final dupe = await db.query(
      'plate_types',
      where: 'owner_uid = ? AND name = ? COLLATE NOCASE',
      whereArgs: <Object?>[ownerUid, clean],
      limit: 1,
    );
    if (dupe.isNotEmpty) {
      return PlateTypeOption(
        key: dupe.first['key'] as String? ?? '',
        name: dupe.first['name'] as String? ?? clean,
        builtin: false,
      );
    }
    final existing = await db.query(
      'plate_types',
      columns: <String>['sort_order'],
      where: 'owner_uid = ?',
      whereArgs: <Object?>[ownerUid],
    );
    final next = existing.isEmpty
        ? 0
        : existing
                .map((r) => ((r['sort_order'] as num?) ?? 0).toInt())
                .reduce((a, b) => a > b ? a : b) +
            1;
    final uuid = uuidV4();
    final key = 'custom_$uuid';
    final row = <String, Object?>{
      'uuid': uuid,
      'owner_uid': ownerUid,
      'key': key,
      'name': clean,
      'sort_order': next,
      'created_at': DateTime.now().toIso8601String(),
    };
    // أنواع اللوحات محلية (لا تغيير في مخطط السحابة) — تبقى بعد إعادة التشغيل.
    await db.insert('plate_types', row);
    return PlateTypeOption(key: key, name: clean, builtin: false);
  }

  /// تعديل اسم نوع لوحة مخصّص (المدمج يبقى ثابتاً).
  Future<void> renamePlateType(String key, String name) async {
    _requireOwner();
    final clean = name.trim();
    if (clean.isEmpty) throw const HesabatiException('اسم نوع اللوحة مطلوب');
    if (_builtinTypeKeys.contains(key)) {
      throw const HesabatiException('الأنواع المدمجة لا تُعدّل');
    }
    final db = await service.database;
    await db.transaction((txn) async {
      final rows = await txn.query('plate_types',
          where: 'key = ? AND owner_uid = ?', whereArgs: <Object?>[key, ownerUid], limit: 1);
      if (rows.isEmpty) return;
      await txn.update('plate_types', <String, Object?>{'name': clean},
          where: 'key = ? AND owner_uid = ?', whereArgs: <Object?>[key, ownerUid]);
    });
  }

  /// حذف نوع مخصّص: المنتجات تبقى كما هي (يُفرّغ ربط النوع فقط، لا حذف منتج).
  Future<void> deletePlateType(String key) async {
    _requireOwner();
    if (_builtinTypeKeys.contains(key)) {
      throw const HesabatiException('الأنواع المدمجة لا تُحذف');
    }
    final db = await service.database;
    await db.transaction((txn) async {
      final rows = await txn.query('plate_types',
          where: 'key = ? AND owner_uid = ?', whereArgs: <Object?>[key, ownerUid], limit: 1);
      if (rows.isEmpty) return;
      await txn.update('goods_items', <String, Object?>{'plate_quality': ''},
          where: 'owner_uid = ? AND plate_quality = ?', whereArgs: <Object?>[ownerUid, key]);
      await txn.delete('plate_types',
          where: 'key = ? AND owner_uid = ?', whereArgs: <Object?>[key, ownerUid]);
    });
  }

  /// ماركات إضافية أضافها المستخدم لنوع مركبة (تُخزَّن مع ماركات الترقيم).
  Future<List<String>> extraBrands(String vehicle) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'plate_brands',
      columns: <String>['name'],
      where: 'owner_uid = ? AND vehicle = ?',
      whereArgs: <Object?>[ownerUid, vehicle],
      orderBy: 'name COLLATE NOCASE ASC',
    );
    return <String>[
      for (final r in rows)
        if ((r['name'] as String? ?? '').trim().isNotEmpty) (r['name'] as String).trim(),
    ];
  }

  Future<GoodsStats> stats() async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c, COALESCE(SUM(qty),0) AS q, '
      'COALESCE(SUM(qty * purchase_price),0) AS v, '
      'SUM(CASE WHEN qty_defined = 1 AND qty <= 0 THEN 1 ELSE 0 END) AS out_count, '
      'SUM(CASE WHEN qty_defined = 1 AND qty > 0 AND qty <= low_stock THEN 1 ELSE 0 END) AS low_count '
      'FROM goods_items WHERE owner_uid = ?',
      <Object?>[ownerUid],
    );
    if (rows.isEmpty) return GoodsStats.empty;
    final r = rows.first;
    return GoodsStats(
      products: ((r['c'] as num?) ?? 0).toInt(),
      totalQty: ((r['q'] as num?) ?? 0).toDouble(),
      stockValue: _r2(((r['v'] as num?) ?? 0).toDouble()),
      outOfStock: ((r['out_count'] as num?) ?? 0).toInt(),
      lowStock: ((r['low_count'] as num?) ?? 0).toInt(),
    );
  }

  /// تنبيهات انخفاض/نفاد المخزون (تُعرض في الصفحة وفي اللوحة).
  Future<List<GoodsItem>> alerts() async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'goods_items',
      where: 'owner_uid = ? AND qty_defined = 1 AND qty <= low_stock',
      whereArgs: <Object?>[ownerUid],
      orderBy: 'qty ASC',
    );
    return rows.map(GoodsItem.fromRow).toList(growable: false);
  }

  // ---------------- كتابة ----------------

  void _validate(GoodsDraft d) {
    if (d.name.trim().isEmpty) throw const HesabatiException('اسم المنتوج مطلوب');
    if (!d.purchasePrice.isFinite || d.purchasePrice < 0) {
      throw const HesabatiException('ثمن الشراء لا يمكن أن يكون سالباً');
    }
    if (!d.salePrice.isFinite || d.salePrice < 0) {
      throw const HesabatiException('ثمن البيع لا يمكن أن يكون سالباً');
    }
    if (!d.qty.isFinite || d.qty < 0) {
      throw const HesabatiException('الكمية لا يمكن أن تكون سالبة');
    }
    if (!d.installPrice.isFinite || d.installPrice < 0) {
      throw const HesabatiException('ثمن التركيب لا يمكن أن يكون سالباً');
    }
    if (!d.lowStock.isFinite || d.lowStock < 0) {
      throw const HesabatiException('حدّ التنبيه لا يمكن أن يكون سالباً');
    }
  }

  Map<String, Object?> _itemRow({
    required String uuid,
    required GoodsDraft d,
    required String now,
    String? createdAt,
    String? mainImageUuid,
  }) {
    final qty = d.qty;
    // تصنيف متسق: القسم يحدّد الدور، والدور يستنتج القسم إن لم يُحدَّد.
    var section = d.section.trim();
    var role = d.plateRole.trim();
    if (section.isEmpty) section = GoodsSection.goods;
    if (section == GoodsSection.goods && role.isNotEmpty) {
      section = (role == GoodsPlateRole.plate || role == GoodsPlateRole.extra)
          ? GoodsSection.plates
          : GoodsSection.cages;
    }
    if (section == GoodsSection.plates &&
        role != GoodsPlateRole.plate &&
        role != GoodsPlateRole.extra) {
      role = GoodsPlateRole.plate;
    }
    if (section == GoodsSection.cages &&
        role != GoodsPlateRole.cageCar &&
        role != GoodsPlateRole.cageMoto &&
        role != GoodsPlateRole.cageLogo &&
        role != GoodsPlateRole.logo) {
      role = GoodsPlateRole.cageCar;
    }
    if (section == GoodsSection.goods) role = GoodsPlateRole.none;
    return <String, Object?>{
      'uuid': uuid,
      'owner_uid': ownerUid,
      'name': d.name.trim(),
      'category': d.category.trim(),
      'purchase_price': _r2(d.purchasePrice),
      'sale_price': _r2(d.salePrice),
      'qty': d.qtyDefined ? qty : null,
      'qty_defined': d.qtyDefined ? 1 : 0,
      'low_stock': d.lowStock,
      'description': (d.description == null || d.description!.trim().isEmpty) ? null : d.description!.trim(),
      'notes': (d.notes == null || d.notes!.trim().isEmpty) ? null : d.notes!.trim(),
      'status': !d.qtyDefined ? 'unknown' : (qty > 0 ? 'available' : 'out'),
      'main_image_uuid': mainImageUuid,
      'category_uuid': d.categoryUuid.trim(),
      'supplier': d.supplier.trim().isEmpty ? null : d.supplier.trim(),
      'plate_role': role,
      'unit': d.unit.trim().isEmpty ? 'قطعة' : d.unit.trim(),
      'section': section,
      'plate_quality': d.plateQuality.trim(),
      'install_price': _r2(d.installPrice),
      'vehicle_type': d.vehicleType.trim(),
      'cage_type': d.cageType.trim(),
      'brand': d.brand.trim(),
      'cage_design': d.cageDesign.trim(),
      'created_at': createdAt ?? now,
      'updated_at': now,
    };
  }

  /// إضافة منتوج مع صوره — الصورة الأولى تصبح الرئيسية.
  Future<String> createItem(
    GoodsDraft draft, {
    List<GoodsImageInput> images = const <GoodsImageInput>[],
  }) async {
    _requireOwner();
    _validate(draft);
    if (images.length > maxImagesPerItem) {
      throw HesabatiException('الحد الأقصى $maxImagesPerItem صور للمنتوج');
    }
    for (final img in images) {
      if (img.bytes.isEmpty) throw const HesabatiException('صورة فارغة');
      if (img.bytes.length > maxImageBytes) {
        throw const HesabatiException('حجم الصورة كبير جداً (الحد 2 ميغابايت)');
      }
    }

    final db = await service.database;
    final uuid = uuidV4();
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      await txn.insert('goods_items', _itemRow(uuid: uuid, d: draft, now: now));
      var order = 0;
      String? mainUuid;
      for (final img in images) {
        final imageUuid = uuidV4();
        final row = <String, Object?>{
          'uuid': imageUuid,
          'owner_uid': ownerUid,
          'goods_uuid': uuid,
          'data_b64': base64Encode(img.bytes),
          'mime': img.mime,
          'sort_order': order,
          'is_main': order == 0 ? 1 : 0,
          'created_at': now,
        };
        await txn.insert('goods_images', row);
        await _rec.record(
          txn,
          entity: entityImages,
          entityKey: imageUuid,
          type: OpType.insert,
          after: row,
        );
        mainUuid ??= imageUuid;
        order++;
      }
      if (mainUuid != null) {
        await txn.update('goods_items', <String, Object?>{'main_image_uuid': mainUuid},
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      }
      if (draft.qtyDefined && draft.qty > 0) {
        await _insertMove(
          txn,
          goodsUuid: uuid,
          delta: draft.qty,
          qtyAfter: draft.qty,
          reason: GoodsPurchase.encode(
            qty: draft.qty,
            unitCost: draft.purchasePrice,
            date: draft.purchaseDate.isEmpty ? isoDay(now) : draft.purchaseDate,
          ),
          now: now,
        );
      }
      await service.audit(txn, 'goods_items', 'create', draft.name);
      final saved = await _itemById(txn, uuid);
      if (saved != null) {
        await _rec.record(
          txn,
          entity: entityItems,
          entityKey: uuid,
          type: OpType.insert,
          after: saved,
        );
      }
    });
    return uuid;
  }

  /// تعديل بيانات المنتوج (الكمية لها مسار مستقل: [updateQty]).
  Future<void> updateItem(String uuid, GoodsDraft draft) async {
    _requireOwner();
    _validate(draft);
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final existing = await txn.query(
        'goods_items',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[uuid, ownerUid],
        limit: 1,
      );
      if (existing.isEmpty) throw const HesabatiException('المنتوج غير موجود');
      final before = existing.first;
      final currentQty = ((before['qty'] as num?) ?? 0).toDouble();
      final mainImage = before['main_image_uuid'] as String?;

      // تعديل الكمية من النموذج يُسجَّل كحركة مخزون صريحة.
      Map<String, Object?> row = _itemRow(
        uuid: uuid,
        d: draft,
        now: now,
        createdAt: before['created_at'] as String?,
        mainImageUuid: mainImage,
      );
      final qtyDefined = draft.qtyDefined;
      row['qty'] = qtyDefined ? currentQty : null;
      row['qty_defined'] = qtyDefined ? 1 : 0;
      row['status'] = !qtyDefined ? 'unknown' : (currentQty > 0 ? 'available' : 'out');

      await txn.update('goods_items', row,
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);

      if (qtyDefined && (draft.qty - currentQty).abs() > 0.0001) {
        await _insertMove(txn, goodsUuid: uuid, delta: _r2(draft.qty - currentQty),
            qtyAfter: draft.qty, reason: 'تعديل الكمية', now: now);
        await txn.update(
          'goods_items',
          <String, Object?>{
            'qty': draft.qty,
            'status': draft.qty > 0 ? 'available' : 'out',
            'updated_at': now,
          },
          where: 'uuid = ? AND owner_uid = ?',
          whereArgs: <Object?>[uuid, ownerUid],
        );
      }

      await service.audit(txn, 'goods_items', 'update', draft.name);
      final after = await _itemById(txn, uuid);
      if (after != null) {
        await _rec.record(
          txn,
          entity: entityItems,
          entityKey: uuid,
          type: OpType.update,
          before: before,
          after: after,
        );
      }
    });
  }

  Future<void> deleteItem(String uuid) async {
    _requireOwner();
    final db = await service.database;
    await db.transaction((txn) async {
      final items = await txn.query(
        'goods_items',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[uuid, ownerUid],
        limit: 1,
      );
      if (items.isEmpty) return;

      final imgs = await txn.query('goods_images',
          where: 'goods_uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      for (final img in imgs) {
        await txn.delete('goods_images',
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[img['uuid'], ownerUid]);
        await _rec.record(
          txn,
          entity: entityImages,
          entityKey: img['uuid'] as String,
          type: OpType.delete,
          before: img,
        );
      }
      final mv = await txn.query('goods_stock_moves',
          where: 'goods_uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      for (final m in mv) {
        await txn.delete('goods_stock_moves',
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[m['uuid'], ownerUid]);
        await _rec.record(
          txn,
          entity: entityMoves,
          entityKey: m['uuid'] as String,
          type: OpType.delete,
          before: m,
        );
      }
      await txn.delete('goods_items',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      await service.audit(txn, 'goods_items', 'delete', items.first['name'] as String?);
      await _rec.record(
        txn,
        entity: entityItems,
        entityKey: uuid,
        type: OpType.delete,
        before: items.first,
      );
    });
  }

  /// إضافة صورة للمنتوج (تُصبح رئيسية إن كان لا يوجد صورة).
  Future<String> addImage(String goodsUuid, GoodsImageInput input, {bool makeMain = false}) async {
    _requireOwner();
    if (input.bytes.isEmpty) throw const HesabatiException('صورة فارغة');
    if (input.bytes.length > maxImageBytes) {
      throw const HesabatiException('حجم الصورة كبير جداً (الحد 2 ميغابايت)');
    }
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    late String imageUuid;
    await db.transaction((txn) async {
      final existing = await txn.query('goods_images',
          where: 'goods_uuid = ? AND owner_uid = ?', whereArgs: <Object?>[goodsUuid, ownerUid]);
      if (existing.length >= maxImagesPerItem) {
        throw HesabatiException('الحد الأقصى $maxImagesPerItem صور للمنتوج');
      }
      final item = await _itemById(txn, goodsUuid);
      if (item == null) throw const HesabatiException('المنتوج غير موجود');
      final isMain = makeMain || (item['main_image_uuid'] as String?) == null;
      imageUuid = uuidV4();
      final row = <String, Object?>{
        'uuid': imageUuid,
        'owner_uid': ownerUid,
        'goods_uuid': goodsUuid,
        'data_b64': base64Encode(input.bytes),
        'mime': input.mime,
        'sort_order': existing.length,
        'is_main': isMain ? 1 : 0,
        'created_at': now,
      };
      if (isMain) {
        await txn.update('goods_images', <String, Object?>{'is_main': 0},
            where: 'goods_uuid = ? AND owner_uid = ?', whereArgs: <Object?>[goodsUuid, ownerUid]);
      }
      await txn.insert('goods_images', row);
      await _rec.record(
        txn,
        entity: entityImages,
        entityKey: imageUuid,
        type: OpType.insert,
        after: row,
      );
      final before = Map<String, Object?>.from(item);
      await txn.update(
        'goods_items',
        <String, Object?>{
          'main_image_uuid': isMain ? imageUuid : (item['main_image_uuid'] as String?),
          'updated_at': now,
        },
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[goodsUuid, ownerUid],
      );
      final after = await _itemById(txn, goodsUuid);
      if (after != null) {
        await _rec.record(
          txn,
          entity: entityItems,
          entityKey: goodsUuid,
          type: OpType.update,
          before: before,
          after: after,
        );
      }
    });
    return imageUuid;
  }

  Future<void> deleteImage(String imageUuid) async {
    _requireOwner();
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final rows = await txn.query('goods_images',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[imageUuid, ownerUid], limit: 1);
      if (rows.isEmpty) return;
      final image = rows.first;
      final goodsUuid = image['goods_uuid'] as String;
      final before = await _itemById(txn, goodsUuid);
      await txn.delete('goods_images',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[imageUuid, ownerUid]);
      await _rec.record(
        txn,
        entity: entityImages,
        entityKey: imageUuid,
        type: OpType.delete,
        before: image,
      );
      if ((image['is_main'] as num?) == 1) {
        final rest = await txn.query('goods_images',
            where: 'goods_uuid = ? AND owner_uid = ?',
            whereArgs: <Object?>[goodsUuid, ownerUid],
            orderBy: 'sort_order ASC, created_at ASC',
            limit: 1);
        final newMain = rest.isEmpty ? null : rest.first['uuid'] as String;
        if (newMain != null) {
          await txn.update('goods_images', <String, Object?>{'is_main': 1},
              where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[newMain, ownerUid]);
        }
        await txn.update(
          'goods_items',
          <String, Object?>{'main_image_uuid': newMain, 'updated_at': now},
          where: 'uuid = ? AND owner_uid = ?',
          whereArgs: <Object?>[goodsUuid, ownerUid],
        );
        final after = await _itemById(txn, goodsUuid);
        if (before != null && after != null) {
          await _rec.record(
            txn,
            entity: entityItems,
            entityKey: goodsUuid,
            type: OpType.update,
            before: before,
            after: after,
          );
        }
      }
    });
  }

  /// تغيير الصورة الرئيسية.
  Future<void> setMainImage(String goodsUuid, String imageUuid) async {
    _requireOwner();
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final before = await _itemById(txn, goodsUuid);
      if (before == null) throw const HesabatiException('المنتوج غير موجود');
      final imgs = await txn.query('goods_images',
          where: 'goods_uuid = ? AND owner_uid = ?', whereArgs: <Object?>[goodsUuid, ownerUid]);
      if (!imgs.any((i) => i['uuid'] == imageUuid)) {
        throw const HesabatiException('الصورة غير موجودة');
      }
      for (final img in imgs) {
        final shouldBeMain = img['uuid'] == imageUuid;
        final current = ((img['is_main'] as num?) ?? 0) != 0;
        if (current == shouldBeMain) continue;
        final updated = Map<String, Object?>.from(img)..['is_main'] = shouldBeMain ? 1 : 0;
        await txn.update('goods_images', <String, Object?>{'is_main': shouldBeMain ? 1 : 0},
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[img['uuid'], ownerUid]);
        await _rec.record(
          txn,
          entity: entityImages,
          entityKey: img['uuid'] as String,
          type: OpType.update,
          before: img,
          after: updated,
        );
      }
      await txn.update(
        'goods_items',
        <String, Object?>{'main_image_uuid': imageUuid, 'updated_at': now},
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[goodsUuid, ownerUid],
      );
      final after = await _itemById(txn, goodsUuid);
      if (after != null) {
        await _rec.record(
          txn,
          entity: entityItems,
          entityKey: goodsUuid,
          type: OpType.update,
          before: before,
          after: after,
        );
      }
    });
  }

  /// تحديث الكمية (بيع/توريد) — يكتب حركة مخزون وعملية مزامنة.
  /// تجديد المخزون عند شراء كمية جديدة: يزيد الكمية ويسجّل ثمن الشراء والتاريخ.
  ///
  /// لا خصم تلقائي هنا — الصفحة للمشتريات فقط، والمبيعات تُسجَّل في المحل.
  Future<String> addStock({
    required String goodsUuid,
    required double qty,
    required String date,
    double? unitCost,
    String? note,
    String supplier = '',
  }) async {
    _requireOwner();
    if (!qty.isFinite || qty <= 0) {
      throw const HesabatiException('الكمية المشتراة يجب أن تكون أكبر من صفر');
    }
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    late String moveUuid;
    await db.transaction((txn) async {
      final item = await _itemById(txn, goodsUuid);
      if (item == null) throw const HesabatiException('المنتوج غير موجود');
      final current = ((item['qty'] as num?) ?? 0).toDouble();
      final cost = (unitCost ?? ((item['purchase_price'] as num?) ?? 0).toDouble()).toDouble();
      if (!cost.isFinite || cost < 0) {
        throw const HesabatiException('ثمن الشراء غير صالح');
      }
      final after = _r2(current + qty);
      moveUuid = await _insertMove(
        txn,
        goodsUuid: goodsUuid,
        delta: _r2(qty),
        qtyAfter: after,
        reason: GoodsPurchase.encode(
            qty: qty, unitCost: cost, date: date, note: note, supplier: supplier),
        now: now,
      );
      await txn.update(
        'goods_items',
        <String, Object?>{
          'qty': after,
          'qty_defined': 1,
          'purchase_price': _r2(cost),
          'status': after > 0 ? 'available' : 'out',
          'updated_at': now,
        },
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[goodsUuid, ownerUid],
      );
      final itemAfter = await _itemById(txn, goodsUuid);
      await service.audit(txn, 'goods_items', 'restock', goodsUuid);
      if (itemAfter != null) {
        await _rec.record(
          txn,
          entity: entityItems,
          entityKey: goodsUuid,
          type: OpType.update,
          before: item,
          after: itemAfter,
        );
      }
    });
    return moveUuid;
  }

  /// مشتريات المخزون في فترة (بتاريخ الشراء المحفوظ في الحركة).
  Future<List<GoodsPurchase>> purchases({String? from, String? to}) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'goods_stock_moves',
      where: 'owner_uid = ? AND reason LIKE ?',
      whereArgs: <Object?>[ownerUid, '${GoodsPurchase.reasonPrefix}%'],
      orderBy: 'created_at DESC',
      limit: 2000,
    );
    final all = rows
        .map(GoodsStockMove.fromRow)
        .map(GoodsPurchase.parse)
        .whereType<GoodsPurchase>()
        .toList();
    if (from == null || to == null) return all;
    return all
        .where((p) => p.date.compareTo(from) >= 0 && p.date.compareTo(to) <= 0)
        .toList();
  }

  Future<void> updateQty(String goodsUuid, double newQty, {String? reason}) async {
    _requireOwner();
    if (!newQty.isFinite || newQty < 0) {
      throw const HesabatiException('الكمية لا يمكن أن تكون سالبة');
    }
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final item = await _itemById(txn, goodsUuid);
      if (item == null) throw const HesabatiException('المنتوج غير موجود');
      final current = ((item['qty'] as num?) ?? 0).toDouble();
      final delta = _r2(newQty - current);
      if (delta.abs() < 0.0001) return;
      await _insertMove(txn, goodsUuid: goodsUuid, delta: delta, qtyAfter: newQty,
          reason: reason ?? (delta > 0 ? 'توريد' : 'بيع/صرف'), now: now);
      await txn.update(
        'goods_items',
        <String, Object?>{
          'qty': newQty,
          'qty_defined': 1,
          'status': newQty > 0 ? 'available' : 'out',
          'updated_at': now,
        },
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[goodsUuid, ownerUid],
      );
      final after = await _itemById(txn, goodsUuid);
      await service.audit(txn, 'goods_items', 'update_qty', goodsUuid);
      if (after != null) {
        await _rec.record(
          txn,
          entity: entityItems,
          entityKey: goodsUuid,
          type: OpType.update,
          before: item,
          after: after,
        );
      }
    });
  }

  // ---------------- مساعدات ----------------

  Future<Map<String, Object?>?> _itemById(DatabaseExecutor txn, String uuid) async {
    final rows = await txn.query('goods_items',
        where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid], limit: 1);
    return rows.isEmpty ? null : rows.first;
  }

  Future<String> _insertMove(
    DatabaseExecutor txn, {
    required String goodsUuid,
    required double delta,
    required double qtyAfter,
    required String now,
    String? reason,
  }) async {
    final uuid = uuidV4();
    final row = <String, Object?>{
      'uuid': uuid,
      'owner_uid': ownerUid,
      'goods_uuid': goodsUuid,
      'delta': delta,
      'qty_after': qtyAfter,
      'reason': reason,
      'created_at': now,
    };
    await txn.insert('goods_stock_moves', row);
    await _rec.record(
      txn,
      entity: entityMoves,
      entityKey: uuid,
      type: OpType.insert,
      after: row,
    );
    return uuid;
  }
}
