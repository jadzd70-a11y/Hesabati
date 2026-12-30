/// مخطط الإصدار الرابع عشر (v14) — إضافي محض.
///
/// جدول `lacis_pending_days`: علامة **غير مالية** ليوم عمل تُرك حساب لاكيسه
/// مؤجلاً إلى اليوم التالي. لا يُنشئ صفاً في `shop_days` ولا يمسّ أي رصيد أو
/// سجل تاريخي؛ مجرد تذكير بتاريخ اليوم الأصلي كي يُكمَل لاحقاً مرة واحدة.
///
/// لا يُزامَن ولا يدخل النسخ الاحتياطي المالي: هو حالة واجهة محلية، بينما
/// الحساب نفسه يُحفظ عبر `shop_days` وآليات المزامنة القائمة.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV14 {
  const SchemaV14._();

  static const int version = 14;

  static Future<void> migrate(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS lacis_pending_days (
        date       TEXT PRIMARY KEY,
        note       TEXT,
        created_at TEXT NOT NULL
      )
    ''');
  }
}
