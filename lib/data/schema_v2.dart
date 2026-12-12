/// مخطط الإصدار الثاني (v2) — **إضافي محض**.
///
/// قواعد صارمة تحكم هذا الملف:
/// 1. لا حذف جدول، ولا حذف عمود، ولا تغيير نوع أو قيد، ولا إعادة تسمية.
/// 2. لا تعديل لأي قيمة مالية قائمة، ولا أي كتابة داخل جداول الدفتر المالي.
/// 3. كل خطوة تتحقق من وجودها أولاً ⇒ تشغيلها مرتين لا يغيّر شيئاً.
/// 4. لا شيء هنا يدخل في حساب رصيد أو تقرير: `money_shadow` جدول ظلّي للمعاينة فقط.
library;

import 'package:sqflite/sqflite.dart';

import '../core/ids.dart';

/// خطوة ترقية واحدة — تُنفَّذ داخل معاملة المستدعي.
typedef SchemaStep = Future<void> Function(DatabaseExecutor db);

class SchemaV2 {
  const SchemaV2._();

  static const int version = 2;

  /// جداول مساعدة للمزامنة والتاريخ — ليست جداول مالية، ولا تُصدَّر كبيانات مالية.
  static const List<String> syncTables = <String>[
    '_ops',
    '_history',
    '_sync_state',
    'money_shadow',
  ];

  /// الجداول الثمانية ذات المفتاح التلقائي والتي تحتاج معرّفاً ثابتاً عبر الأجهزة.
  /// الجداول ذات المفتاح الطبيعي (`shop_days`, `openings`, `meta`) لا تحتاجه.
  static const List<String> uuidTables = <String>[
    'shop_expenses',
    'shop_goods',
    'home_income',
    'home_expenses',
    'home_purchases',
    'home_goods',
    'transfers',
    'audit_log',
  ];

  /// الخطوات بالترتيب. تُعرَّض كقائمة كي يستطيع اختبار التراجع تنفيذ جزء منها
  /// ثم إفشال المعاملة، وإثبات أن كل شيء رجع كما كان.
  /// [backfillUuids] يتحكم في **كتابة البيانات**: تعبئة `uuid` للصفوف القديمة.
  /// التعبئة تحدث عند تغيير الإصدار فقط (ترقية حقيقية)، لا عند كل فتح، لأن
  /// الكتابة عند كل فتح تُفسد ثبات التصدير/الاسترجاع (صف مُستورد بـuuid فارغ
  /// كان سيُعاد توليده فيختلف الملف عن أصله). الصفوف الجديدة تأخذ معرّفها من
  /// طبقة العمليات في مرحلة المزامنة.
  static List<SchemaStep> steps({bool backfillUuids = true}) {
    final list = <SchemaStep>[
      _createOps,
      _createHistory,
      _createSyncState,
      _createMoneyShadow,
      _createOpsIndexes,
    ];
    for (final table in uuidTables) {
      list.add((db) => _ensureUuid(db, table, backfill: backfillUuids));
    }
    return list;
  }

  /// تنفيذ كل الخطوات على المنفّذ المعطى (قاعدة أو معاملة).
  /// لا تفتح معاملة بنفسها: المتصل (sqflite عند تغيير الإصدار) هو من يفتحها،
  /// وبذلك يكون التراجع عند أي فشل مضموناً من SQLite نفسه.
  static Future<void> migrate(DatabaseExecutor db, {bool backfillUuids = true}) async {
    for (final step in steps(backfillUuids: backfillUuids)) {
      await step(db);
    }
  }

  static Future<void> _createOps(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS _ops (
        op_id TEXT PRIMARY KEY,
        device_id TEXT NOT NULL,
        hlc TEXT NOT NULL,
        entity TEXT NOT NULL,
        entity_key TEXT NOT NULL,
        op_type TEXT NOT NULL,
        op_group TEXT,
        payload TEXT,
        ciphertext BLOB,
        key_version INTEGER,
        base_version INTEGER,
        state TEXT NOT NULL DEFAULT 'pending',
        attempts INTEGER NOT NULL DEFAULT 0,
        last_error TEXT,
        created_at TEXT NOT NULL,
        uploaded_at TEXT,
        acked_at TEXT
      )''');
  }

  static Future<void> _createHistory(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS _history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        op_id TEXT,
        entity TEXT NOT NULL,
        entity_key TEXT NOT NULL,
        change TEXT NOT NULL,
        before_json TEXT,
        after_json TEXT,
        hlc TEXT,
        device_id TEXT,
        created_at TEXT NOT NULL
      )''');
  }

  static Future<void> _createSyncState(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS _sync_state (
        key TEXT PRIMARY KEY,
        value TEXT,
        updated_at TEXT NOT NULL
      )''');
  }

  static Future<void> _createMoneyShadow(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS money_shadow (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        entity TEXT NOT NULL,
        entity_key TEXT NOT NULL,
        amount_raw REAL,
        amount_cents INTEGER,
        amount_kind TEXT NOT NULL,
        op_id TEXT,
        computed_at TEXT NOT NULL
      )''');
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_money_shadow_entity '
      'ON money_shadow(entity, entity_key)',
    );
  }

  static Future<void> _createOpsIndexes(DatabaseExecutor db) async {
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ops_state_hlc ON _ops(state, hlc)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ops_entity ON _ops(entity, entity_key)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_ops_group ON _ops(op_group)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_history_entity ON _history(entity, entity_key, id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS idx_history_hlc ON _history(hlc)',
    );
  }

  /// يضمن عمود `uuid` وفهرساً فريداً عليه، ويعبّئ الصفوف القديمة.
  /// التعبئة مُقيَّدة بـ`uuid IS NULL` ⇒ إعادة التشغيل لا تغيّر معرّفاً موجوداً.
  static Future<void> _ensureUuid(
    DatabaseExecutor db,
    String table, {
    required bool backfill,
  }) async {
    final info = await db.rawQuery('PRAGMA table_info($table)');
    if (info.isEmpty) {
      // الجدول غير موجود (قاعدة شاذة) — نتركه لمسار `_ensureSchema` بدل الفشل هنا.
      return;
    }
    final hasUuid = info.any((row) => row['name'] == 'uuid');
    if (!hasUuid) {
      await db.execute('ALTER TABLE $table ADD COLUMN uuid TEXT');
    }
    await db.execute(
      'CREATE UNIQUE INDEX IF NOT EXISTS idx_${table}_uuid '
      'ON $table(uuid) WHERE uuid IS NOT NULL',
    );

    if (!backfill) return;

    final pending = await db.query(
      table,
      columns: const <String>['id'],
      where: 'uuid IS NULL',
      orderBy: 'id ASC',
    );
    for (final row in pending) {
      await db.update(
        table,
        <String, Object?>{'uuid': uuidV4()},
        where: 'id = ?',
        whereArgs: <Object?>[row['id']],
      );
    }
  }
}
