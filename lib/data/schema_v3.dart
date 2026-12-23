/// مخطط الإصدار الثالث (v3) — **إضافي محض** وجداول مستقلة تماماً.
///
/// قواعد صارمة (كما في v2):
/// 1. لا حذف جدول، ولا حذف عمود، ولا تغيير نوع أو قيد، ولا إعادة تسمية.
/// 2. لا كتابة ولا تعديل في أي جدول مالي قائم (`shop_*`, `home_*`, `transfers`,
///    `openings`, `meta`, `audit_log`, `money_shadow`) — هذه الجداول تُنشأ فقط.
/// 3. كل خطوة تتحقق من وجودها أولاً ⇒ تشغيلها مرتين لا يغيّر شيئاً.
/// 4. لا شيء هنا يدخل في أي رصيد أو ربح أو تقرير مالي عادي.
///
/// الجداول الخمسة خاصّة بصفحتين للمالك فقط:
///  * `plate_jobs` / `plate_payments` — لوحة ترقيم السيارات.
///  * `goods_items` / `goods_images` / `goods_stock_moves` — السلع والمخزون.
///
/// كل صف يحمل `owner_uid`: هوية المالك الموثّقة من الخادم. القراءة والكتابة
/// مشروطة بتطابقها مع الهوية الحالية، فلا تظهر بيانات مالك سابق لحساب آخر.
library;

import 'package:sqflite/sqflite.dart';

class SchemaV3 {
  const SchemaV3._();

  static const int version = 3;

  /// جداول المالك — ليست جداول مالية، ولا تدخل في التصفير المالي.
  static const List<String> ownerTables = <String>[
    'plate_jobs',
    'plate_payments',
    'goods_items',
    'goods_images',
    'goods_stock_moves',
  ];

  static Future<void> migrate(DatabaseExecutor db) async {
    await _plateJobs(db);
    await _platePayments(db);
    await _goodsItems(db);
    await _goodsImages(db);
    await _goodsStockMoves(db);
    await _indexes(db);
  }

  static Future<void> _plateJobs(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS plate_jobs (
        uuid TEXT PRIMARY KEY,
        owner_uid TEXT NOT NULL DEFAULT '',
        date TEXT NOT NULL,
        customer_name TEXT NOT NULL,
        cin TEXT NOT NULL DEFAULT '',
        plate_no TEXT NOT NULL,
        quality TEXT NOT NULL,
        total REAL NOT NULL DEFAULT 0,
        paid REAL NOT NULL DEFAULT 0,
        remaining REAL NOT NULL DEFAULT 0,
        status TEXT NOT NULL DEFAULT 'unpaid',
        notes TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )''');
  }

  static Future<void> _platePayments(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS plate_payments (
        uuid TEXT PRIMARY KEY,
        owner_uid TEXT NOT NULL DEFAULT '',
        job_uuid TEXT NOT NULL,
        date TEXT NOT NULL,
        amount REAL NOT NULL DEFAULT 0,
        note TEXT,
        created_at TEXT NOT NULL
      )''');
  }

  static Future<void> _goodsItems(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS goods_items (
        uuid TEXT PRIMARY KEY,
        owner_uid TEXT NOT NULL DEFAULT '',
        name TEXT NOT NULL,
        category TEXT NOT NULL DEFAULT '',
        purchase_price REAL NOT NULL DEFAULT 0,
        sale_price REAL NOT NULL DEFAULT 0,
        qty REAL NOT NULL DEFAULT 0,
        low_stock REAL NOT NULL DEFAULT 1,
        description TEXT,
        notes TEXT,
        status TEXT NOT NULL DEFAULT 'available',
        main_image_uuid TEXT,
        created_at TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )''');
  }

  static Future<void> _goodsImages(DatabaseExecutor db) async {
    // الصور تُحفظ كمحتوى base64 داخل القاعدة (لا في مجلد عام):
    // فتُشفَّر مع القاعدة، وتُزامَن داخل الحمولة المشفّرة، وتعود مع الاسترجاع.
    await db.execute('''
      CREATE TABLE IF NOT EXISTS goods_images (
        uuid TEXT PRIMARY KEY,
        owner_uid TEXT NOT NULL DEFAULT '',
        goods_uuid TEXT NOT NULL,
        data_b64 TEXT NOT NULL,
        mime TEXT NOT NULL DEFAULT 'image/jpeg',
        sort_order INTEGER NOT NULL DEFAULT 0,
        is_main INTEGER NOT NULL DEFAULT 0,
        created_at TEXT NOT NULL
      )''');
  }

  static Future<void> _goodsStockMoves(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS goods_stock_moves (
        uuid TEXT PRIMARY KEY,
        owner_uid TEXT NOT NULL DEFAULT '',
        goods_uuid TEXT NOT NULL,
        delta REAL NOT NULL DEFAULT 0,
        qty_after REAL NOT NULL DEFAULT 0,
        reason TEXT,
        created_at TEXT NOT NULL
      )''');
  }

  static Future<void> _indexes(DatabaseExecutor db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS plate_jobs_owner_date_idx ON plate_jobs (owner_uid, date)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS plate_payments_owner_job_idx ON plate_payments (owner_uid, job_uuid)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS goods_items_owner_idx ON goods_items (owner_uid, category)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS goods_images_owner_goods_idx ON goods_images (owner_uid, goods_uuid)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS goods_moves_owner_goods_idx ON goods_stock_moves (owner_uid, goods_uuid)',
    );
  }
}
