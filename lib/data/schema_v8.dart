/// مخطط الإصدار الثامن (v8) — **إضافي محض وقابل للتكرار**.
///
/// يضيف فقط:
///  1. عمود `unit` على `goods_items`: وحدة القياس (قطعة/علبة/متر/كغ…).
///     صفحة الترقيم تعرض الوحدة كما هي في السلع (مصدر بيانات واحد).
///  2. ثلاثة أعمدة على `goods_stock_moves` تربط كل حركة مخزون بالعملية
///     (نوع المرجع، معرّف العملية، رقم/عنوان العملية) — تتبّع كامل بلا تكرار.
///
/// القواعد الصارمة:
///  * لا حذف عمود ولا تغيير نوع، ولا مساس بأي جدول مالي أو تقارير قديمة.
///  * القيمة الافتراضية 'قطعة' ⇒ كل سلعة قائمة تبقى كما هي.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV8 {
  const SchemaV8._();

  static const int version = 8;

  static Future<void> migrate(DatabaseExecutor db) async {
    await _addColumn(db, 'goods_items', 'unit', "TEXT NOT NULL DEFAULT 'قطعة'");
    await _addColumn(db, 'goods_stock_moves', 'ref_type', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'goods_stock_moves', 'ref_uuid', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'goods_stock_moves', 'ref_label', "TEXT NOT NULL DEFAULT ''");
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
