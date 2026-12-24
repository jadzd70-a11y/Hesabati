/// ربط صفحتي المالك (الترقيم والسلع) بالمحاسبة — **بلا احتساب مزدوج**.
///
/// المبدأ المالي المعتمد في التطبيق: «الكاش اليوم» و«لاكيس اليوم» هما مصدر
/// الدخل في دفتر المحل (`ProfitCalculator.netProfit`). أي مبلغ مقبوض من
/// الترقيم أو من بيع سلعة يدخل الصندوق فعلياً، فيظهر في لاكيس اليوم عند
/// تسجيله — ولذلك **لا يُضاف مرة ثانية** إلى الربح هنا. هذه الطبقة تقرأ
/// وتُجمِّع فقط (قراءة محضة، لا كتابة، لا تعديل في أي جدول مالي قديم):
///
///  * `plateCollected`   — ما قُبض فعلاً من دفعات الترقيم (دخل كاش).
///  * `plateOutstanding` — المتبقي على الزبائن (ذمم/مستحقات، ليست دخلاً).
///  * `plateContractValue` — مجموع أثمان العمليات (قيمة الأعمال، لا الدخل).
///  * `goodsSales`       — قيمة المبيعات المسجّلة، و`goodsSalesReceived`
///                         المحصّل منها فقط، و`goodsReceivable` الباقي.
///  * `goodsCogs`        — تكلفة البضاعة المباعة (تاريخية، وقت البيع).
///  * `goodsProfit`      — ربح المبيعات = المبيعات − التكلفة.
///  * `goodsPurchases`   — تكلفة توريد المخزون في الفترة (تدفق مخزون لا مصروف).
///  * `stockValue`       — قيمة المخزون الحالية بالتكلفة (أصل، وليس مصروفاً).
library;

import 'app_database.dart';
import 'goods_repository.dart';

/// صورة موحّدة لأرقام الصفحتين ضمن فترة — تُعرض في التقارير وتُختبر.
class OwnerAccountingSnapshot {
  final String from;
  final String to;

  final double plateContractValue;
  final double plateCollected;
  final double plateOutstanding;

  final double goodsSales;
  final double goodsSalesReceived;
  final double goodsCogs;
  final double goodsPurchases;

  final double stockValue;
  final int products;
  final double stockQty;

  const OwnerAccountingSnapshot({
    required this.from,
    required this.to,
    required this.plateContractValue,
    required this.plateCollected,
    required this.plateOutstanding,
    required this.goodsSales,
    required this.goodsSalesReceived,
    required this.goodsCogs,
    required this.goodsPurchases,
    required this.stockValue,
    required this.products,
    required this.stockQty,
  });

  /// ربح المبيعات المحقّق في الفترة (ليس داخلاً في ربح المحل مرتين).
  double get goodsProfit => _r2(goodsSales - goodsCogs);

  /// ذمم المبيعات غير المحصّلة.
  double get goodsReceivable => _r2(goodsSales - goodsSalesReceived);

  /// إجمالي ما دخل الصندوق من الصفحتين في الفترة (للعلم والمطابقة فقط).
  double get cashFromOwnerSections => _r2(plateCollected + goodsSalesReceived);

  /// إجمالي الذمم (ترقيم + سلع) — أصول لا دخل.
  double get totalReceivables => _r2(plateOutstanding + goodsReceivable);

  static const OwnerAccountingSnapshot empty = OwnerAccountingSnapshot(
    from: '',
    to: '',
    plateContractValue: 0,
    plateCollected: 0,
    plateOutstanding: 0,
    goodsSales: 0,
    goodsSalesReceived: 0,
    goodsCogs: 0,
    goodsPurchases: 0,
    stockValue: 0,
    products: 0,
    stockQty: 0,
  );
}

double _r2(double v) => (v * 100).roundToDouble() / 100;

class OwnerAccounting {
  OwnerAccounting(this.service, {this.ownerUid});

  final DatabaseService service;
  final String? ownerUid;

  bool get allowed => ownerUid != null && ownerUid!.isNotEmpty;

  Future<OwnerAccountingSnapshot> snapshot({required String from, required String to}) async {
    if (!allowed) return OwnerAccountingSnapshot.empty;
    final db = await service.database;

    // ── لوحة الترقيم ──────────────────────────────────────────────
    final contractRows = await db.rawQuery(
      'SELECT COALESCE(SUM(total), 0) AS s FROM plate_jobs '
      'WHERE owner_uid = ? AND date BETWEEN ? AND ?',
      <Object?>[ownerUid, from, to],
    );
    final plateContractValue = _num(contractRows);

    final collectedRows = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS s FROM plate_payments '
      'WHERE owner_uid = ? AND date BETWEEN ? AND ?',
      <Object?>[ownerUid, from, to],
    );
    final plateCollected = _num(collectedRows);

    // الذمم = المتبقي الحالي على كل العمليات غير المكتملة (لا يخصّ فترة بعينها).
    final outstandingRows = await db.rawQuery(
      'SELECT COALESCE(SUM(remaining), 0) AS s FROM plate_jobs '
      "WHERE owner_uid = ? AND status <> 'paid'",
      <Object?>[ownerUid],
    );
    final plateOutstanding = _num(outstandingRows);

    // ── السلع ─────────────────────────────────────────────────────
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final sales = await goods.sales(from: from, to: to);
    double goodsSales = 0;
    double goodsReceived = 0;
    double goodsCogs = 0;
    for (final s in sales) {
      goodsSales += s.amount;
      goodsReceived += s.received;
      goodsCogs += s.cost;
    }

    // توريد المخزون: حركات موجبة على المنتجات القائمة (بسعر الشراء الحالي).
    final purchaseRows = await db.rawQuery(
      'SELECT COALESCE(SUM(m.delta * i.purchase_price), 0) AS s '
      'FROM goods_stock_moves m JOIN goods_items i ON i.uuid = m.goods_uuid '
      'WHERE m.owner_uid = ? AND m.delta > 0 AND substr(m.created_at, 1, 10) BETWEEN ? AND ?',
      <Object?>[ownerUid, from, to],
    );
    final goodsPurchases = _num(purchaseRows);

    final stockRows = await db.rawQuery(
      'SELECT COUNT(*) AS c, COALESCE(SUM(qty), 0) AS q, '
      'COALESCE(SUM(qty * purchase_price), 0) AS v FROM goods_items WHERE owner_uid = ?',
      <Object?>[ownerUid],
    );
    final row = stockRows.isEmpty ? const <String, Object?>{} : stockRows.first;

    return OwnerAccountingSnapshot(
      from: from,
      to: to,
      plateContractValue: _r2(plateContractValue),
      plateCollected: _r2(plateCollected),
      plateOutstanding: _r2(plateOutstanding),
      goodsSales: _r2(goodsSales),
      goodsSalesReceived: _r2(goodsReceived),
      goodsCogs: _r2(goodsCogs),
      goodsPurchases: _r2(goodsPurchases),
      stockValue: _r2(((row['v'] as num?) ?? 0).toDouble()),
      products: ((row['c'] as num?) ?? 0).toInt(),
      stockQty: _r2(((row['q'] as num?) ?? 0).toDouble()),
    );
  }

  static double _num(List<Map<String, Object?>> rows) {
    if (rows.isEmpty) return 0;
    return ((rows.first['s'] as num?) ?? 0).toDouble();
  }
}
