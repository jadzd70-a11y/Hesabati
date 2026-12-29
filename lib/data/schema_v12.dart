/// مخطط الإصدار الثاني عشر (v12) — **ترحيل آمن يحافظ على كل البيانات**.
///
/// 1. الكمية الفارغة تُحفظ فعلياً `NULL` (كانت 0 + علم `qty_defined`):
///    إعادة بناء `goods_items` بنفس الأعمدة والبيانات مع جعل `qty` قابلاً لـ NULL،
///    ونقل الصفوف التي `qty_defined = 0` إلى NULL. لا يُحذف أي صف.
/// 2. إضافة عمود `cage_design` (تصميم الكاج).
/// 3. جدول `cage_types` (أنواع الكاج: مدمجة + مضافة، مع تعطيل/تفعيل).
/// 4. جدول `goods_suppliers` (قائمة الموردين لإعادة الاستعمال).
///
/// لا مساس بأي جدول مالي، ولا UUID، ولا صور، ولا سجلات مشتريات.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV12 {
  const SchemaV12._();

  static const int version = 12;

  /// أعمدة `goods_items` بعد كل الترحيلات السابقة (v3…v11) — للحفاظ عليها جميعاً.
  static const List<String> _columns = <String>[
    'uuid',
    'owner_uid',
    'name',
    'category',
    'purchase_price',
    'sale_price',
    'qty',
    'low_stock',
    'description',
    'notes',
    'status',
    'main_image_uuid',
    'created_at',
    'updated_at',
    'category_uuid',
    'supplier',
    'plate_role',
    'unit',
    'section',
    'plate_quality',
    'install_price',
    'qty_defined',
    'vehicle_type',
    'cage_type',
    'brand',
  ];

  static Future<void> migrate(DatabaseExecutor db) async {
    await _makeQtyNullable(db);

    await _addColumn(db, 'goods_items', 'cage_design', "TEXT NOT NULL DEFAULT ''");

    await db.execute('''
      CREATE TABLE IF NOT EXISTS cage_types (
        uuid       TEXT PRIMARY KEY,
        owner_uid  TEXT NOT NULL,
        key        TEXT NOT NULL,
        name       TEXT NOT NULL,
        active     INTEGER NOT NULL DEFAULT 1,
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS cage_types_owner_key_idx ON cage_types (owner_uid, key)',
    );

    await db.execute('''
      CREATE TABLE IF NOT EXISTS goods_suppliers (
        uuid       TEXT PRIMARY KEY,
        owner_uid  TEXT NOT NULL,
        name       TEXT NOT NULL,
        phone      TEXT NOT NULL DEFAULT '',
        note       TEXT NOT NULL DEFAULT '',
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS goods_suppliers_owner_name_idx '
      'ON goods_suppliers (owner_uid, name COLLATE NOCASE)',
    );
  }

  /// إعادة بناء `goods_items` مع `qty` قابلة لـ NULL — تنقل كل الصفوف كما هي.
  static Future<void> _makeQtyNullable(DatabaseExecutor db) async {
    final info = await db.rawQuery('PRAGMA table_info(goods_items)');
    if (info.isEmpty) return;
    final qtyCol = info.firstWhere((c) => c['name'] == 'qty', orElse: () => <String, Object?>{});
    final notNull = ((qtyCol['notnull'] as num?) ?? 0).toInt() == 1;
    if (!notNull || qtyCol.isEmpty) return; // سبق الترحيل أو لا عمود.

    final defs = <String>[];
    for (final col in _columns) {
      final row = info.firstWhere((c) => c['name'] == col, orElse: () => <String, Object?>{});
      if (row.isEmpty) continue;
      defs.add(_columnDef(row));
    }

    await db.execute('''
      CREATE TABLE goods_items_v12 (
        ${defs.join(',\n        ')}
      )
    ''');
    final marks = _columns.map((_) => '?').join(', ');
    // نسخ الصفوف: الكمية غير المحددة تصبح NULL، والباقي كما هو حرفياً.
    final rows = await db.rawQuery(
      'SELECT * FROM goods_items',
    );
    for (final r in rows) {
      final values = <Object?>[];
      for (final col in _columns) {
        if (col == 'qty') {
          final defined = ((r['qty_defined'] as num?) ?? 1) != 0;
          values.add(defined ? r['qty'] : null);
        } else {
          values.add(r[col]);
        }
      }
      await db.rawInsert(
        'INSERT INTO goods_items_v12 (${_columns.join(', ')}) VALUES ($marks)',
        values,
      );
    }
    await db.execute('DROP TABLE goods_items');
    await db.execute('ALTER TABLE goods_items_v12 RENAME TO goods_items');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS goods_items_owner_idx ON goods_items (owner_uid, category)',
    );
  }

  static String _columnDef(Map<String, Object?> row) {
    final name = row['name'] as String;
    final type = (row['type'] as String? ?? '').trim();
    final notNull = ((row['notnull'] as num?) ?? 0).toInt() == 1;
    final def = row['dflt_value'];
    final pk = ((row['pk'] as num?) ?? 0).toInt() == 1;
    final buf = StringBuffer('$name $type');
    if (pk) buf.write(' PRIMARY KEY');
    if (notNull && name != 'qty') buf.write(' NOT NULL');
    if (def != null && def.toString().isNotEmpty) buf.write(' DEFAULT $def');
    return buf.toString();
  }

  static Future<void> _addColumn(
    DatabaseExecutor db,
    String table,
    String column,
    String definition,
  ) async {
    final info = await db.rawQuery('PRAGMA table_info($table)');
    if (info.any((row) => (row['name'] as String?) == column)) return;
    await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
  }
}
