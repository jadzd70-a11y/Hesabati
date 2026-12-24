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
  });

  bool get isOut => qty <= 0;
  bool get isLow => qty > 0 && qty <= lowStock;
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

/// بيع مسجَّل على منتوج: الكمية، سعر البيع الفعلي، والتكلفة لحظة البيع.
///
/// التفاصيل تُحفظ داخل `goods_stock_moves.reason` بصيغة
/// `بيع|<json>` — لا عمود جديد ولا جدول جديد، فتبقى المزامنة والاسترجاع
/// كما هي، ويبقى أثر البيع تاريخياً لا يتغيّر بتغيّر سعر الشراء الحالي.
class GoodsSale {
  final String moveUuid;
  final String goodsUuid;
  final String date;
  final double qty;
  final double amount;
  final double cost;
  final double received;
  final String? note;

  const GoodsSale({
    required this.moveUuid,
    required this.goodsUuid,
    required this.date,
    required this.qty,
    required this.amount,
    required this.cost,
    required this.received,
    this.note,
  });

  double get profit => amount - cost;
  double get unpaid => amount - received > 0.005 ? amount - received : 0;

  static const String reasonPrefix = 'بيع|';

  static GoodsSale? parse(GoodsStockMove move) {
    final raw = move.reason ?? '';
    if (!raw.startsWith(reasonPrefix)) return null;
    try {
      final map = jsonDecode(raw.substring(reasonPrefix.length)) as Map<String, dynamic>;
      return GoodsSale(
        moveUuid: move.uuid,
        goodsUuid: move.goodsUuid,
        date: (map['date'] as String?)?.isNotEmpty == true
            ? map['date'] as String
            : (move.createdAt.length >= 10 ? move.createdAt.substring(0, 10) : move.createdAt),
        qty: -(move.delta),
        amount: (map['amount'] as num?)?.toDouble() ?? 0,
        cost: (map['cost'] as num?)?.toDouble() ?? 0,
        received: (map['received'] as num?)?.toDouble() ?? 0,
        note: map['note'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

/// نصّ مقروء لحركة مخزون: يخفي الحمولة التقنية للبيع ويُظهر وصفاً عربياً.
String goodsMoveLabel(GoodsStockMove move) {
  final raw = move.reason ?? '';
  if (raw.startsWith(GoodsSale.reasonPrefix)) {
    final sale = GoodsSale.parse(move);
    final q = sale == null ? '' : ' (${sale.qty.toStringAsFixed(sale.qty == sale.qty.roundToDouble() ? 0 : 2)})';
    return 'بيع$q';
  }
  return raw.isEmpty ? (move.delta >= 0 ? 'توريد' : 'صرف') : raw;
}

class GoodsDraft {
  final String name;
  final String category;
  final double purchasePrice;
  final double salePrice;
  final double qty;
  final double lowStock;
  final String? description;
  final String? notes;

  const GoodsDraft({
    required this.name,
    required this.category,
    required this.purchasePrice,
    required this.salePrice,
    required this.qty,
    this.lowStock = 1,
    this.description,
    this.notes,
  });
}

/// صورة مُدخلة (بايتات خام من المعرض) قبل الحفظ.
class GoodsImageInput {
  final List<int> bytes;
  final String mime;
  const GoodsImageInput({required this.bytes, this.mime = 'image/jpeg'});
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
    bool onlyLow = false,
    bool onlyOut = false,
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
    if (onlyOut) {
      where.add('qty <= 0');
    }
    if (onlyLow) {
      where.add('qty > 0 AND qty <= low_stock');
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

  Future<GoodsStats> stats() async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c, COALESCE(SUM(qty),0) AS q, '
      'COALESCE(SUM(qty * purchase_price),0) AS v, '
      'SUM(CASE WHEN qty <= 0 THEN 1 ELSE 0 END) AS out_count, '
      'SUM(CASE WHEN qty > 0 AND qty <= low_stock THEN 1 ELSE 0 END) AS low_count '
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
      where: 'owner_uid = ? AND qty <= low_stock',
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
    return <String, Object?>{
      'uuid': uuid,
      'owner_uid': ownerUid,
      'name': d.name.trim(),
      'category': d.category.trim(),
      'purchase_price': _r2(d.purchasePrice),
      'sale_price': _r2(d.salePrice),
      'qty': qty,
      'low_stock': d.lowStock,
      'description': (d.description == null || d.description!.trim().isEmpty) ? null : d.description!.trim(),
      'notes': (d.notes == null || d.notes!.trim().isEmpty) ? null : d.notes!.trim(),
      'status': qty > 0 ? 'available' : 'out',
      'main_image_uuid': mainImageUuid,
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
      if (draft.qty > 0) {
        await _insertMove(txn, goodsUuid: uuid, delta: draft.qty, qtyAfter: draft.qty,
            reason: 'رصيد افتتاحي', now: now);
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
      row['qty'] = currentQty;
      row['status'] = currentQty > 0 ? 'available' : 'out';

      await txn.update('goods_items', row,
          where: 'uuid = ? AND owner_uid = ?', whereArgs: <Object?>[uuid, ownerUid]);

      if ((draft.qty - currentQty).abs() > 0.0001) {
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
  /// تسجيل بيع: خصم تلقائي من المخزون + حفظ المبلغ والتكلفة والمدفوع.
  ///
  /// * القيمة المحصّلة (`received`) قد تكون أقل من قيمة البيع ⇒ الباقي ذمم.
  /// * التكلفة تُلتقط من سعر الشراء الحالي لحظة البيع (COGS تاريخي ثابت).
  /// * الحركة والمنتوج يُحدَّثان داخل معاملة واحدة مع سجل المزامنة.
  Future<String> recordSale({
    required String goodsUuid,
    required double qty,
    required String date,
    double? unitPrice,
    double? received,
    String? note,
  }) async {
    _requireOwner();
    if (!qty.isFinite || qty <= 0) {
      throw const HesabatiException('الكمية المباعة يجب أن تكون أكبر من صفر');
    }
    final db = await service.database;
    final now = DateTime.now().toIso8601String();
    late String moveUuid;
    await db.transaction((txn) async {
      final item = await _itemById(txn, goodsUuid);
      if (item == null) throw const HesabatiException('المنتوج غير موجود');
      final stock = ((item['qty'] as num?) ?? 0).toDouble();
      if (_r2(qty) > stock + 0.0001) {
        final available = stock == stock.roundToDouble()
            ? stock.toInt().toString()
            : stock.toStringAsFixed(2);
        throw HesabatiException('الكمية المتوفرة $available فقط');
      }
      final price = (unitPrice ?? ((item['sale_price'] as num?) ?? 0).toDouble()).toDouble();
      final unitCost = ((item['purchase_price'] as num?) ?? 0).toDouble();
      if (!price.isFinite || price < 0) {
        throw const HesabatiException('سعر البيع غير صالح');
      }
      final amount = _r2(qty * price);
      final cost = _r2(qty * unitCost);
      final paid = _r2(received ?? amount);
      if (paid < 0) throw const HesabatiException('المقبوض لا يمكن أن يكون سالباً');
      if (paid > amount + 0.005) {
        throw const HesabatiException('المقبوض أكبر من قيمة البيع');
      }
      final payload = jsonEncode(<String, Object?>{
        'amount': amount,
        'cost': cost,
        'received': paid,
        'price': _r2(price),
        'note': note,
        'date': date,
      });
      final after = _r2(stock - qty);
      moveUuid = await _insertMove(
        txn,
        goodsUuid: goodsUuid,
        delta: -_r2(qty),
        qtyAfter: after,
        reason: '${GoodsSale.reasonPrefix}$payload',
        now: now,
      );
      await txn.update(
        'goods_items',
        <String, Object?>{
          'qty': after,
          'status': after > 0 ? 'available' : 'out',
          'updated_at': now,
        },
        where: 'uuid = ? AND owner_uid = ?',
        whereArgs: <Object?>[goodsUuid, ownerUid],
      );
      final itemAfter = await _itemById(txn, goodsUuid);
      await service.audit(txn, 'goods_items', 'sale', goodsUuid);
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

  /// كل المبيعات المسجّلة (اختياريّاً ضمن فترة) — للتقارير وحساب الربح.
  Future<List<GoodsSale>> sales({String? from, String? to}) async {
    _requireOwner();
    final db = await service.database;
    final rows = await db.query(
      'goods_stock_moves',
      where: 'owner_uid = ? AND reason LIKE ?',
      whereArgs: <Object?>[ownerUid, '${GoodsSale.reasonPrefix}%'],
      orderBy: 'created_at DESC',
      limit: 2000,
    );
    final all = rows
        .map(GoodsStockMove.fromRow)
        .map(GoodsSale.parse)
        .whereType<GoodsSale>()
        .toList();
    // تاريخ البيع محفوظ في الحركة نفسها (قد يكون مُدوَّراً ليوم سابق)، لا تاريخ الكتابة.
    if (from == null || to == null) return all;
    return all
        .where((s) => s.date.compareTo(from) >= 0 && s.date.compareTo(to) <= 0)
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
