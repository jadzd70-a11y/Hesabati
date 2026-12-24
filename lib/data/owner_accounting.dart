/// ربط صفحتي المالك بالمحاسبة — **قراءة وتجميع فقط، بلا احتساب مزدوج**
/// وبلا أي كتابة تلقائية في جداول المحل/البيت/البنك.
///
/// القاعدة المالية القائمة: ربح المحل يُحسب من الكاش (`لاكيس اليوم` + الكاش
/// اليوم + العامل + المصاريف + السلع − لاكيس أمس). ولذلك:
///
///  * **المقبوض من الترقيم** يدخل الصندوق فعلياً ويُحسب مرة واحدة ضمن لاكيس
///    اليوم؛ لا نضيفه إلى الربح هنا.
///  * **ذمم الترقيم** (المتبقي على الزبائن) أصول/مستحقات وليست دخلاً.
///  * **مشتريات السلع** تحويل كاش إلى بضاعة: تُعرض كمشتريات مخزون، وتُقارَن
///    بمشتريات المحل المسجّلة (`shop_goods`) للفترة كي لا تُحسب مرتين ولا
///    يُفقد أي مبلغ. صفحة السلع لا تكتب في `shop_goods` ولا في `shop_days`.
///  * **قيمة المخزون** أصل بالتكلفة، وليست مصروفاً.
///  * **لا تسجيل بيع** في صفحة السلع: المبيعات تُسجَّل في المحل كما هو معتاد.
library;

import 'app_database.dart';
import 'goods_repository.dart';

class OwnerAccountingSnapshot {
  final String from;
  final String to;

  final double plateContractValue;
  final double plateCollected;
  final double plateOutstanding;

  /// مشتريات المخزون في الفترة (كمية × ثمن الشراء التاريخي).
  final double goodsPurchases;

  /// إجمالي مشتريات المحل المسجّلة في نفس الفترة (`shop_goods`).
  final double shopPurchasesRecorded;

  /// عدد عمليات الشراء في الفترة.
  final int purchasesCount;

  final double stockValue;
  final int products;
  final double stockQty;

  const OwnerAccountingSnapshot({
    required this.from,
    required this.to,
    required this.plateContractValue,
    required this.plateCollected,
    required this.plateOutstanding,
    required this.goodsPurchases,
    required this.shopPurchasesRecorded,
    required this.purchasesCount,
    required this.stockValue,
    required this.products,
    required this.stockQty,
  });

  /// ذمم الترقيم فقط (لا ذمم سلع: الصفحة لا تسجّل بيعاً).
  double get totalReceivables => plateOutstanding;

  /// فرق المطابقة: مشتريات مخزون لم تُسجَّل بعد في مشتريات المحل.
  double get purchasesNotInShop {
    final diff = goodsPurchases - shopPurchasesRecorded;
    return diff > 0.005 ? _r2(diff) : 0;
  }

  static const OwnerAccountingSnapshot empty = OwnerAccountingSnapshot(
    from: '',
    to: '',
    plateContractValue: 0,
    plateCollected: 0,
    plateOutstanding: 0,
    goodsPurchases: 0,
    shopPurchasesRecorded: 0,
    purchasesCount: 0,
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

    final outstandingRows = await db.rawQuery(
      'SELECT COALESCE(SUM(remaining), 0) AS s FROM plate_jobs '
      "WHERE owner_uid = ? AND status <> 'paid'",
      <Object?>[ownerUid],
    );
    final plateOutstanding = _num(outstandingRows);

    // ── السلع: مشتريات وتوريد فقط ──────────────────────────────────
    final goods = GoodsRepository(service, ownerUid: ownerUid);
    final purchases = await goods.purchases(from: from, to: to);
    double goodsPurchases = 0;
    for (final p in purchases) {
      goodsPurchases += p.amount;
    }

    // مشتريات المحل المسجّلة في نفس الفترة — للمطابقة فقط (لا تُضاف ولا تُطرح).
    final shopRows = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS s FROM shop_goods WHERE date BETWEEN ? AND ?',
      <Object?>[from, to],
    );
    final shopPurchasesRecorded = _num(shopRows);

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
      goodsPurchases: _r2(goodsPurchases),
      shopPurchasesRecorded: _r2(shopPurchasesRecorded),
      purchasesCount: purchases.length,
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
