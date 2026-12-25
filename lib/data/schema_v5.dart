/// مخطط الإصدار الخامس (v5) — **إضافي محض وقابل للتكرار**.
///
/// يضيف فقط:
///  1. صورة لكل صنف في `goods_categories` (بطاقات الأصناف بالصور).
///  2. حقول لوحة الترقيم: نوع اللوحة (عادية/بلوغو)، الحروف اللاتينية،
///     اللوغو المستعمل، تكلفة المواد، والسماح الصريح بالمخزون السالب.
///  3. جدول اللوغوهات `plate_logos` (مع لوغو افتراضي للسيارات وللدراجات).
///  4. جدول مواد الترقيم `plate_materials` (ربط عملية الترقيم بسلع المخزون).
///
/// القواعد الصارمة:
///  * لا حذف عمود ولا تغيير نوع، ولا مساس بأي جدول مالي.
///  * كل صف قائم يأخذ قيمة افتراضية آمنة ⇒ لا تغيير في أي رصيد أو تقرير قديم.
///  * كل خطوة تتحقق من وجودها قبل التنفيذ ⇒ آمنة عند إعادة التشغيل.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV5 {
  const SchemaV5._();

  static const int version = 5;

  static Future<void> migrate(DatabaseExecutor db) async {
    // الأصناف: صورة اختيارية تُعرض في بطاقة الصنف.
    await _addColumn(db, 'goods_categories', 'image_b64', "TEXT NOT NULL DEFAULT ''");

    // لوحة الترقيم: نوع اللوحة، الحروف اللاتينية، اللوغو، تكلفة المواد.
    await _addColumn(db, 'plate_jobs', 'plate_kind', "TEXT NOT NULL DEFAULT 'normal'");
    await _addColumn(db, 'plate_jobs', 'plate_latin', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'plate_jobs', 'logo_uuid', "TEXT NOT NULL DEFAULT ''");
    await _addColumn(db, 'plate_jobs', 'materials_cost', 'REAL NOT NULL DEFAULT 0');
    await _addColumn(db, 'plate_jobs', 'allow_negative', 'INTEGER NOT NULL DEFAULT 0');

    // لوغوهات الكاج/اللوحة (صور محفوظة داخل القاعدة المشفّرة).
    await db.execute('''
      CREATE TABLE IF NOT EXISTS plate_logos (
        uuid TEXT PRIMARY KEY,
        owner_uid TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL,
        data_b64 TEXT NOT NULL DEFAULT '',
        mime TEXT NOT NULL DEFAULT 'image/png',
        is_default_car INTEGER NOT NULL DEFAULT 0,
        is_default_moto INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS plate_logos_owner_idx ON plate_logos (owner_uid, created_at)',
    );

    // مواد مستهلكة في عملية ترقيم (من مخزون السلع).
    await db.execute('''
      CREATE TABLE IF NOT EXISTS plate_materials (
        uuid TEXT PRIMARY KEY,
        owner_uid TEXT NOT NULL DEFAULT '',
        job_uuid TEXT NOT NULL,
        goods_uuid TEXT NOT NULL,
        name TEXT NOT NULL DEFAULT '',
        qty REAL NOT NULL DEFAULT 0,
        unit_cost REAL NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS plate_materials_job_idx '
      'ON plate_materials (owner_uid, job_uuid)',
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
