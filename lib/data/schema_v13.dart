/// مخطط الإصدار الثالث عشر (v13) — **إضافي محض، آمن ومتكرر**.
///
/// يضيف إلى `shop_days`:
///  * `closed_at`  : لحظة إغلاق يوم العمل (NULL = لم يُغلق بعد). يمنع إغلاق نفس
///    اليوم مرتين، ويُبقي تواريخ الأيام كما هي (لا يُنشأ يوم جديد للإغلاق).
///  * `cash_count` : تفاصيل عدّ النقود لكل فئة (JSON: {فئة: عدد}) لحفظها في
///    ملخص اليوم وعرضها لاحقاً. ليست دخلاً جديداً ولا تدخل في أي رصيد.
///
/// الأيام المسجّلة قبل الترقية تُوسم مغلقة كما هي (بلا تغيير أي مبلغ) حتى لا
/// يُطلب إغلاق تاريخ قديم ولا تتغيّر أي أرصدة تاريخية.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV13 {
  const SchemaV13._();

  static const int version = 13;

  static Future<void> migrate(DatabaseExecutor db) async {
    final hadClosedAt = await _hasColumn(db, 'shop_days', 'closed_at');
    await _addColumn(db, 'shop_days', 'closed_at', 'TEXT');
    await _addColumn(db, 'shop_days', 'cash_count', 'TEXT');

    if (!hadClosedAt) {
      // وسم الأيام التاريخية كمغلقة دون أي مساس بالمبالغ أو التواريخ.
      await db.rawUpdate(
        "UPDATE shop_days SET closed_at = COALESCE(updated_at, created_at, date) "
        "WHERE closed_at IS NULL",
      );
    }
  }

  static Future<bool> _hasColumn(
      DatabaseExecutor db, String table, String column) async {
    final rows = await db.rawQuery('PRAGMA table_info($table)');
    return rows.any((r) => r['name'] == column);
  }

  static Future<void> _addColumn(
      DatabaseExecutor db, String table, String column, String type) async {
    if (await _hasColumn(db, table, column)) return;
    await db.execute('ALTER TABLE $table ADD COLUMN $column $type');
  }
}
