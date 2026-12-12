/// ترحيل قاعدة SQLite الصريحة إلى قاعدة مشفّرة (SQLCipher) — بأمان قابل للتراجع.
///
/// المبدأ: **لا نلمس الملف الأصلي إلا بعد أن تُفتح النسخة المشفّرة وتُطابق
/// بياناتها**. الترتيب:
///   1. فتح المصدر الصريح (قراءة).
///   2. إنشاء ملف مشفّر مؤقت بجواره (`<name>.enc.<ts>.tmp`).
///   3. نسخ المخطط (`sqlite_master`) وكل الصفوف، ثم نسخ `user_version`.
///   4. التحقق: عدد الصفوف في كل جدول، ومجموع كل عمود مالي، و`PRAGMA integrity_check`.
///   5. إغلاق الملفين، ثم إعادة تسمية الأصل إلى `<name>.plain.bak.<ts>`
///      واستبداله بالملف المشفّر — إعادة تسمية ذرّية على نفس القرص.
///   6. أي فشل قبل الخطوة 5 ⇒ يُحذف الملف المؤقت فقط، ويبقى الأصل كما هو.
///
/// محمد: الدالة لا تعرف شيئاً عن الصيغة المشفّرة نفسها؛ تُمرَّر لها دالة الفتح
/// (`open`)، فتُختبر المنطقية في الاختبارات بمُفتِح عادي، ويُستخدم في التطبيق
/// مُفتِح SQLCipher مع مفتاح الجهاز.
library;

import 'dart:io';

import 'package:sqflite/sqflite.dart' show Database;

/// دالة فتح قاعدة: `password == null` تعني صريحة، وإلا مشفّرة.
typedef DbOpen = Future<Database> Function(String path, String? password);

class DbMigrationResult {
  const DbMigrationResult({
    required this.migrated,
    required this.tables,
    required this.rows,
    required this.backupPath,
    this.error,
  });

  final bool migrated;
  final int tables;
  final int rows;
  final String? backupPath;
  final String? error;

  bool get ok => migrated;
}

class DbMigrationException implements Exception {
  final String message;
  const DbMigrationException(this.message);
  @override
  String toString() => message;
}

/// هل الملف قاعدة SQLite صريحة؟ (الملفات المشفّرة لا تحمل الترويسة)
bool looksPlainSqlite(List<int> head) {
  const magic = <int>[0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66, 0x6F, 0x72, 0x6D, 0x61, 0x74, 0x20, 0x33, 0x00];
  if (head.length < magic.length) return false;
  for (var i = 0; i < magic.length; i++) {
    if (head[i] != magic[i]) return false;
  }
  return true;
}

Future<bool> isPlainSqliteFile(String path) async {
  final file = File(path);
  if (!await file.exists() || await file.length() < 16) return false;
  final handle = await file.open();
  try {
    final head = await handle.read(16);
    return looksPlainSqlite(head);
  } finally {
    await handle.close();
  }
}

class DbMigrator {
  const DbMigrator({required this.open});

  final DbOpen open;

  static const List<String> _skipTables = <String>[
    'android_metadata',
    'sqlite_sequence',
  ];

  /// يشفّر `path` في مكانه مع الاحتفاظ بنسخة الاسترداد عند طلب ذلك.
  Future<DbMigrationResult> encryptInPlace(
    String path, {
    required String key,
    bool keepRecoveryCopy = true,
  }) async {
    final source = File(path);
    if (!await source.exists() || await source.length() == 0) {
      // قاعدة جديدة: لا شيء للترحيل؛ من ينشئها سيفتحها مشفّرة مباشرة.
      return const DbMigrationResult(
        migrated: false,
        tables: 0,
        rows: 0,
        backupPath: null,
      );
    }
    if (!await isPlainSqliteFile(path)) {
      // مشفّرة أصلاً (أو تالفة): لا نُعيد الترحيل، والقرار للمُستدعي.
      return const DbMigrationResult(
        migrated: false,
        tables: 0,
        rows: 0,
        backupPath: null,
      );
    }

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tmpPath = '$path.enc.$stamp.tmp';
    final backupPath = '$path.plain.bak.$stamp';

    Database? src;
    Database? dst;
    try {
      src = await open(path, null);
      dst = await open(tmpPath, key);

      final schemaRows = await src.rawQuery(
        'SELECT type, name, sql FROM sqlite_master '
        "WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' "
        'ORDER BY CASE type WHEN \'table\' THEN 0 ELSE 1 END',
      );

      var tables = 0;
      var copiedRows = 0;
      await dst.transaction((txn) async {
        for (final row in schemaRows) {
          final name = row['name'] as String? ?? '';
          if (_skipTables.contains(name)) continue;
          final sql = row['sql'] as String?;
          if (sql == null || sql.isEmpty) continue;
          await txn.execute(sql);
          if ((row['type'] as String?) == 'table') {
            tables++;
          }
        }

        // الصفوف — بعد اكتمال المخطط كي تعمل المفاتيح الأجنبية والقيود.
        for (final row in schemaRows) {
          if ((row['type'] as String?) != 'table') continue;
          final name = row['name'] as String? ?? '';
          if (_skipTables.contains(name)) continue;
          final rows = await src!.query(name);
          for (final r in rows) {
            await txn.insert(name, r);
            copiedRows++;
          }
        }
      });

      // إصدار المخطط كما في الأصل، كي لا يُشغَّل onCreate/onUpgrade خطأً.
      final versionRows = await src.rawQuery('PRAGMA user_version');
      final userVersion = versionRows.isEmpty
          ? 0
          : (versionRows.first.values.first as num?)?.toInt() ?? 0;
      await dst.execute('PRAGMA user_version = $userVersion');

      await _verify(src: src, dst: dst);
      await dst.close();
      dst = null;
      await src.close();
      src = null;

      await _deleteSidecars(tmpPath);
      if (keepRecoveryCopy) {
        await _moveReplace(path, backupPath);
      } else {
        // نسخة الاسترداد غير مطلوبة (مثلاً بعد استرجاع نسخة احتياطية
        // أخذ المسار نسخة أمان قبلها): يُحذف الأصل الصريح فوراً.
        await File(path).delete();
      }
      await _moveReplace(tmpPath, path);
      await _deleteSidecars(path);

      return DbMigrationResult(
        migrated: true,
        tables: tables,
        rows: copiedRows,
        backupPath: keepRecoveryCopy ? backupPath : null,
      );
    } catch (e) {
      try {
        await dst?.close();
      } catch (_) {}
      try {
        await src?.close();
      } catch (_) {}
      await _silentDelete(tmpPath);
      await _deleteSidecars(tmpPath);
      // الأصل لم يُمسّ: ما زال في مكانه كما كان.
      return DbMigrationResult(
        migrated: false,
        tables: 0,
        rows: 0,
        backupPath: null,
        error: '$e',
      );
    }
  }

  /// يطابق كل جدول: عدد الصفوف، ومجموع الأعمدة المالية، وسلامة الملف.
  Future<void> _verify({required Database src, required Database dst}) async {
    final tables = await src.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
    );
    for (final t in tables) {
      final name = t['name'] as String? ?? '';
      if (_skipTables.contains(name)) continue;
      final a = await _count(src, name);
      final b = await _count(dst, name);
      if (a != b) {
        throw DbMigrationException(
          'عدد صفوف «$name» لا يطابق بعد النسخ ($a ≠ $b) — لم يُستبدل شيء',
        );
      }
      final sumA = await _sum(src, name);
      final sumB = await _sum(dst, name);
      if (sumA != null && (sumA - sumB!).abs() > 0.000001) {
        throw DbMigrationException(
          'مجموع المبالغ في «$name» لا يطابق ($sumA ≠ $sumB) — لم يُستبدل شيء',
        );
      }
    }
    final integrity = await dst.rawQuery('PRAGMA integrity_check');
    final ok = integrity.isNotEmpty &&
        integrity.every(
          (r) => (r.values.first?.toString().toLowerCase() ?? '') == 'ok',
        );
    if (!ok) {
      throw const DbMigrationException('فحص سلامة القاعدة المشفّرة لم ينجح');
    }
  }

  Future<int> _count(Database db, String table) async {
    final rows = await db.rawQuery('SELECT COUNT(*) AS n FROM "$table"');
    return (rows.first['n'] as num?)?.toInt() ?? 0;
  }

  /// مجموع الأعمدة المالية إن وُجد عمود `amount`.
  Future<double?> _sum(Database db, String table) async {
    final cols = await db.rawQuery('PRAGMA table_info("$table")');
    final hasAmount = cols.any((c) => c['name'] == 'amount');
    if (!hasAmount) return null;
    final rows = await db.rawQuery('SELECT COALESCE(SUM(amount), 0) AS s FROM "$table"');
    return (rows.first['s'] as num?)?.toDouble() ?? 0;
  }

  static Future<void> _silentDelete(String path) async {
    try {
      final f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  static Future<void> _deleteSidecars(String base) async {
    for (final suffix in <String>['-wal', '-shm', '-journal']) {
      await _silentDelete('$base$suffix');
    }
  }

  static Future<void> _moveReplace(String fromPath, String toPath) async {
    final from = File(fromPath);
    final to = File(toPath);
    if (await to.exists()) await to.delete();
    try {
      await from.rename(toPath);
    } on FileSystemException {
      await from.copy(toPath);
      if (await from.exists()) await from.delete();
    }
  }
}
