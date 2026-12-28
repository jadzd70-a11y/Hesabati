/// مخطط الإصدار الحادي عشر (v11) — **إضافي محض، آمن ومتكرر**.
///
/// يضيف إلى `goods_items` فقط:
///  * `install_price`  : ثمن خدمة التركيب المقترح لهذا المنتج (0 = غير محدد).
///  * `qty_defined`    : 0 = الكمية غير محددة (حقل فارغ)، 1 = كمية حقيقية.
///  * `vehicle_type`   : car / motorcycle لمنتجات الترقيم والكاج.
///  * `cage_type`      : normal / chrome / brand لمنتجات الكاج.
///  * `brand`          : ماركة الكاج (Renault، BMW…) عند النوع «ماركات».
/// ويضيف إلى `plate_jobs`:
///  * `plate_type`     : مفتاح نوع اللوحة (نوع مدمج أو نوع أضافه المستخدم).
///
/// ويُنشئ جدول `plate_types` لأنواع اللوحات القابلة للإضافة والتعديل
/// (الأنواع المدمجة الأربعة تبقى في الكود كقيم افتراضية ولا تُحذف).
///
/// لا حذف، لا تغيير نوع، لا مساس بأي جدول مالي.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV11 {
  const SchemaV11._();

  static const int version = 11;

  static Future<void> migrate(DatabaseExecutor db) async {
    await _addColumn(db, 'goods_items', 'install_price', 'REAL NOT NULL DEFAULT 0');
    await _addColumn(db, 'goods_items', 'qty_defined', 'INTEGER NOT NULL DEFAULT 1');
    await _addColumn(db, 'goods_items', 'vehicle_type', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'goods_items', 'cage_type', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'goods_items', 'brand', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'plate_jobs', 'plate_type', "TEXT NOT NULL DEFAULT ''");

    await db.execute('''
      CREATE TABLE IF NOT EXISTS plate_types (
        uuid       TEXT PRIMARY KEY,
        owner_uid  TEXT NOT NULL,
        key        TEXT NOT NULL,
        name       TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )
    ''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS plate_types_owner_idx ON plate_types (owner_uid)',
    );
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS plate_types_owner_key_idx ON plate_types (owner_uid, key)',
    );

    // استنتاج نوع المركبة/نوع الكاج للمنتجات القائمة من دور الاستعمال فقط.
    await db.rawUpdate('''
      UPDATE goods_items SET vehicle_type = CASE
        WHEN plate_role = 'cage_moto' THEN 'motorcycle'
        ELSE 'car' END
      WHERE vehicle_type = '' AND plate_role IN ('plate','cage_car','cage_moto','cage_logo','logo')
    ''');
  }

  static Future<void> _addColumn(
    DatabaseExecutor db,
    String table,
    String column,
    String definition,
  ) async {
    final info = await db.rawQuery('PRAGMA table_info($table)');
    final exists = info.any((row) => (row['name'] as String?) == column);
    if (exists) return;
    await db.execute('ALTER TABLE $table ADD COLUMN $column $definition');
  }
}
