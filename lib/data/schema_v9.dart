/// مخطط الإصدار التاسع (v9) — **إضافي محض وقابل للتكرار**.
///
/// يضيف فقط إلى جدول `goods_items`:
///  1. `section`: القسم المعروض في صفحة السلع — «السلع» أو «الترقيم» أو «الكاج».
///     الأقسام الثلاثة **واجهات عرض لنفس المخزون**، وليست ثلاثة مخازن.
///  2. `plate_quality`: نوع اللوحة المرتبط بالمنتج (طبع قشر فرنسية/ألمانية،
///     صباغة فرنسية/ألمانية…) لربط استمارة الترقيم بالمنتج نفسه عبر UUID.
///
/// القواعد الصارمة:
///  * لا حذف عمود ولا تغيير نوع، ولا مساس بأي جدول مالي أو تقارير قديمة.
///  * التصنيف الافتراضي لأي سلعة قديمة يُستنتج من `plate_role` مرة واحدة،
///    وبعدها القسم يبقى كما يختاره المستخدم.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV9 {
  const SchemaV9._();

  static const int version = 9;

  static Future<void> migrate(DatabaseExecutor db) async {
    await _addColumn(db, 'goods_items', 'section', "TEXT NOT NULL DEFAULT 'goods'");
    await _addColumn(db, 'goods_items', 'plate_quality', "TEXT NOT NULL DEFAULT ''");

    // تصنيف أولي للسلع القائمة حسب نوع استعمالها في الترقيم (مرة واحدة فقط).
    await db.rawUpdate('''
      UPDATE goods_items
         SET section = CASE
               WHEN plate_role = 'plate' OR plate_role = 'extra' THEN 'plates'
               WHEN plate_role IN ('cage_car','cage_moto','cage_logo','logo') THEN 'cages'
               ELSE 'goods'
             END
       WHERE section = 'goods'
    ''');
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
