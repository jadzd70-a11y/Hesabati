import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'app_database.dart';

/// حصيلة الاسترجاع — نوع المصدر ومسار نسخة الأمان التي أُخذت قبل لمس أي شيء
class RestoreResult {
  final String source; // 'json' أو 'sqlite'
  final String safetyBackupPath;
  const RestoreResult({required this.source, required this.safetyBackupPath});
}

/// النسخ الاحتياطي والاسترجاع — SQLite كاملة أو JSON مقروءة
class BackupRepository {
  final DatabaseService _service;
  BackupRepository(this._service);

  static const List<String> _tables = [
    'shop_days',
    'shop_expenses',
    'shop_goods',
    'home_income',
    'home_expenses',
    'home_purchases',
    'home_goods',
    'transfers',
    'openings',
    'meta',
    'audit_log',
  ];

  String get _dbPath => _service.dbPath;

  /// تصدير نسخة JSON مقروءة من كل الجداول
  Future<void> exportJsonTo(String path) async {
    final db = await _service.database;
    final tables = <String, List<Map<String, Object?>>>{};
    for (final table in _tables) {
      tables[table] = await db.query(table);
    }
    final payload = <String, Object?>{
      'app': 'hesabati',
      'version': 1,
      'exportedAt': DateTime.now().toIso8601String(),
      'tables': tables,
    };
    await Directory(p.dirname(path)).create(recursive: true);
    await File(path).writeAsString(const JsonEncoder.withIndent('  ').convert(payload));
  }

  /// تصدير قاعدة SQLite كاملة — نسخة بايت-لبايت
  Future<void> exportDatabaseTo(String path) async {
    final db = await _service.database;
    // ادفع أي تغييرات معلقة في WAL إلى الملف الرئيسي قبل النسخ
    try {
      await db.rawQuery('PRAGMA wal_checkpoint(FULL)');
    } catch (_) {
      // الوضع الافتراضي بلا WAL — لا شيء لدفعه
    }
    final source = File(_dbPath);
    if (!await source.exists()) {
      throw const HesabatiException('قاعدة البيانات غير موجودة بعد');
    }
    await Directory(p.dirname(path)).create(recursive: true);
    await source.copy(path);
  }

  /// استرجاع من ملف — يأخذ نسخة أمان أولاً دائماً
  Future<RestoreResult> restoreFromFile(String path, {required String safetyDir}) async {
    final source = File(path);
    if (!await source.exists()) {
      throw HesabatiException('الملف غير موجود: $path');
    }
    await Directory(safetyDir).create(recursive: true);
    final ts = _stamp(DateTime.now());
    final safetyPath = p.join(safetyDir, 'hesabati_safety_$ts.db');

    // 1) نسخة الأمان — قبل لمس أي شيء
    final dbFile = File(_dbPath);
    if (await dbFile.exists()) {
      await dbFile.copy(safetyPath);
    } else {
      // لا توجد قاعدة بعد — ملف أمان فارغ حتى يبقى المسار صالحاً للاستخدام
      await File(safetyPath).writeAsBytes(const []);
    }

    final ext = p.extension(path).toLowerCase();
    if (ext == '.json') {
      await _restoreJson(path);
      return RestoreResult(source: 'json', safetyBackupPath: safetyPath);
    }

    // 2) ملف SQLite — تحقق من الترويسة ثم استبدل
    final header = await source.openRead(0, 16).first;
    const magic = [0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66, 0x6F, 0x72, 0x6D, 0x61, 0x74, 0x20, 0x33, 0x00];
    if (header.length < 16 || !_bytesEqual(header, magic)) {
      throw const HesabatiException('هذا الملف ليس قاعدة SQLite صالحة');
    }
    await _service.replaceWithFile(path);
    final db = await _service.database;
    await _service.audit(db, 'meta', 'restore', 'sqlite from ${p.basename(path)}');
    return RestoreResult(source: 'sqlite', safetyBackupPath: safetyPath);
  }

  Future<void> _restoreJson(String path) async {
    final raw = await File(path).readAsString();
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      throw const HesabatiException('ملف JSON غير صالح');
    }
    if (decoded is! Map<String, Object?> || decoded['tables'] is! Map) {
      throw const HesabatiException('بنية النسخة الاحتياطية غير مفهومة');
    }
    final tables = (decoded['tables'] as Map).cast<String, Object?>();

    final db = await _service.database;
    await db.transaction((txn) async {
      for (final table in _tables) {
        await txn.delete(table);
        final rows = tables[table];
        if (rows is! List) continue;
        for (final row in rows) {
          if (row is! Map) continue;
          final clean = <String, Object?>{};
          row.forEach((key, value) {
            clean[key.toString()] = value;
          });
          if (clean.isNotEmpty) {
            await txn.insert(table, clean);
          }
        }
      }
      await _service.audit(txn, 'meta', 'restore', 'json restore');
    });
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String _stamp(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}${two(d.month)}${two(d.day)}_${two(d.hour)}${two(d.minute)}${two(d.second)}';
  }
}
