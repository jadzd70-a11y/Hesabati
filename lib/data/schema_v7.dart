/// مخطط الإصدار السابع (v7) — **إضافي محض وقابل للتكرار**.
///
/// يضيف فقط:
///  1. عمود `plate_role` على `goods_items`: نوع استعمال السلعة في الترقيم
///     (مادة لوحة / كاج سيارة / كاج دراجة / لوغو / مادة إضافية / بلا).
///     بهذا تُدار المواد من صفحة «السلع» فقط، وتُستهلك تلقائياً عند تسجيل
///     عملية ترقيم حسب نوع المركبة والكاج — **بلا مخزون ثانٍ ولا سلع مكرّرة**.
///
/// القواعد الصارمة:
///  * لا حذف عمود ولا تغيير نوع، ولا مساس بأي جدول مالي أو تقارير قديمة.
///  * القيمة الافتراضية '' ⇒ كل سلعة قائمة تبقى كما هي ولا تدخل أي حساب.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV7 {
  const SchemaV7._();

  static const int version = 7;

  static Future<void> migrate(DatabaseExecutor db) async {
    await _addColumn(db, 'goods_items', 'plate_role', "TEXT NOT NULL DEFAULT ''");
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
