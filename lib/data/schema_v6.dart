/// مخطط الإصدار السادس (v6) — **إضافي محض وقابل للتكرار**.
///
/// يضيف فقط:
///  1. بيانات الزبون/المركبة في عملية الترقيم: الهاتف، ماركة السيارة/الدراجة،
///     الموديل، ثمن خدمة التركيب، وعدد اللوحات المحسوب (سيارة = 2، دراجة = 1).
///  2. دور المادة المستهلكة في `plate_materials` (لوحة/كاج/لوغو/إضافية) حتى
///     يُحسب الاستهلاك تلقائياً حسب المركبة ولا يُخصم كاج عند «بدون كاج».
///  3. جدول الماركات المضافة يدوياً `plate_brands` (القائمة المعروفة مدمجة في
///     الكود، وهذا الجدول لما يضيفه المستخدم فقط).
///
/// القواعد الصارمة:
///  * لا حذف عمود ولا تغيير نوع، ولا مساس بأي جدول مالي (المحل/البيت/البنك).
///  * كل صف قائم يأخذ قيمة افتراضية آمنة ⇒ لا تغيير في أي رصيد أو تقرير قديم.
///  * كل خطوة تتحقق من وجودها قبل التنفيذ ⇒ آمنة عند إعادة التشغيل.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV6 {
  const SchemaV6._();

  static const int version = 6;

  static Future<void> migrate(DatabaseExecutor db) async {
    // عملية الترقيم: بيانات إضافية لا تغيّر أي حساب قائم.
    await _addColumn(db, 'plate_jobs', 'customer_phone', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'plate_jobs', 'car_brand', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'plate_jobs', 'car_model', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'plate_jobs', 'installation_price', 'REAL NOT NULL DEFAULT 0');
    await _addColumn(db, 'plate_jobs', 'plate_count', 'INTEGER NOT NULL DEFAULT 1');

    // مواد الترقيم: دور المادة (plate / cage / logo / extra).
    await _addColumn(db, 'plate_materials', 'role', "TEXT NOT NULL DEFAULT 'extra'");

    // الماركات المضافة يدوياً (القائمة المعروفة مدمجة في الكود).
    await db.execute('''
      CREATE TABLE IF NOT EXISTS plate_brands (
        uuid TEXT PRIMARY KEY,
        owner_uid TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL,
        vehicle TEXT NOT NULL DEFAULT 'car',
        created_at TEXT NOT NULL
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS plate_brands_owner_idx ON plate_brands (owner_uid, vehicle)',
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
