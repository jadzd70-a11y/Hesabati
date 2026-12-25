/// مخطط الإصدار الرابع (v4) — **إضافي محض وقابل للتكرار**.
///
/// يضيف فقط:
///  1. أعمدة جديدة على `plate_jobs` (نوع المركبة، أرقام/حروف/عمالة اللوحة،
///     الكاج، خدمة التركيب).
///  2. عمود `category_uuid` و`supplier` على `goods_items` (تصنيف هرمي ومورد).
///  3. جدول تصنيفات السلع `goods_categories` (أصل/فرع + ترتيب).
///
/// القواعد الصارمة:
///  * لا حذف عمود ولا تغيير نوع، ولا مساس بأي جدول مالي (`shop_*`, `home_*`,
///    `transfers`, `openings`, `meta`, `audit_log`).
///  * كل صف قائم يأخذ قيمة افتراضية آمنة ⇒ لا تغيير في أي رصيد أو تقرير قديم،
///    ولا فقدان بيانات.
///  * كل خطوة تتحقق من وجودها قبل التنفيذ ⇒ آمنة عند إعادة التشغيل.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV4 {
  const SchemaV4._();

  static const int version = 4;

  static Future<void> migrate(DatabaseExecutor db) async {
    await _addColumn(db, 'plate_jobs', 'vehicle_type', "TEXT NOT NULL DEFAULT 'car'");
    await _addColumn(db, 'plate_jobs', 'plate_digits', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'plate_jobs', 'plate_letters', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'plate_jobs', 'plate_prefecture', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'plate_jobs', 'cage', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'plate_jobs', 'installation', 'INTEGER NOT NULL DEFAULT 0');

    await _addColumn(db, 'goods_items', 'category_uuid', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'goods_items', 'supplier', 'TEXT');

    await db.execute('''
      CREATE TABLE IF NOT EXISTS goods_categories (
        uuid TEXT PRIMARY KEY,
        owner_uid TEXT NOT NULL DEFAULT '',
        parent_uuid TEXT,
        name TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS goods_categories_owner_idx '
      'ON goods_categories (owner_uid, parent_uuid, sort_order)',
    );
  }

  /// إضافة عمود إن لم يكن موجوداً (لا شيء يُحذف أو يُعاد تعريفه).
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
