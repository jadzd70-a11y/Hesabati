import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// خطأ منطقي من طبقة البيانات — الرسالة جاهزة للعرض
class HesabatiException implements Exception {
  final String message;
  const HesabatiException(this.message);
  @override
  String toString() => message;
}

/// خدمة قاعدة البيانات المحلية — ملف واحد لكل مستخدم على الجهاز
/// المخطط additive-only: لا نحذف ولا نغيّر أي جدول أو عمود موجود، فقط نضيف ما ينقص.
class DatabaseService {
  final String dbPath;
  Database? _db;
  Future<Database>? _opening;

  DatabaseService(this.dbPath);

  /// جذر قواعد بيانات التطبيق (أندرويد: مجلد databases؛ غيره: مجلد مؤقت)
  static Future<String> appDatabasesDirectory() async {
    try {
      return await getDatabasesPath();
    } catch (_) {
      return _fallbackDir();
    }
  }

  static Future<String> _fallbackDir() async {
    final tmp = Directory.systemTemp;
    final dir = Directory(p.join(tmp.path, 'hesabati_databases'));
    await dir.create(recursive: true);
    return dir.path;
  }

  Future<Database> get database async {
    final existing = _db;
    if (existing != null) return existing;
    return _opening ??= _open();
  }

  Future<Database> _open() async {
    final dir = Directory(p.dirname(dbPath));
    await dir.create(recursive: true);
    final db = await openDatabase(
      dbPath,
      version: 1,
      onConfigure: (db) async {
        await db.rawQuery('PRAGMA foreign_keys = ON');
      },
      onCreate: (db, version) => _ensureSchema(db),
      onOpen: (db) => _ensureSchema(db),
    );
    _db = db;
    return db;
  }

  /// مخطط إضافي فقط — كل جدول يُنشأ إن لم يوجد، ولا يُحذف أو يُعدّل شيء
  Future<void> _ensureSchema(Database db) async {
    const statements = <String>[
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
    for (final sql in statements) {
      await db.execute(sql);
    }
  }

  /// جدول التدقيق — كل عملية مالية تترك أثراً
  Future<void> audit(DatabaseExecutor db, String entity, String action, String? details) async {
    await db.insert('audit_log', {
      'entity': entity,
      'action': action,
      'details': details,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  /// مسح كامل لكل الجداول (يُستخدم قبل الاسترجاع من نسخة احتياطية — بعد أخذ نسخة أمان)
  Future<void> wipeAll() async {
    final db = await database;
    const tables = <String>[
      'shop_days', 'shop_expenses', 'shop_goods',
      'home_income', 'home_expenses', 'home_purchases', 'home_goods',
      'transfers', 'openings', 'meta', 'audit_log',
    ];
    await db.transaction((txn) async {
      for (final t in tables) {
        await txn.delete(t);
      }
    });
  }

  /// استبدال ملف القاعدة بملف آخر (استرجاع SQLite كامل) — يغلق الاتصال أولاً
  Future<void> replaceWithFile(String sourcePath) async {
    await close();
    final dir = Directory(p.dirname(dbPath));
    await dir.create(recursive: true);
    for (final suffix in ['-wal', '-shm', '-journal']) {
      final side = File('$dbPath$suffix');
      if (await side.exists()) await side.delete();
    }
    await File(sourcePath).copy(dbPath);
  }

  Future<void> close() async {
    final db = _db;
    _db = null;
    _opening = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }
}
