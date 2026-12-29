/// لوحة ترقيم السيارات المغربية — بيانات مستقلة تماماً عن المحل/البيت/البنك.
///
/// * كل صف مرتبط بهوية المالك (`owner_uid`)، وكل استعلام مقيّد بها.
/// * الثمن الإجمالي والمدفوع والمتبقي غير قابلة للسالب، والمدفوع ≤ الإجمالي.
/// * المدفوع مشتقّ من سجل الأداءات (`plate_payments`) — لا رقم مزدوج المصدر.
/// * كل إضافة/تعديل/حذف يُسجَّل في سجل المزامنة (`_ops`) عبر [OpRecorder]
///   داخل نفس المعاملة، فيصل إلى السحابة ولا يضيع بعد إعادة التثبيت.
library;

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../core/ids.dart';
import '../sync/op_log.dart';
import '../sync/op_recorder.dart';
import 'app_database.dart';
import 'goods_repository.dart';
import 'owner_access.dart';
import 'vehicle_brands.dart';

/// نوع الجودة — اختيار إجباري من أربعة فقط.
enum PlateQuality {
  frenchLayer, // طبع قشر فرنسية
  germanLayer, // طبع قشر ألمانية
  germanPaint, // صباغة ألمانية
  frenchPaint; // صباغة فرنسية

  static PlateQuality? parse(Object? raw) {
    for (final q in PlateQuality.values) {
      if (q.name == raw) return q;
    }
    return null;
  }
}

/// نوع المركبة — يغيّر شكل معاينة اللوحة داخل التطبيق.
enum PlateVehicle {
  car, // سيارة
  motorcycle; // دراجة نارية

  static PlateVehicle parse(Object? raw) {
    for (final v in PlateVehicle.values) {
      if (v.name == raw) return v;
    }
    return PlateVehicle.car;
  }
}

/// الكاج (إطار حماية اللوحة) — القائمة قابلة للتوسيع مستقبلاً.
///
/// يُحفظ في القاعدة بالاسم (`name`) فلا يتأثر بإعادة الترتيب.
enum PlateCage {
  none, // بدون كاج
  carNormal, // كاج عادي للسيارة
  motorcycleNormal, // كاج عادي للدراجة النارية
  logo; // كاج بلوغو (يستعمل اللوغو المختار)

  static PlateCage parse(Object? raw) {
    for (final c in PlateCage.values) {
      if (c.name == raw) return c;
    }
    return PlateCage.none;
  }

  /// الكاجات المعروضة لنوع مركبة معيّن. القائمة قابلة للتوسيع مستقبلاً.
  static List<PlateCage> forVehicle(PlateVehicle vehicle) => <PlateCage>[
        PlateCage.none,
        vehicle == PlateVehicle.car ? PlateCage.carNormal : PlateCage.motorcycleNormal,
        PlateCage.logo,
      ];
}

/// نوع اللوحة: عادية أو بلوغو (تحمل صورة/لوغو).
enum PlateKind {
  normal,
  logo;

  static PlateKind parse(Object? raw) {
    for (final k in PlateKind.values) {
      if (k.name == raw) return k;
    }
    return PlateKind.normal;
  }
}

/// حالة الأداء — مشتقّة من المقارنة بين المدفوع والإجمالي.
enum PlatePayStatus {
  paid,
  deposit,
  unpaid;

  static PlatePayStatus? parse(Object? raw) {
    for (final s in PlatePayStatus.values) {
      if (s.name == raw) return s;
    }
    return null;
  }

  static PlatePayStatus compute({required double total, required double paid}) {
    if (total <= 0) return PlatePayStatus.unpaid;
    if (paid <= 0) return PlatePayStatus.unpaid;
    if (paid >= total - 0.005) return PlatePayStatus.paid;
    return PlatePayStatus.deposit;
  }
}

class PlateJob {
  final String uuid;
  final String date;
  final String customerName;
  final String cin;
  final String plateNo;
  final PlateQuality quality;
  final double total;
  final double paid;
  final double remaining;
  final PlatePayStatus status;
  final String? notes;
  final String createdAt;
  final String updatedAt;

  /// نوع المركبة (سيارة/دراجة) — يحدّد شكل معاينة اللوحة.
  final PlateVehicle vehicle;
  /// أرقام اللوحة (مثال: 12345).
  final String plateDigits;
  /// الحروف العربية في اللوحة (مثال: أ ب ج).
  final String plateLetters;
  /// العمالة/الجهة (مثال: 6 أو فاس).
  final String platePrefecture;
  /// الكاج المحفوظ (none = بدون).
  final PlateCage cage;
  /// هل تتضمّن العملية خدمة التركيب؟
  final bool installation;

  /// نوع اللوحة (عادية/بلوغو) + الحروف اللاتينية المرافقة للحروف العربية.
  final PlateKind plateKind;
  final String plateLatin;

  /// اللوغو المستعمل (لوحة/كاج) — فارغ = بلا لوغو.
  final String logoUuid;

  /// مفتاح نوع اللوحة (نوع مدمج أو نوع أضافه المستخدم) — فارغ في العمليات القديمة.
  final String plateType;

  /// تكلفة المواد المستهلكة من المخزون (لقطة وقت الحفظ).
  final double materialsCost;

  /// هل سُمح صراحةً باستهلاك أكبر من المتوفر؟
  final bool allowNegative;

  /// هاتف الزبون (اختياري).
  final String phone;

  /// ماركة السيارة/الدراجة (اختياري) — تُستعمل لاقتراح اللوغو.
  final String brand;

  /// موديل السيارة/الدراجة (اختياري).
  final String model;

  /// ثمن خدمة التركيب (0 = بلا خدمة).
  final double installationPrice;

  /// عدد اللوحات المحسوب تلقائياً: سيارة = 2، دراجة = 1.
  final int plateCount;

  const PlateJob({
    required this.uuid,
    required this.date,
    required this.customerName,
    required this.cin,
    required this.plateNo,
    required this.quality,
    required this.total,
    required this.paid,
    required this.remaining,
    required this.status,
    this.notes,
    required this.createdAt,
    required this.updatedAt,
    this.vehicle = PlateVehicle.car,
    this.plateDigits = '',
    this.plateLetters = '',
    this.platePrefecture = '',
    this.cage = PlateCage.none,
    this.installation = false,
    this.plateKind = PlateKind.normal,
    this.plateLatin = '',
    this.logoUuid = '',
    this.materialsCost = 0,
    this.allowNegative = false,
    this.phone = '',
    this.brand = '',
    this.model = '',
    this.installationPrice = 0,
    this.plateCount = 1,
    this.plateType = '',
  });

  /// الأرقام المعروضة: الحقل الصريح، وإلا أول مجموعة أرقام من رقم اللوحة.
  String get digitsText {
    if (plateDigits.trim().isNotEmpty) return plateDigits.trim();
    final m = RegExp(r'\d+').firstMatch(plateNo);
    return m?.group(0) ?? plateNo;
  }

  /// العمالة المعروضة: الحقل الصريح، وإلا آخر مجموعة أرقام في رقم اللوحة.
  String get prefectureText {
    if (platePrefecture.trim().isNotEmpty) return platePrefecture.trim();
    final runs = RegExp(r'\d+').allMatches(plateNo).map((m) => m.group(0)!).toList();
    return runs.length > 1 ? runs.last : '';
  }

  String get lettersText => plateLetters.trim();

  factory PlateJob.fromRow(Map<String, Object?> row) {
    final total = ((row['total'] as num?) ?? 0).toDouble();
    final paid = ((row['paid'] as num?) ?? 0).toDouble();
    return PlateJob(
      uuid: row['uuid'] as String? ?? '',
      date: row['date'] as String? ?? '',
      customerName: row['customer_name'] as String? ?? '',
      cin: row['cin'] as String? ?? '',
      plateNo: row['plate_no'] as String? ?? '',
      quality: PlateQuality.parse(row['quality']) ?? PlateQuality.frenchLayer,
      total: total,
      paid: paid,
      remaining: _round2(total - paid),
      status: PlatePayStatus.parse(row['status']) ?? PlatePayStatus.compute(total: total, paid: paid),
      notes: row['notes'] as String?,
      createdAt: row['created_at'] as String? ?? '',
      updatedAt: row['updated_at'] as String? ?? '',
      vehicle: PlateVehicle.parse(row['vehicle_type']),
      plateDigits: row['plate_digits'] as String? ?? '',
      plateLetters: row['plate_letters'] as String? ?? '',
      platePrefecture: row['plate_prefecture'] as String? ?? '',
      cage: PlateCage.parse(row['cage']),
      installation: ((row['installation'] as num?) ?? 0) != 0,
      plateKind: PlateKind.parse(row['plate_kind']),
      plateLatin: row['plate_latin'] as String? ?? '',
      logoUuid: row['logo_uuid'] as String? ?? '',
      materialsCost: ((row['materials_cost'] as num?) ?? 0).toDouble(),
      allowNegative: ((row['allow_negative'] as num?) ?? 0) != 0,
      phone: row['customer_phone'] as String? ?? '',
      brand: row['car_brand'] as String? ?? '',
      model: row['car_model'] as String? ?? '',
      installationPrice: ((row['installation_price'] as num?) ?? 0).toDouble(),
      plateCount: ((row['plate_count'] as num?) ?? 1).toInt(),
      plateType: row['plate_type'] as String? ?? '',
    );
  }
}

class PlatePayment {
  final String uuid;
  final String jobUuid;
  final String date;
  final double amount;
  final String? note;
  final String createdAt;

  const PlatePayment({
    required this.uuid,
    required this.jobUuid,
    required this.date,
    required this.amount,
    this.note,
    required this.createdAt,
  });

  factory PlatePayment.fromRow(Map<String, Object?> row) => PlatePayment(
        uuid: row['uuid'] as String? ?? '',
        jobUuid: row['job_uuid'] as String? ?? '',
        date: row['date'] as String? ?? '',
        amount: ((row['amount'] as num?) ?? 0).toDouble(),
        note: row['note'] as String?,
        createdAt: row['created_at'] as String? ?? '',
      );
}

/// مدخلات العملية (نموذج الإضافة/التعديل).
class PlateJobDraft {
  final String date;
  final String customerName;
  final String cin;

  /// النص المعروض لرقم اللوحة (يُبنى تلقائياً من الأرقام/العمالة إن تُرك فارغاً).
  final String plateNo;
  final PlateQuality quality;
  final double total;
  final double paid;
  final String? notes;

  /// نوع المركبة ومعطيات اللوحة.
  final PlateVehicle vehicle;
  final String plateDigits;
  final String plateLetters;
  final String platePrefecture;
  final PlateCage cage;
  final bool installation;

  final PlateKind plateKind;
  final String plateLatin;
  final String logoUuid;

  /// مواد مستهلكة من مخزون السلع (تُخصم عند الحفظ بفارق آمن).
  final List<PlateMaterialDraft> materials;

  /// السماح الصريح باستهلاك أكبر من المتوفر (مخزون سالب).
  final bool allowNegative;

  /// هاتف الزبون (اختياري).
  final String phone;
  /// ماركة السيارة/الدراجة (اختياري).
  final String brand;
  /// موديل السيارة/الدراجة (اختياري).
  final String model;
  /// ثمن خدمة التركيب (0 = بلا خدمة).
  final double installationPrice;
  /// عدد اللوحات؛ فارغ ⇒ يُحسب تلقائياً (سيارة 2، دراجة 1).
  final int? plateCount;

  /// طريقة الدفعة الأولى (نقدي/تحويل/شيك) — تُحفظ في سجل الأداءات.
  final String paymentMethod;

  /// مفتاح نوع اللوحة المختار (مدمج أو مخصّص) — يُحفظ للتقارير والعرض.
  final String plateType;

  const PlateJobDraft({
    required this.date,
    required this.customerName,
    required this.cin,
    required this.plateNo,
    required this.quality,
    required this.total,
    required this.paid,
    this.notes,
    this.vehicle = PlateVehicle.car,
    this.plateDigits = '',
    this.plateLetters = '',
    this.platePrefecture = '',
    this.cage = PlateCage.none,
    this.installation = false,
    this.plateKind = PlateKind.normal,
    this.plateLatin = '',
    this.logoUuid = '',
    this.materials = const <PlateMaterialDraft>[],
    this.allowNegative = false,
    this.phone = '',
    this.brand = '',
    this.model = '',
    this.installationPrice = 0,
    this.plateCount,
    this.paymentMethod = '',
    this.plateType = '',
  });

  /// عدد اللوحات الفعلي: المحسوب تلقائياً إن لم يُحدَّد.
  int get effectivePlateCount => plateCount ?? PlatesRepository.plateCountFor(vehicle);

  /// رقم اللوحة الموحّد المعروض والمحفوظ: «الأرقام | العمالة» أو الحروف بينهما.
  String get composedPlateNo {
    final d = plateDigits.trim();
    if (d.isEmpty) return plateNo.trim();
    final parts = <String>[d];
    if (plateLetters.trim().isNotEmpty) parts.add(plateLetters.trim());
    if (platePrefecture.trim().isNotEmpty) parts.add(platePrefecture.trim());
    return parts.join(' | ');
  }
}

/// مادة مستهلكة في عملية ترقيم (من مخزون السلع).
class PlateMaterial {
  final String uuid;
  final String jobUuid;
  final String goodsUuid;
  final String name;
  final double qty;
  final double unitCost;
  final String createdAt;

  /// دور المادة: plate / cage / logo / extra.
  final String role;

  const PlateMaterial({
    required this.uuid,
    required this.jobUuid,
    required this.goodsUuid,
    required this.name,
    required this.qty,
    required this.unitCost,
    required this.createdAt,
    this.role = 'extra',
  });

  double get cost => _round2(qty * unitCost);

  factory PlateMaterial.fromRow(Map<String, Object?> row) => PlateMaterial(
        uuid: row['uuid'] as String? ?? '',
        jobUuid: row['job_uuid'] as String? ?? '',
        goodsUuid: row['goods_uuid'] as String? ?? '',
        name: row['name'] as String? ?? '',
        qty: ((row['qty'] as num?) ?? 0).toDouble(),
        unitCost: ((row['unit_cost'] as num?) ?? 0).toDouble(),
        createdAt: row['created_at'] as String? ?? '',
        role: row['role'] as String? ?? 'extra',
      );
}

/// أدوار المواد في عملية الترقيم.
class PlateMaterialRole {
  const PlateMaterialRole._();
  static const String plate = 'plate';
  static const String cage = 'cage';
  static const String logo = 'logo';
  static const String extra = 'extra';

  static String label(String role) => switch (role) {
        PlateMaterialRole.plate => 'لوحة',
        PlateMaterialRole.cage => 'كاج',
        PlateMaterialRole.logo => 'شعار',
        _ => 'إضافية',
      };
}

/// مدخل مادة في النموذج (منتج من المخزون + كمية + دور).
class PlateMaterialDraft {
  final String goodsUuid;
  final double qty;
  final String role;
  const PlateMaterialDraft({
    required this.goodsUuid,
    required this.qty,
    this.role = PlateMaterialRole.extra,
  });

  PlateMaterialDraft copyWith({double? qty, String? role}) => PlateMaterialDraft(
        goodsUuid: goodsUuid,
        qty: qty ?? this.qty,
        role: role ?? this.role,
      );
}

/// لوغو محفوظ (صورة) يُستعمل في اللوحة أو الكاج.
class PlateLogo {
  final String uuid;
  final String name;
  final String dataB64;
  final String mime;
  final bool isDefaultCar;
  final bool isDefaultMoto;
  final String createdAt;

  const PlateLogo({
    required this.uuid,
    required this.name,
    required this.dataB64,
    this.mime = 'image/png',
    this.isDefaultCar = false,
    this.isDefaultMoto = false,
    required this.createdAt,
  });

  factory PlateLogo.fromRow(Map<String, Object?> row) => PlateLogo(
        uuid: row['uuid'] as String? ?? '',
        name: row['name'] as String? ?? '',
        dataB64: row['data_b64'] as String? ?? '',
        mime: row['mime'] as String? ?? 'image/png',
        isDefaultCar: ((row['is_default_car'] as num?) ?? 0) != 0,
        isDefaultMoto: ((row['is_default_moto'] as num?) ?? 0) != 0,
        createdAt: row['created_at'] as String? ?? '',
      );
}

/// اقتراح سعر من تكلفة المواد + هامش.
class PlatePriceQuote {
  final double materialsCost;
  final double labor;
  final double marginPercent;
  const PlatePriceQuote({
    required this.materialsCost,
    required this.labor,
    required this.marginPercent,
  });

  double get subtotal => _round2(materialsCost + labor);
  double get suggested => _round2(subtotal * (1 + marginPercent / 100));
}

class PlateStats {
  final int count;
  final double totalSales;
  final double totalPaid;
  final double totalRemaining;

  const PlateStats({
    required this.count,
    required this.totalSales,
    required this.totalPaid,
    required this.totalRemaining,
  });

  static const PlateStats empty = PlateStats(
    count: 0,
    totalSales: 0,
    totalPaid: 0,
    totalRemaining: 0,
  );
}

double _round2(double v) => (v * 100).roundToDouble() / 100;

/// استهلاك مادة في عملية ترقيم (لعرضه في التقارير وسجل المخزون).
class PlateMaterialUsage {
  final String jobUuid;
  final String jobLabel;
  final String date;
  final String customerName;
  final PlateVehicle vehicle;
  final String brand;
  final String name;
  final double qty;
  final double cost;
  final String role;

  const PlateMaterialUsage({
    required this.jobUuid,
    required this.jobLabel,
    required this.date,
    required this.customerName,
    required this.vehicle,
    required this.brand,
    required this.name,
    required this.qty,
    required this.cost,
    required this.role,
  });
}

/// منتج من مخزون السلع كما تعرضه صفحة الترقيم (اسم/صورة/سعر/وحدة/متوفر/مطلوب).
class PlateStock {
  final String goodsUuid;
  final String name;
  final String category;
  final String role;
  final double purchasePrice;
  final double qty;
  final double required;
  final String imageB64;
  final String unit;

  /// نوع اللوحة المرتبط بهذا المنتج (مفتاح النوع) إن وُجد.
  final String plateQuality;

  /// ثمن خدمة التركيب المقترح من المنتج (0 = غير محدد).
  final double installPrice;

  /// false = كمية غير محددة في المخزون.
  final bool qtyDefined;

  /// نوع الكاج (normal/chrome/brand أو نوع مخصّص) + ماركته + تصميمه.
  final String cageType;
  final String brand;
  final String cageDesign;

  const PlateStock({
    required this.goodsUuid,
    required this.name,
    required this.category,
    required this.role,
    required this.purchasePrice,
    required this.qty,
    required this.required,
    this.imageB64 = '',
    this.unit = 'قطعة',
    this.plateQuality = '',
    this.installPrice = 0,
    this.qtyDefined = true,
    this.cageType = '',
    this.brand = '',
    this.cageDesign = '',
  });

  PlateStock withRequired(double value) => PlateStock(
        goodsUuid: goodsUuid,
        name: name,
        category: category,
        role: role,
        purchasePrice: purchasePrice,
        qty: qty,
        required: value,
        imageB64: imageB64,
        unit: unit,
        plateQuality: plateQuality,
        installPrice: installPrice,
        qtyDefined: qtyDefined,
        cageType: cageType,
        brand: brand,
        cageDesign: cageDesign,
      );

  /// الكمية المتبقية بعد العملية (قد تكون سالبة ⇒ نقص).
  double get after => qty - required;
  bool get insufficient => qtyDefined && after < -0.0001;
  bool get out => qtyDefined && qty <= 0;
  bool get low => qty > 0 && qty <= required;
  double get lineCost => purchasePrice * required;

  PlateMaterialDraft get draft => PlateMaterialDraft(
        goodsUuid: goodsUuid,
        qty: required,
        role: switch (role) {
          GoodsPlateRole.plate => PlateMaterialRole.plate,
          GoodsPlateRole.cageCar ||
          GoodsPlateRole.cageMoto ||
          GoodsPlateRole.cageLogo =>
            PlateMaterialRole.cage,
          GoodsPlateRole.logo => PlateMaterialRole.logo,
          _ => PlateMaterialRole.extra,
        },
      );
}

class PlatesRepository {
  PlatesRepository(this.service, {this.ownerUid, this.recorder});

  final DatabaseService service;

  /// هوية المالك الموثّقة من الخادم. فارغة ⇒ لا وصول إطلاقاً.
  final String? ownerUid;
  final OpRecorder? recorder;

  static const String entityJobs = 'plate_jobs';
  static const String entityPayments = 'plate_payments';
  static const String entityMaterials = 'plate_materials';
  static const String entityLogos = 'plate_logos';
  static const String entityGoodsItems = 'goods_items';
  static const String entityGoodsMoves = 'goods_stock_moves';

  void _requireOwner() {
    if (ownerUid == null || ownerUid!.isEmpty) {
      throw const OwnerDeniedException('لوحة الترقيم خاصّة بمالك التطبيق فقط');
    }
  }

  OpRecorder get _rec => recorder ?? OpRecorder();

  // ---------------- قراءة ----------------

  Future<List<PlateJob>> list({
    String query = '',
    String? from,
    String? to,
    PlatePayStatus? status,
    PlateQuality? quality,
    PlateVehicle? vehicle,
    int limit = 200,
  }) async {
    _requireOwner();
    final db = await service.database;
    final where = <String>['owner_uid = ?'];
    final args = <Object?>[ownerUid];
    final q = query.trim();
    if (q.isNotEmpty) {
      where.add('(customer_name LIKE ? OR cin LIKE ? OR plate_no LIKE ?)');
      args.addAll(<Object?>['%$q%', '%$q%', '%$q%']);
    }
    if (from != null && from.isNotEmpty) {
      where.add('date >= ?');
      args.add(from);
    }
    if (to != null && to.isNotEmpty) {
      where.add('date <= ?');
      args.add(to);
    }
    if (status != null) {
      where.add('status = ?');
      args.add(status.name);
    }
    if (quality != null) {
      where.add('quality = ?');
      args.add(quality.name);
    }
    if (vehicle != null) {
      where.add('vehicle_type = ?');
      args.add(vehicle.name);
    }
    final rows = await db.query(
      'plate_jobs',
      where: where.join(' AND '),
      whereArgs: args,
      orderBy: 'date DESC, created_at DESC',
      limit: limit,
    );
    return rows.map(PlateJob.fromRow).toList(growable: false);
  }

  Future<PlateJob?> get(String uuid) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'plate_jobs',
      where: 'uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[uuid, ownerUid],
      limit: 1,
    );
    return rows.isEmpty ? null : PlateJob.fromRow(rows.first);
  }

  Future<List<PlatePayment>> payments(String jobUuid) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'plate_payments',
      where: 'job_uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[jobUuid, ownerUid],
      orderBy: 'date ASC, created_at ASC',
    );
    return rows.map(PlatePayment.fromRow).toList(growable: false);
  }

  Future<PlateStats> stats({String? from, String? to}) async {
    _requireOwner();
    final db = await service.database;
    final where = <String>['owner_uid = ?'];
    final args = <Object?>[ownerUid];
    if (from != null && from.isNotEmpty) {
      where.add('date >= ?');
      args.add(from);
    }
    if (to != null && to.isNotEmpty) {
      where.add('date <= ?');
      args.add(to);
    }
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c, COALESCE(SUM(total),0) AS t, '
      'COALESCE(SUM(paid),0) AS p, COALESCE(SUM(remaining),0) AS r '
      'FROM plate_jobs WHERE ${where.join(' AND ')}',
      args,
    );
    if (rows.isEmpty) return PlateStats.empty;
    final r = rows.first;
    return PlateStats(
      count: ((r['c'] as num?) ?? 0).toInt(),
      totalSales: _round2(((r['t'] as num?) ?? 0).toDouble()),
      totalPaid: _round2(((r['p'] as num?) ?? 0).toDouble()),
      totalRemaining: _round2(((r['r'] as num?) ?? 0).toDouble()),
    );
  }

  // ---------------- كتابة ----------------

  void _validate(PlateJobDraft d) {
    if (d.customerName.trim().isEmpty) {
      throw const HesabatiException('اسم الزبون مطلوب');
    }
    if (d.plateDigits.trim().isEmpty && d.plateNo.trim().isEmpty) {
      throw const HesabatiException('أرقام اللوحة مطلوبة');
    }
    if (d.date.trim().isEmpty) {
      throw const HesabatiException('تاريخ العملية مطلوب');
    }
    if (!d.total.isFinite || d.total < 0) {
      throw const HesabatiException('الثمن الإجمالي لا يمكن أن يكون سالباً');
    }
    if (!d.paid.isFinite || d.paid < 0) {
      throw const HesabatiException('المبلغ المدفوع لا يمكن أن يكون سالباً');
    }
    if (d.paid > d.total + 0.005) {
      throw const HesabatiException('المبلغ المدفوع لا يمكن أن يتجاوز الثمن الإجمالي');
    }
    if (!d.installationPrice.isFinite || d.installationPrice < 0) {
      throw const HesabatiException('ثمن خدمة التركيب لا يمكن أن يكون سالباً');
    }
  }

  Map<String, Object?> _jobRow({
    required String uuid,
    required PlateJobDraft d,
    required double paid,
    required String now,
    String? createdAt,
  }) {
    final total = _round2(d.total);
    final p = _round2(paid);
    final status = PlatePayStatus.compute(total: total, paid: p);
    return <String, Object?>{
      'uuid': uuid,
      'owner_uid': ownerUid,
      'date': d.date,
      'customer_name': d.customerName.trim(),
      'cin': d.cin.trim(),
      'plate_no': d.composedPlateNo,
      'vehicle_type': d.vehicle.name,
      'plate_digits': d.plateDigits.trim(),
      'plate_letters': d.plateLetters.trim(),
      'plate_prefecture': d.platePrefecture.trim(),
      'cage': d.cage.name,
      'installation': d.installation ? 1 : 0,
      'plate_kind': d.plateKind.name,
      'plate_latin': d.plateLatin.trim(),
      'logo_uuid': d.logoUuid.trim(),
      'allow_negative': d.allowNegative ? 1 : 0,
      'customer_phone': d.phone.trim(),
      'car_brand': d.brand.trim(),
      'car_model': d.model.trim(),
      'installation_price': _round2(d.installationPrice),
      'plate_count': d.effectivePlateCount,
      'quality': d.quality.name,
      'plate_type': d.plateType.trim(),
      'total': total,
      'paid': p,
      'remaining': _round2(total - p),
      'status': status.name,
      'notes': (d.notes == null || d.notes!.trim().isEmpty) ? null : d.notes!.trim(),
      'created_at': createdAt ?? now,
      'updated_at': now,
    };
  }

  /// إضافة عملية جديدة — مع دفعة أولى إن كان المدفوع > 0.
  Future<String> createJob(PlateJobDraft draft) async {
    _requireOwner();
    _validate(draft);
    final db = await service.database;
    final uuid = uuidV4();
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      await txn.insert(
        'plate_jobs',
        _jobRow(uuid: uuid, d: draft, paid: draft.paid, now: now),
      );
      if (draft.paid > 0) {
        await _insertPayment(
          txn,
          jobUuid: uuid,
          date: draft.date,
          amount: _round2(draft.paid),
          note: draft.paymentMethod.trim().isEmpty
              ? 'دفعة أولى'
              : 'دفعة أولى · ${draft.paymentMethod.trim()}',
          now: now,
        );
      }
      // مواد من المخزون: خصم بفارق آمن (لا خصم مزدوج) داخل نفس المعاملة.
      final cost = await _applyMaterials(
        txn,
        jobUuid: uuid,
        next: draft.materials,
        allowNegative: draft.allowNegative,
        jobLabel: draft.composedPlateNo,
        now: now,
      );
      await txn.update(
        'plate_jobs',
        <String, Object?>{'materials_cost': cost},
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[uuid, ownerUid],
      );
      await service.audit(txn, 'plate_jobs', 'create', draft.composedPlateNo);
      final saved = await _jobById(txn, uuid);
      if (saved != null) {
        await _rec.record(
          txn,
          entity: entityJobs,
          entityKey: uuid,
          type: OpType.insert,
          after: saved,
        );
      }
    });
    return uuid;
  }

  /// تعديل عملية — يعيد مطابقة المدفوع مع سجل الأداءات (بلا مبالغ سالبة).
  Future<void> updateJob(String uuid, PlateJobDraft draft) async {
    _requireOwner();
    _validate(draft);
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final existing = await txn.query(
        'plate_jobs',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[uuid, ownerUid],
        limit: 1,
      );
      if (existing.isEmpty) {
        throw const HesabatiException('العملية غير موجودة');
      }
      final before = existing.first;
      await _reconcilePaid(txn, jobUuid: uuid, target: _round2(draft.paid), now: now);
      final paid = await _paidSum(txn, uuid);
      final row = _jobRow(
        uuid: uuid,
        d: draft,
        paid: paid,
        now: now,
        createdAt: before['created_at'] as String?,
      );
      final cost = await _applyMaterials(
        txn,
        jobUuid: uuid,
        next: draft.materials,
        allowNegative: draft.allowNegative,
        jobLabel: draft.composedPlateNo,
        now: now,
      );
      row['materials_cost'] = cost;
      await txn.update('plate_jobs', row,
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      await service.audit(txn, 'plate_jobs', 'update', draft.composedPlateNo);
      await _rec.record(
        txn,
        entity: entityJobs,
        entityKey: uuid,
        type: OpType.update,
        before: before,
        after: row,
      );
    });
  }

  /// حذف العملية مع تأكيد من الواجهة — يحذف أداءاتها في نفس المعاملة.
  Future<void> deleteJob(String uuid) async {
    _requireOwner();
    final db = await service.database;
    await db.transaction((txn) async {
      final existing = await txn.query(
        'plate_jobs',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[uuid, ownerUid],
        limit: 1,
      );
      if (existing.isEmpty) return;
      // إرجاع المواد إلى المخزون قبل الحذف (لا يبقى أي خصم معلّق).
      await _applyMaterials(
        txn,
        jobUuid: uuid,
        next: const <PlateMaterialDraft>[],
        allowNegative: true,
        jobLabel: existing.first['plate_no'] as String? ?? '',
        now: DateTime.now().toIso8601String(),
      );
      final pays = await txn.query(
        'plate_payments',
        where: 'job_uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[uuid, ownerUid],
      );
      for (final p in pays) {
        await txn.delete('plate_payments',
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[p['uuid'], ownerUid]);
        await _rec.record(
          txn,
          entity: entityPayments,
          entityKey: p['uuid'] as String,
          type: OpType.delete,
          before: p,
        );
      }
      await txn.delete('plate_jobs',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      await service.audit(txn, 'plate_jobs', 'delete', existing.first['plate_no'] as String?);
      await _rec.record(
        txn,
        entity: entityJobs,
        entityKey: uuid,
        type: OpType.delete,
        before: existing.first,
      );
    });
  }

  /// إضافة دفعة (سجل الأداءات) — لا تتجاوز الإجمالي.
  Future<void> addPayment({
    required String jobUuid,
    required double amount,
    required String date,
    String? note,
  }) async {
    _requireOwner();
    if (!amount.isFinite || amount <= 0) {
      throw const HesabatiException('المبلغ يجب أن يكون أكبر من صفر');
    }
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final job = await txn.query(
        'plate_jobs',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[jobUuid, ownerUid],
        limit: 1,
      );
      if (job.isEmpty) throw const HesabatiException('العملية غير موجودة');
      final total = ((job.first['total'] as num?) ?? 0).toDouble();
      final paid = await _paidSum(txn, jobUuid);
      if (_round2(paid + amount) > total + 0.005) {
        throw HesabatiException(
          'المبلغ المدفوع سيتجاوز الثمن الإجمالي (المتبقي ${_round2(total - paid).toStringAsFixed(2)} DH)',
        );
      }
      await _insertPayment(txn, jobUuid: jobUuid, date: date, amount: _round2(amount), note: note, now: now);
      await _refreshJobPaid(txn, jobUuid, now);
      final after = await _jobById(txn, jobUuid);
      await service.audit(txn, 'plate_payments', 'create', jobUuid);
      if (after != null) {
        await _rec.record(
          txn,
          entity: entityJobs,
          entityKey: jobUuid,
          type: OpType.update,
          before: job.first,
          after: after,
        );
      }
    });
  }

  /// حذف دفعة — يعيد حساب المدفوع والحالة.
  Future<void> deletePayment(String paymentUuid) async {
    _requireOwner();
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final rows = await txn.query(
        'plate_payments',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[paymentUuid, ownerUid],
        limit: 1,
      );
      if (rows.isEmpty) return;
      final payment = rows.first;
      final jobUuid = payment['job_uuid'] as String;
      final before = await _jobById(txn, jobUuid);
      await txn.delete('plate_payments',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[paymentUuid, ownerUid]);
      await _rec.record(
        txn,
        entity: entityPayments,
        entityKey: paymentUuid,
        type: OpType.delete,
        before: payment,
      );
      await _refreshJobPaid(txn, jobUuid, now);
      final after = await _jobById(txn, jobUuid);
      await service.audit(txn, 'plate_payments', 'delete', jobUuid);
      if (before != null && after != null) {
        await _rec.record(
          txn,
          entity: entityJobs,
          entityKey: jobUuid,
          type: OpType.update,
          before: before,
          after: after,
        );
      }
    });
  }

  // ---------------- مواد من المخزون ----------------

  /// مواد عملية الترقيم (لقطة الاسم والتكلفة وقت الاستهلاك).
  /// المواد المستهلكة في الترقيم خلال فترة (اختياري: نوع مركبة/ماركة).
  Future<List<PlateMaterialUsage>> materialUsage({
    String? from,
    String? to,
    PlateVehicle? vehicle,
    String brand = '',
  }) async {
    _requireOwner();
    final db = await service.database;
    final where = <String>['m.owner_uid = ?'];
    final args = <Object?>[ownerUid];
    if (from != null && from.isNotEmpty) {
      where.add('j.date >= ?');
      args.add(from);
    }
    if (to != null && to.isNotEmpty) {
      where.add('j.date <= ?');
      args.add(to);
    }
    if (vehicle != null) {
      where.add('j.vehicle_type = ?');
      args.add(vehicle.name);
    }
    final rows = await db.rawQuery(
      'SELECT m.job_uuid, m.name, m.qty, m.unit_cost, m.role, j.plate_no, j.date, '
      'j.customer_name, j.vehicle_type, j.car_brand '
      'FROM plate_materials m JOIN plate_jobs j ON j.uuid = m.job_uuid '
      'WHERE ${where.join(' AND ')} ORDER BY j.date DESC, m.created_at ASC',
      args,
    );
    final q = brand.trim().toLowerCase();
    final out = <PlateMaterialUsage>[];
    for (final r in rows) {
      final b = r['car_brand'] as String? ?? '';
      if (q.isNotEmpty && !b.toLowerCase().contains(q)) continue;
      final qty = ((r['qty'] as num?) ?? 0).toDouble();
      final unit = ((r['unit_cost'] as num?) ?? 0).toDouble();
      out.add(PlateMaterialUsage(
        jobUuid: r['job_uuid'] as String? ?? '',
        jobLabel: r['plate_no'] as String? ?? '',
        date: r['date'] as String? ?? '',
        customerName: r['customer_name'] as String? ?? '',
        vehicle: PlateVehicle.parse(r['vehicle_type']),
        brand: b,
        name: r['name'] as String? ?? '',
        qty: qty,
        cost: _round2(qty * unit),
        role: r['role'] as String? ?? 'extra',
      ));
    }
    return out;
  }

  Future<List<PlateMaterial>> materials(String jobUuid) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'plate_materials',
      where: 'job_uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[jobUuid, ownerUid],
      orderBy: 'created_at ASC',
    );
    return rows.map(PlateMaterial.fromRow).toList(growable: false);
  }

  /// تطبيق فروق المواد: خصم الفارق فقط، وإرجاع ما أُزيل، بحيث لا يتكرر الخصم
  /// عند التعديل أو إعادة المزامنة. يعيد تكلفة المواد الإجمالية.
  Future<double> _applyMaterials(
    DatabaseExecutor txn, {
    required String jobUuid,
    required List<PlateMaterialDraft> next,
    required bool allowNegative,
    required String jobLabel,
    required String now,
  }) async {
    final existing = await txn.query(
      'plate_materials',
      where: 'job_uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[jobUuid, ownerUid],
    );
    final old = <String, Map<String, Object?>>{
      for (final row in existing) (row['goods_uuid'] as String? ?? ''): row,
    };
    final nextQty = <String, double>{};
    final nextRole = <String, String>{};
    for (final m in next) {
      if (!m.qty.isFinite || m.qty <= 0) continue;
      final key = m.goodsUuid.trim();
      if (key.isEmpty) continue;
      nextQty[key] = (nextQty[key] ?? 0) + m.qty;
      nextRole.putIfAbsent(key, () => m.role);
    }

    // إرجاع الزائد أو إزالة المادة بالكامل.
    for (final entry in old.entries) {
      final oldQty = ((entry.value['qty'] as num?) ?? 0).toDouble();
      final newQty = nextQty[entry.key] ?? 0;
      if (newQty >= oldQty - 0.0001) continue;
      await _adjustGoods(
        txn,
        goodsUuid: entry.key,
        delta: _round2(oldQty - newQty),
        allowNegative: true,
        reason: 'إرجاع مواد ترقيم: $jobLabel',
        now: now,
        refUuid: jobUuid,
        refLabel: jobLabel,
      );
    }

    // خصم الفارق الإضافي فقط.
    for (final entry in nextQty.entries) {
      final oldQty = ((old[entry.key]?['qty'] as num?) ?? 0).toDouble();
      final add = _round2(entry.value - oldQty);
      if (add <= 0.0001) continue;
      // لا مخزون سالب إطلاقاً: allowNegative مرفوض ولو طلبه المتصل.
      await _adjustGoods(
        txn,
        goodsUuid: entry.key,
        delta: -add,
        allowNegative: false,
        reason: 'استهلاك ترقيم: $jobLabel',
        now: now,
        refUuid: jobUuid,
        refLabel: jobLabel,
      );
    }

    var cost = 0.0;
    for (final entry in nextQty.entries) {
      final item = await _goodsRow(txn, entry.key);
      if (item == null) throw const HesabatiException('المادة المختارة غير موجودة في المخزون');
      final name = item['name'] as String? ?? '';
      final row = old[entry.key];
      // التكلفة التاريخية: للمادة الموجودة سابقاً في العملية يُحتفظ بسعر الشراء
      // المسجّل وقت الاستهلاك، ويُستعمل سعر المخزون الحالي للمواد الجديدة فقط.
      final storedUnit = row == null
          ? null
          : ((row['unit_cost'] as num?) ?? 0).toDouble();
      final unit = storedUnit ?? ((item['purchase_price'] as num?) ?? 0).toDouble();
      cost += entry.value * unit;
      if (row == null) {
        await txn.insert('plate_materials', <String, Object?>{
          'uuid': uuidV4(),
          'owner_uid': ownerUid,
          'job_uuid': jobUuid,
          'goods_uuid': entry.key,
          'name': name,
          'qty': _round2(entry.value),
          'unit_cost': unit,
          'role': nextRole[entry.key] ?? PlateMaterialRole.extra,
          'created_at': now,
        });
      } else {
        await txn.update(
          'plate_materials',
          <String, Object?>{
            'name': name,
            'qty': _round2(entry.value),
            'role': nextRole[entry.key] ?? PlateMaterialRole.extra,
          },
          where: 'uuid = ? AND owner_uid = ?',
          whereArgs: <Object?>[row['uuid'], ownerUid],
        );
      }
    }

    for (final entry in old.entries) {
      if (nextQty.containsKey(entry.key)) continue;
      await txn.delete(
        'plate_materials',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[entry.value['uuid'], ownerUid],
      );
    }

    return _round2(cost);
  }

  /// حركات المخزون المرتبطة بعملية ترقيم (المنتج، الفارق، ما بعد، التاريخ).
  Future<List<Map<String, Object?>>> stockMovesForJob(String jobUuid) async {
    _requireOwner();
    final db = await service.database;
    return db.query(
      'goods_stock_moves',
      where: 'owner_uid = ? AND ref_type = ? AND ref_uuid = ?',
      whereArgs: <Object?>[ownerUid, 'plate_job', jobUuid],
      orderBy: 'created_at ASC',
    );
  }

  Future<Map<String, Object?>?> _goodsRow(DatabaseExecutor txn, String uuid) async {
    final rows = await txn.query(
      'goods_items',
      where: 'uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[uuid, ownerUid],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  /// تعديل كمية سلعة من المخزون مع حركة مخزون مسجّلة (خصم أو إرجاع).
  Future<void> _adjustGoods(
    DatabaseExecutor txn, {
    required String goodsUuid,
    required double delta,
    required bool allowNegative,
    required String reason,
    required String now,
    String refUuid = '',
    String refLabel = '',
  }) async {
    final item = await _goodsRow(txn, goodsUuid);
    if (item == null) throw const HesabatiException('المادة غير موجودة في المخزون');
    final qty = ((item['qty'] as num?) ?? 0).toDouble();
    final after = _round2(qty + delta);
    final name = item['name'] as String? ?? '';
    final defined = ((item['qty_defined'] as num?) ?? 1) != 0;
    if (!defined && delta < 0) {
      throw HesabatiException(
        'الكمية غير محددة للمنتج «$name». حدّد كميته من صفحة السلع أولاً.',
      );
    }
    if (after < -0.0001 && !allowNegative) {
      throw HesabatiException(
        'الكمية المتوفرة من «$name» لا تكفي (المتوفر ${qty.toStringAsFixed(2)}).',
      );
    }
    final clampAfter = after < 0 ? 0.0 : after;
    await txn.update(
      'goods_items',
      <String, Object?>{
        'qty': clampAfter,
        'status': clampAfter > 0 ? 'available' : 'out',
        'updated_at': now,
      },
      where: 'uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[goodsUuid, ownerUid],
    );
    final moveUuid = uuidV4();
    final move = <String, Object?>{
      'uuid': moveUuid,
      'owner_uid': ownerUid,
      'goods_uuid': goodsUuid,
      'delta': delta,
      'qty_after': clampAfter,
      'reason': reason,
      'ref_type': refUuid.isEmpty ? '' : 'plate_job',
      'ref_uuid': refUuid,
      'ref_label': refLabel,
      'created_at': now,
    };
    await txn.insert('goods_stock_moves', move);
    // القيمة المطلقة للكمية ⇒ إعادة التطبيق من السحابة لا تُخصم مرتين.
    final saved = await _goodsRow(txn, goodsUuid);
    await _rec.record(
      txn,
      entity: entityGoodsMoves,
      entityKey: moveUuid,
      type: OpType.insert,
      after: move,
    );
    if (saved != null) {
      await _rec.record(
        txn,
        entity: entityGoodsItems,
        entityKey: goodsUuid,
        type: OpType.update,
        before: item,
        after: saved,
      );
    }
  }

  // ---------------- عدد اللوحات والمواد التلقائية ----------------

  /// عدد اللوحات الافتراضي: السيارة تحتاج لوحتين، الدراجة لوحة واحدة.
  static int plateCountFor(PlateVehicle vehicle) =>
      vehicle == PlateVehicle.car ? 2 : 1;

  /// ماركات السيارات المعروفة (قابلة للبحث، ويُضاف إليها ما يكتبه المستخدم).
  static const List<String> builtinCarBrands = VehicleBrands.cars;

  /// ماركات الدراجات المعروفة.
  static const List<String> builtinMotoBrands = VehicleBrands.motorcycles;

  static List<String> builtinBrands(PlateVehicle vehicle) =>
      vehicle == PlateVehicle.car ? builtinCarBrands : builtinMotoBrands;

  /// كل الماركات: المعروفة + ما أضافه المستخدم لهذا النوع من المركبات.
  Future<List<String>> brands({PlateVehicle? vehicle}) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'plate_brands',
      columns: <String>['name', 'vehicle'],
      where: vehicle == null ? 'owner_uid = ?' : 'owner_uid = ? AND vehicle = ?',
      whereArgs: vehicle == null
          ? <Object?>[ownerUid]
          : <Object?>[ownerUid, vehicle.name],
      orderBy: 'name COLLATE NOCASE ASC',
    );
    final out = <String>[];
    final seen = <String>{};
    // الماركات المعروفة بترتيبها المعتمد (Dacia/Renault أولاً)، ثم المضافة يدوياً.
    for (final name in builtinBrands(vehicle ?? PlateVehicle.car)) {
      if (seen.add(name.toLowerCase())) out.add(name);
    }
    final extra = <String>[];
    for (final row in rows) {
      final name = (row['name'] as String? ?? '').trim();
      if (name.isEmpty) continue;
      if (seen.add(name.toLowerCase())) extra.add(name);
    }
    extra.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    out.addAll(extra);
    return out;
  }

  /// إضافة ماركة جديدة يدوياً (تُحفظ مرة واحدة لكل نوع مركبة).
  Future<String> addBrand(String name, PlateVehicle vehicle) async {
    _requireOwner();
    final clean = name.trim();
    if (clean.isEmpty) {
      throw const HesabatiException('اسم الماركة مطلوب');
    }
    final db = await service.database;
    final existing = await db.query(
      'plate_brands',
      where: 'owner_uid = ? AND vehicle = ? AND name = ? COLLATE NOCASE',
      whereArgs: <Object?>[ownerUid, vehicle.name, clean],
      limit: 1,
    );
    if (existing.isNotEmpty) return existing.first['name'] as String? ?? clean;
    await db.insert('plate_brands', <String, Object?>{
      'uuid': uuidV4(),
      'owner_uid': ownerUid,
      'name': clean,
      'vehicle': vehicle.name,
      'created_at': DateTime.now().toIso8601String(),
    });
    return clean;
  }

  /// استهلاك تلقائي محسوب من المركبة والكاج:
  /// سيارة + كاج ⇒ لوحتان وكاجان، دراجة + كاج ⇒ لوحة وكاج واحد،
  /// بدون كاج ⇒ لا استهلاك كاج. «بلوغو» يضيف لوغو بعدد اللوحات.
  static List<PlateMaterialDraft> autoMaterials({
    required PlateVehicle vehicle,
    required PlateCage cage,
    String plateGoods = '',
    String cageGoods = '',
    String logoGoods = '',
    List<PlateMaterialDraft> extras = const <PlateMaterialDraft>[],
  }) {
    final count = plateCountFor(vehicle).toDouble();
    final out = <PlateMaterialDraft>[];
    if (plateGoods.trim().isNotEmpty) {
      out.add(PlateMaterialDraft(
        goodsUuid: plateGoods,
        qty: count,
        role: PlateMaterialRole.plate,
      ));
    }
    if (cage != PlateCage.none && cageGoods.trim().isNotEmpty) {
      out.add(PlateMaterialDraft(
        goodsUuid: cageGoods,
        qty: count,
        role: PlateMaterialRole.cage,
      ));
    }
    if (cage == PlateCage.logo && logoGoods.trim().isNotEmpty) {
      out.add(PlateMaterialDraft(
        goodsUuid: logoGoods,
        qty: count,
        role: PlateMaterialRole.logo,
      ));
    }
    out.addAll(extras.where((e) => e.qty > 0 && e.goodsUuid.trim().isNotEmpty));
    return out;
  }

  /// المواد التي ستُستهلك **فقط** من المنتجات المختارة صراحةً (UUID).
  ///
  /// إصلاح R62: كان الاختيار السابق يتم بجلب **كل** المنتجات التي تحمل الدور
  /// نفسه (كل منتجات «لوحة» أو كل «كاج»)، فكان اختيار «طبع قشر ألمانية» يخصم
  /// أيضاً «طبع قشر فرنسية» رغم عدم استعماله. الآن كل خصم مرتبط بمعرّف
  /// المنتج المختار وحده، وتُرفض أي مادة لا تطابق دورها/CV المطلوب.
  Future<List<PlateMaterialDraft>> resolveMaterials({
    required PlateVehicle vehicle,
    required PlateCage cage,
    String plateUuid = '',
    String cageUuid = '',
    String logoUuid = '',
    List<PlateMaterialDraft> extras = const <PlateMaterialDraft>[],
  }) async {
    _requireOwner();
    final db = await service.database;
    final count = plateCountFor(vehicle).toDouble();
    final out = <PlateMaterialDraft>[];

    Future<Map<String, Object?>?> row(String uuid) async {
      if (uuid.trim().isEmpty) return null;
      final rows = await db.query(
        'goods_items',
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[uuid.trim(), ownerUid],
        limit: 1,
      );
      return rows.isEmpty ? null : rows.first;
    }

    Future<void> addExact({
      required String uuid,
      required List<String> roles,
      required String label,
      required String role,
    }) async {
      if (uuid.trim().isEmpty) return;
      final item = await row(uuid);
      if (item == null) {
        throw HesabatiException('$label المختارة غير موجودة في السلع');
      }
      final itemRole = item['plate_role'] as String? ?? '';
      if (!roles.contains(itemRole)) {
        throw HesabatiException('«${item['name']}» ليست من نوع $label — تحقّق من إعداد المنتج');
      }
      out.add(PlateMaterialDraft(goodsUuid: uuid.trim(), qty: count, role: role));
    }

    // لوحة واحدة فقط: المنتج المختار (French/German/Paint …) بعدد اللوحات.
    await addExact(
      uuid: plateUuid,
      roles: const <String>[GoodsPlateRole.plate],
      label: 'مادة اللوحة',
      role: PlateMaterialRole.plate,
    );

    // كاج واحد فقط حسب النوع المختار.
    switch (cage) {
      case PlateCage.carNormal:
        await addExact(
          uuid: cageUuid,
          roles: const <String>[GoodsPlateRole.cageCar],
          label: 'كاج السيارة',
          role: PlateMaterialRole.cage,
        );
      case PlateCage.motorcycleNormal:
        await addExact(
          uuid: cageUuid,
          roles: const <String>[GoodsPlateRole.cageMoto],
          label: 'كاج الدراجة',
          role: PlateMaterialRole.cage,
        );
      case PlateCage.logo:
        await addExact(
          uuid: cageUuid,
          roles: const <String>[GoodsPlateRole.cageLogo],
          label: 'كاج بلوغو',
          role: PlateMaterialRole.cage,
        );
        await addExact(
          uuid: logoUuid,
          roles: const <String>[GoodsPlateRole.logo],
          label: 'شعار الماركة',
          role: PlateMaterialRole.logo,
        );
      case PlateCage.none:
        break;
    }

    // مواد التثبيت: فقط ما اختاره المستخدم صراحةً.
    for (final extra in extras) {
      if (extra.goodsUuid.trim().isEmpty || extra.qty <= 0) continue;
      final item = await row(extra.goodsUuid);
      if (item == null) {
        throw const HesabatiException('مادة التثبيت المختارة غير موجودة في السلع');
      }
      out.add(PlateMaterialDraft(
        goodsUuid: extra.goodsUuid.trim(),
        qty: extra.qty,
        role: PlateMaterialRole.extra,
      ));
    }
    return out;
  }

  /// منتجات قسم معيّن (السلع/الترقيم/الكاج) بصورها وأسعارها ووحداتها،
  /// لاختيارها صراحةً في استمارة الترقيم بالمُعرّف نفسه.
  Future<List<PlateStock>> goodsOptions({
    String section = '',
    List<String> roles = const <String>[],
  }) async {
    _requireOwner();
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final items = await goods.list(section: section, limit: 500);
    final out = <PlateStock>[];
    for (final item in items) {
      if (roles.isNotEmpty && !roles.contains(item.plateRole)) continue;
      out.add(PlateStock(
        goodsUuid: item.uuid,
        name: item.name,
        category: item.category,
        role: item.plateRole,
        purchasePrice: item.purchasePrice,
        qty: item.qty,
        required: 0,
        imageB64: await _mainImageB64(goods, item),
        unit: item.unit,
        plateQuality: item.plateQuality,
        installPrice: item.installPrice,
        qtyDefined: item.qtyDefined,
        cageType: item.cageType,
        brand: item.brand,
        cageDesign: item.cageDesign,
      ));
    }
    return out;
  }

  /// أنواع اللوحات المتاحة (مدمجة + ما أضافه المستخدم) — من نفس مخزون السلع.
  Future<List<PlateTypeOption>> plateTypes() async {
    _requireOwner();
    return GoodsRepository(service, ownerUid: ownerUid).plateTypes();
  }

  /// شعار مقترح تلقائياً من منتجات السلع بحسب ماركة الزبون.
  static PlateStock? suggestGoodsLogo({
    required List<PlateStock> options,
    required String brand,
  }) {
    if (options.isEmpty) return null;
    final b = brand.trim().toLowerCase();
    if (b.isNotEmpty) {
      for (final o in options) {
        final n = o.name.toLowerCase();
        if (n.contains(b) || b.contains(n)) return o;
      }
    }
    return options.first;
  }

  Future<String> _mainImageB64(GoodsRepository goods, GoodsItem item) async {
    try {
      final images = await goods.images(item.uuid);
      if (images.isEmpty) return '';
      final main = images.firstWhere(
        (i) => i.uuid == item.mainImageUuid,
        orElse: () => images.firstWhere((i) => i.isMain, orElse: () => images.first),
      );
      return main.dataB64;
    } catch (_) {
      return '';
    }
  }

  /// اللوغو المقترح: لوغو يحمل اسم الماركة، وإلا الافتراضي للمركبة، وإلا الأول.
  static PlateLogo? suggestLogo({
    required List<PlateLogo> logos,
    required PlateVehicle vehicle,
    String brand = '',
  }) {
    if (logos.isEmpty) return null;
    final b = brand.trim().toLowerCase();
    if (b.isNotEmpty) {
      for (final logo in logos) {
        final n = logo.name.trim().toLowerCase();
        if (n.isEmpty) continue;
        if (n.contains(b) || b.contains(n)) return logo;
      }
    }
    for (final logo in logos) {
      if (vehicle == PlateVehicle.car ? logo.isDefaultCar : logo.isDefaultMoto) {
        return logo;
      }
    }
    return logos.first;
  }

/// اقتراح سعر من تكلفة المواد + اليد العاملة + الهامش.
  static PlatePriceQuote quote({
    required double materialsCost,
    double labor = 0,
    double marginPercent = 30,
  }) =>
      PlatePriceQuote(materialsCost: materialsCost, labor: labor, marginPercent: marginPercent);

  // ---------------- لوغوهات اللوحة والكاج ----------------

  Future<List<PlateLogo>> logos() async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'plate_logos',
      where: 'owner_uid = ?',
      whereArgs: <Object?>[ownerUid],
      orderBy: 'created_at ASC',
    );
    return rows.map(PlateLogo.fromRow).toList(growable: false);
  }

  Future<PlateLogo?> logo(String uuid) async {
    _requireOwner();
    if (uuid.trim().isEmpty) return null;
    final db = await service.database;
    final rows = await db.query(
      'plate_logos',
      where: 'uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[uuid, ownerUid],
      limit: 1,
    );
    return rows.isEmpty ? null : PlateLogo.fromRow(rows.first);
  }

  /// اللوغو الافتراضي لنوع مركبة (إن وُجد).
  Future<PlateLogo?> defaultLogo(PlateVehicle vehicle) async {
    _requireOwner();
    final db = await service.database;
    final column = vehicle == PlateVehicle.car ? 'is_default_car' : 'is_default_moto';
    final rows = await db.query(
      'plate_logos',
      where: 'owner_uid = ? AND $column = 1',
      whereArgs: <Object?>[ownerUid],
      limit: 1,
    );
    return rows.isEmpty ? null : PlateLogo.fromRow(rows.first);
  }

  Future<String> addLogo({
    required String name,
    required List<int> bytes,
    String mime = 'image/png',
    bool makeDefault = false,
    PlateVehicle vehicle = PlateVehicle.car,
  }) async {
    _requireOwner();
    final clean = name.trim();
    if (clean.isEmpty) throw const HesabatiException('اسم اللوغو مطلوب');
    if (bytes.isEmpty) throw const HesabatiException('صورة اللوغو فارغة');
    if (bytes.length > 2 * 1024 * 1024) {
      throw const HesabatiException('حجم اللوغو كبير (الحد 2 ميغابايت)');
    }
    final db = await service.database;
    final uuid = uuidV4();
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      if (makeDefault) {
        await txn.update(
          'plate_logos',
          vehicle == PlateVehicle.car
              ? <String, Object?>{'is_default_car': 0}
              : <String, Object?>{'is_default_moto': 0},
          where: 'owner_uid = ?',
          whereArgs: <Object?>[ownerUid],
        );
      }
      final row = <String, Object?>{
        'uuid': uuid,
        'owner_uid': ownerUid,
        'name': clean,
        'data_b64': base64Encode(bytes),
        'mime': mime,
        'is_default_car': makeDefault && vehicle == PlateVehicle.car ? 1 : 0,
        'is_default_moto': makeDefault && vehicle == PlateVehicle.motorcycle ? 1 : 0,
        'created_at': now,
      };
      await txn.insert('plate_logos', row);
      await _rec.record(txn, entity: entityLogos, entityKey: uuid, type: OpType.insert, after: row);
      await service.audit(txn, 'plate_logos', 'create', clean);
    });
    return uuid;
  }

  Future<void> renameLogo(String uuid, String name) async {
    _requireOwner();
    final clean = name.trim();
    if (clean.isEmpty) throw const HesabatiException('اسم اللوغو مطلوب');
    final db = await service.database;
    await db.transaction((txn) async {
      final before = await txn.query('plate_logos',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid], limit: 1);
      if (before.isEmpty) throw const HesabatiException('اللوغو غير موجود');
      await txn.update('plate_logos', <String, Object?>{'name': clean},
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      await _rec.record(txn, entity: entityLogos, entityKey: uuid, type: OpType.update,
          before: before.first, after: <String, Object?>{...before.first, 'name': clean});
    });
  }

  Future<void> deleteLogo(String uuid) async {
    _requireOwner();
    final db = await service.database;
    await db.transaction((txn) async {
      final before = await txn.query('plate_logos',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid], limit: 1);
      if (before.isEmpty) return;
      await txn.delete('plate_logos',
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
      await _rec.record(txn, entity: entityLogos, entityKey: uuid, type: OpType.delete,
          before: before.first);
    });
  }

  /// تعيين لوغو افتراضي (أو إلغاؤه) لنوع مركبة.
  Future<void> setDefaultLogo(
    String uuid,
    PlateVehicle vehicle, {
    bool value = true,
  }) async {
    _requireOwner();
    final db = await service.database;
    final column = vehicle == PlateVehicle.car ? 'is_default_car' : 'is_default_moto';
    await db.transaction((txn) async {
      if (value) {
        await txn.update('plate_logos', <String, Object?>{column: 0},
            where: 'owner_uid = ?', whereArgs: <Object?>[ownerUid]);
      }
      await txn.update('plate_logos', <String, Object?>{column: value ? 1 : 0},
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
    });
  }

  // ---------------- مساعدات داخلية ----------------

  Future<Map<String, Object?>?> _jobById(DatabaseExecutor txn, String uuid) async {
    final rows = await txn.query(
      'plate_jobs',
      where: 'uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[uuid, ownerUid],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first;
  }

  Future<double> _paidSum(DatabaseExecutor txn, String jobUuid) async {
    final rows = await txn.rawQuery(
      'SELECT COALESCE(SUM(amount),0) AS s FROM plate_payments WHERE job_uuid = ? AND owner_uid = ?',
      <Object?>[jobUuid, ownerUid],
    );
    return _round2(rows.isEmpty ? 0 : ((rows.first['s'] as num?) ?? 0).toDouble());
  }

  Future<void> _insertPayment(
    DatabaseExecutor txn, {
    required String jobUuid,
    required String date,
    required double amount,
    required String now,
    String? note,
  }) async {
    final uuid = uuidV4();
    final row = <String, Object?>{
      'uuid': uuid,
      'owner_uid': ownerUid,
      'job_uuid': jobUuid,
      'date': date,
      'amount': amount,
      'note': (note == null || note.trim().isEmpty) ? null : note.trim(),
      'created_at': now,
    };
    await txn.insert('plate_payments', row);
    await _rec.record(
      txn,
      entity: entityPayments,
      entityKey: uuid,
      type: OpType.insert,
      after: row,
    );
  }

  /// يُعيد المدفوع إلى [target] بلا مبالغ سالبة:
  ///  * زيادة ⇒ دفعة تسوية.
  ///  * نقص ⇒ تقليص أحدث الدفعات ثم حذف ما صفر منها.
  Future<void> _reconcilePaid(
    DatabaseExecutor txn, {
    required String jobUuid,
    required double target,
    required String now,
  }) async {
    var current = await _paidSum(txn, jobUuid);
    final diff = _round2(target - current);
    if (diff.abs() < 0.005) return;

    if (diff > 0) {
      await _insertPayment(
        txn,
        jobUuid: jobUuid,
        date: now.substring(0, 10),
        amount: diff,
        note: 'تسوية المدفوع',
        now: now,
      );
      return;
    }

    var toRemove = -diff;
    final pays = await txn.query(
      'plate_payments',
      where: 'job_uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[jobUuid, ownerUid],
      orderBy: 'date DESC, created_at DESC',
    );
    for (final p in pays) {
      if (toRemove <= 0.004) break;
      final amount = ((p['amount'] as num?) ?? 0).toDouble();
      final uuid = p['uuid'] as String;
      if (amount <= toRemove + 0.004) {
        toRemove = _round2(toRemove - amount);
        await txn.delete('plate_payments',
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
        await _rec.record(
          txn,
          entity: entityPayments,
          entityKey: uuid,
          type: OpType.delete,
          before: p,
        );
      } else {
        final updated = Map<String, Object?>.from(p)..['amount'] = _round2(amount - toRemove);
        await txn.update('plate_payments', <String, Object?>{'amount': updated['amount']},
            where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);
        await _rec.record(
          txn,
          entity: entityPayments,
          entityKey: uuid,
          type: OpType.update,
          before: p,
          after: updated,
        );
        toRemove = 0;
      }
    }
    current = await _paidSum(txn, jobUuid);
  }

  Future<void> _refreshJobPaid(DatabaseExecutor txn, String jobUuid, String now) async {
    final job = await _jobById(txn, jobUuid);
    if (job == null) return;
    final total = ((job['total'] as num?) ?? 0).toDouble();
    final paid = await _paidSum(txn, jobUuid);
    final status = PlatePayStatus.compute(total: total, paid: paid);
    await txn.update(
      'plate_jobs',
      <String, Object?>{
        'paid': paid,
        'remaining': _round2(total - paid),
        'status': status.name,
        'updated_at': now,
      },
      where: 'uuid = ? AND owner_uid = ?',
      whereArgs: <Object?>[jobUuid, ownerUid],
    );
  }
}
