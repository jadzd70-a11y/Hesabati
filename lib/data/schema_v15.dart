/// مخطط الإصدار الخامس عشر (v15) — إضافي محض، خاص بصفحة المحل فقط.
///
/// * `shop_date_settings`: إعداد تاريخ المحل التشغيلي (تأخير يوم واحد كأقصى).
/// * `shop_stop_days`: أيام توقف المحل اليدوية مع السبب والتوضيح.
///
/// الجدولان **حالة إعدادات محلية غير مالية**: لا يدخلان `sync_ops` ولا
/// `remoteTableFor`، ولا يُنشئان أي صف في `shop_days` أو الحركات المالية.
/// الأحد عطلة أسبوعية محسوبة تلقائياً ولا يحتاج صفاً.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV15 {
  const SchemaV15._();

  static const int version = 15;

  static Future<void> migrate(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS shop_date_settings (
        id          INTEGER PRIMARY KEY CHECK (id = 1),
        offset_days INTEGER NOT NULL DEFAULT 0,
        updated_at  TEXT NOT NULL
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS shop_stop_days (
        date       TEXT PRIMARY KEY,
        reason     TEXT NOT NULL,
        note       TEXT,
        created_at TEXT NOT NULL
      )
    ''');
  }
}
