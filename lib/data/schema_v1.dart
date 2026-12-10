/// مخطط الإصدار الأول (v1) — **نصّ مجمّد** لما أُنشئت به كل قواعد المستخدمين الحالية.
///
/// لا تُعدّل هذه القائمة أبداً: اختبارات الترقية تبني بها قاعدة "قديمة" حقيقية،
/// وأي تعديل عليها يجعل الاختبار يختبر شيئاً غير موجود عند المستخدم.
/// كل تغيير في المخطط يذهب إلى `schema_v2.dart` كإضافة محضة.
library;

const List<String> schemaV1Statements = <String>[
  '''CREATE TABLE IF NOT EXISTS shop_days (
      date TEXT PRIMARY KEY,
      lacis REAL NOT NULL DEFAULT 0,
      worker REAL NOT NULL DEFAULT 0,
      daily_profit REAL NOT NULL DEFAULT 0,
      created_at TEXT,
      updated_at TEXT
  )''',
  '''CREATE TABLE IF NOT EXISTS shop_expenses (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      date TEXT NOT NULL,
      amount REAL NOT NULL,
      note TEXT,
      created_at TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS shop_goods (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      date TEXT NOT NULL,
      amount REAL NOT NULL,
      note TEXT,
      created_at TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS home_income (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      date TEXT NOT NULL,
      amount REAL NOT NULL,
      note TEXT,
      created_at TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS home_expenses (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      date TEXT NOT NULL,
      amount REAL NOT NULL,
      note TEXT,
      created_at TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS home_purchases (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      date TEXT NOT NULL,
      amount REAL NOT NULL,
      note TEXT,
      created_at TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS home_goods (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      date TEXT NOT NULL,
      amount REAL NOT NULL,
      note TEXT,
      created_at TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS transfers (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      kind TEXT NOT NULL,
      date TEXT NOT NULL,
      amount REAL NOT NULL,
      note TEXT,
      created_at TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS openings (
      box TEXT PRIMARY KEY,
      amount REAL NOT NULL DEFAULT 0
  )''',
  '''CREATE TABLE IF NOT EXISTS audit_log (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      entity TEXT NOT NULL,
      action TEXT NOT NULL,
      details TEXT,
      created_at TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS meta (
      key TEXT PRIMARY KEY,
      value TEXT
  )''',
  'CREATE INDEX IF NOT EXISTS idx_shop_expenses_date ON shop_expenses(date)',
  'CREATE INDEX IF NOT EXISTS idx_shop_goods_date ON shop_goods(date)',
  'CREATE INDEX IF NOT EXISTS idx_home_income_date ON home_income(date)',
  'CREATE INDEX IF NOT EXISTS idx_home_expenses_date ON home_expenses(date)',
  'CREATE INDEX IF NOT EXISTS idx_home_purchases_date ON home_purchases(date)',
  'CREATE INDEX IF NOT EXISTS idx_home_goods_date ON home_goods(date)',
  'CREATE INDEX IF NOT EXISTS idx_transfers_kind_date ON transfers(kind, date)',
  'CREATE INDEX IF NOT EXISTS idx_transfers_date ON transfers(date)',
];
