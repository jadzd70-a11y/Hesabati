import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import 'app_database.dart';
import 'backup_crypto.dart';

/// حصيلة الاسترجاع — نوع المصدر ومسار نسخة الأمان الحقيقية القابلة للاسترجاع
class RestoreResult {
  final String source; // 'json' أو 'sqlite'
  final String safetyBackupPath;
  const RestoreResult({required this.source, required this.safetyBackupPath});
}

/// النسخ الاحتياطي والاسترجاع الآمن — SQLite كاملة (مع WAL) أو JSON مقروءة ومتوافقة عكسياً
class BackupRepository {
  final DatabaseService _service;
  BackupRepository(this._service);

  static const List<String> _tables = DatabaseService.ledgerTables;

  String get _dbPath => _service.dbPath;

  /// المجلد الدائم لحفظ نسخ الأمان داخل مساحة قواعد بيانات التطبيق (وليس الكاش المؤقت)
  String defaultSafetyDirectory() => p.join(p.dirname(_dbPath), 'safety_backups');

  /// عرض جميع نسخ الأمان المحفوظة الصالحة مرتبة من الأحدث للأقدم (دون حذف أي نسخة قديمة)
  Future<List<File>> listSafetyBackups({String? safetyDir}) async {
    final dir = Directory(safetyDir ?? defaultSafetyDirectory());
    if (!await dir.exists()) return const <File>[];
    final files = <File>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File) {
        final name = p.basename(entity.path);
        final isSafety = name.startsWith('hesabati_safety_') &&
            (name.endsWith('.db') || name.endsWith('.db.enc'));
        if (isSafety) {
          final len = await entity.length();
          if (len >= 100) {
            files.add(entity);
          }
        }
      }
    }
    files.sort((a, b) => p.basename(b.path).compareTo(p.basename(a.path)));
    return files;
  }

  /// إنشاء نسخة أمان SQLite حقيقية مكتملة الـ WAL ومفحوصة بـ PRAGMA quick_check
  Future<String> createSafetyBackup({
    String? safetyDir,
    bool allowVacuumInto = true,
  }) async {
    final targetDir = safetyDir ?? defaultSafetyDirectory();
    await Directory(targetDir).create(recursive: true);

    final plainPath = await _uniqueSafetyPath(targetDir);
    await exportDatabaseTo(plainPath, allowVacuumInto: allowVacuumInto);
    await DatabaseService.validateSqliteFile(plainPath, requireLedgerTables: true);

    // على الأجهزة المشفّرة (SQLCipher): لا نُبقي نسخة أمان **صريحة** على القرص،
    // لأن ذلك يُبطل التشفير عند السكون. تُشفَّر النسخة بمفتاح الجهاز نفسه
    // (نفس المفتاح المستخدم لفتح القاعدة — لا مفتاح جديد ولا تغيير في المفاتيح).
    final deviceKey = DatabaseService.encryptionPassword;
    if (deviceKey == null || deviceKey.isEmpty) {
      return plainPath;
    }
    final encPath = '$plainPath.enc';
    await BackupCrypto.encryptFile(
      sourcePath: plainPath,
      targetPath: encPath,
      password: deviceKey,
    );
    final plain = File(plainPath);
    if (await plain.exists()) await plain.delete();
    return encPath;
  }

  /// استرجاع نسخة أمان سابقة بأمان تام مع الحفاظ على ملف نسخة الأمان نفسه دون مسح أو تعديل
  Future<RestoreResult> restoreSafetyBackup(
    String safetyFilePath, {
    String? safetyDir,
  }) async {
    var sourcePath = safetyFilePath;
    Directory? tempDir;
    // نسخة أمان مشفّرة بمفتاح الجهاز: تُفكّ إلى ملف مؤقت صريح قبل التحقق والاستبدال.
    if (safetyFilePath.endsWith('.enc')) {
      final deviceKey = DatabaseService.encryptionPassword;
      if (deviceKey == null || deviceKey.isEmpty) {
        throw const HesabatiException(
          'نسخة الأمان مشفّرة ومفتاح هذا الجهاز غير متاح — لا يمكن استرجاعها هنا',
        );
      }
      tempDir = await Directory.systemTemp.createTemp('hesabati_safety_dec_');
      final tmpPath = p.join(tempDir.path, 'safety.db');
      await BackupCrypto.decryptFile(
        sourcePath: safetyFilePath,
        targetPath: tmpPath,
        password: deviceKey,
      );
      sourcePath = tmpPath;
    }
    try {
      await DatabaseService.validateSqliteFile(sourcePath, requireLedgerTables: true);
      final preRestoreSafety = await createSafetyBackup(safetyDir: safetyDir);
      await _service.replaceWithFile(sourcePath);
      final db = await _service.database;
      await _service.audit(db, 'meta', 'restore_safety', 'safety from ${p.basename(safetyFilePath)}', syncOp: false);
      return RestoreResult(source: 'sqlite', safetyBackupPath: preRestoreSafety);
    } finally {
      if (tempDir != null) {
        try {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// تصدير نسخة JSON مقروءة من كل الجداول بطريقة ذرية (ملف مؤقت ثم استبدال)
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
    final tmpPath = '$path.tmp.${DateTime.now().microsecondsSinceEpoch}';
    final tmpFile = File(tmpPath);
    try {
      await tmpFile.writeAsString(
        const JsonEncoder.withIndent('  ').convert(payload),
        flush: true,
      );
      final target = File(path);
      if (await target.exists()) {
        await target.delete();
      }
      await tmpFile.rename(path);
    } on FileSystemException {
      if (await tmpFile.exists()) {
        await tmpFile.copy(path);
        await tmpFile.delete();
      } else {
        rethrow;
      }
    }
  }

  /// تصدير قاعدة SQLite كاملة تشمل جميع تغييرات WAL وتتحقق من سلامة الملف الناتج
  Future<void> exportDatabaseTo(
    String path, {
    bool allowVacuumInto = true,
  }) async {
    await _service.exportConsistentSnapshotTo(
      path,
      allowVacuumInto: allowVacuumInto,
    );
  }

  /// تصدير JSON مشفّر بكلمة مرور المستخدم (الملف الناتج يُفكّ بهذه الكلمة فقط).
  Future<void> exportEncryptedJsonTo(
    String path, {
    required String password,
    int iterations = BackupCrypto.defaultIterations,
  }) async {
    final tmp = '$path.plain.${DateTime.now().microsecondsSinceEpoch}';
    try {
      await exportJsonTo(tmp);
      await BackupCrypto.encryptFile(
        sourcePath: tmp,
        targetPath: path,
        password: password,
        iterations: iterations,
      );
    } finally {
      final f = File(tmp);
      if (await f.exists()) await f.delete();
    }
  }

  /// تصدير قاعدة SQLite كاملة مشفّرة: تُؤخذ لقطة متسقة، تُشفّر، ثم تُمحى اللقطة الصريحة.
  Future<void> exportEncryptedDatabaseTo(
    String path, {
    required String password,
    int iterations = BackupCrypto.defaultIterations,
  }) async {
    final tmp = '$path.plain.${DateTime.now().microsecondsSinceEpoch}';
    try {
      await exportDatabaseTo(tmp);
      await DatabaseService.validateSqliteFile(tmp, requireLedgerTables: true);
      await BackupCrypto.encryptFile(
        sourcePath: tmp,
        targetPath: path,
        password: password,
        iterations: iterations,
      );
    } finally {
      final f = File(tmp);
      if (await f.exists()) await f.delete();
    }
  }

  /// استرجاع من ملف (.db / .sqlite / .json) — ينشئ نسخة أمان حقيقية أولاً، ويتحقق بالكامل قبل الاستبدال،
  /// ويتراجع تلقائياً لنسخة الأمان عند وقوع أي خطأ أثناء التنفيذ.
  Future<RestoreResult> restoreFromFile(
    String path, {
    String? safetyDir,
    String? password,
  }) async {
    var source = File(path);
    if (!await source.exists()) {
      throw HesabatiException('الملف غير موجود: $path');
    }

    // ملف مشفّر: يُفكّ إلى ملف مؤقت أولاً، ثم يمضي المسار العادي كما هو.
    File? decrypted;
    if (await BackupCrypto.isEncryptedFile(path)) {
      if (password == null || password.isEmpty) {
        throw const HesabatiException('هذه نسخة مشفّرة — أدخل كلمة المرور لفكّها');
      }
      final tmp = File(
        '${Directory.systemTemp.path}/hesabati_restore_'
        '${DateTime.now().microsecondsSinceEpoch}.tmp',
      );
      try {
        await BackupCrypto.decryptFile(
          sourcePath: path,
          targetPath: tmp.path,
          password: password,
        );
      } catch (e) {
        if (await tmp.exists()) await tmp.delete();
        throw HesabatiException('$e');
      }
      decrypted = tmp;
      source = tmp;
      path = tmp.path;
    }
    try {
      return await _restoreFromPlainFile(source, path, safetyDir: safetyDir);
    } finally {
      if (decrypted != null && await decrypted.exists()) {
        await decrypted.delete();
      }
    }
  }

  Future<RestoreResult> _restoreFromPlainFile(
    File source,
    String path, {
    String? safetyDir,
  }) async {
    final length = await source.length();
    if (length == 0) {
      throw const HesabatiException('ملف النسخة الاحتياطية فارغ');
    }
    if (p.normalize(p.absolute(path)) == p.normalize(p.absolute(_dbPath))) {
      throw const HesabatiException('لا يمكن الاسترجاع من ملف قاعدة البيانات النشط نفسه');
    }

    // 1) تحديد نوع الملف بدقة من الترويسة الفعلية والامتداد
    final detectedKind = await _detectBackupKind(source);

    // 2) إنشاء نسخة أمان حقيقية قابلة للاسترجاع فعلياً وحفظها في المجلد الدائم قبل أي تعديل
    final safetyPath = await createSafetyBackup(safetyDir: safetyDir);

    // 3) التحقق الكامل المسبق ثم التنفيذ مع تراجع تلقائي مضمون لنسخة الأمان إذا وقع أي خلل
    var mutated = false;
    try {
      if (detectedKind == 'json') {
        final db = await _service.database;
        final validatedTables = await _prepareValidatedJsonRows(path, db);
        mutated = true;
        await _applyValidatedJsonRows(db, validatedTables);
        return RestoreResult(source: 'json', safetyBackupPath: safetyPath);
      }

      await DatabaseService.validateSqliteFile(path, requireLedgerTables: true);
      mutated = true;
      await _service.replaceWithFile(path);
      final db = await _service.database;
      await _service.audit(db, 'meta', 'restore', 'sqlite from ${p.basename(path)}', syncOp: false);
      return RestoreResult(source: 'sqlite', safetyBackupPath: safetyPath);
    } catch (e) {
      if (mutated) {
        try {
          await _service.replaceWithFile(safetyPath);
        } catch (_) {}
      }
      if (e is HesabatiException) rethrow;
      throw HesabatiException('فشل الاسترجاع وتم الحفاظ على بياناتك الأصلية بأمان: $e');
    }
  }

  /// كشف نوع النسخة الاحتياطية من بايتات الترويسة الفعلية (SQLite مقابل JSON)
  Future<String> _detectBackupKind(File source) async {
    final chunks = await source.openRead(0, 64).toList();
    final bytes = <int>[for (final c in chunks) ...c];

    if (bytes.length >= 16 &&
        _bytesEqual(bytes.sublist(0, 16), DatabaseService.sqliteMagicHeader)) {
      return 'sqlite';
    }

    final ext = p.extension(source.path).toLowerCase();
    // تجاهل UTF-8 BOM والمسافات البيضاء في بداية ملف JSON
    var idx = 0;
    if (bytes.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
      idx = 3;
    }
    while (idx < bytes.length &&
        (bytes[idx] == 0x20 || bytes[idx] == 0x09 || bytes[idx] == 0x0A || bytes[idx] == 0x0D)) {
      idx++;
    }
    if (ext == '.json' || (idx < bytes.length && bytes[idx] == 0x7B)) {
      return 'json';
    }

    if (ext == '.db' || ext == '.sqlite' || ext == '.sqlite3') {
      throw const HesabatiException('هذا الملف ليس قاعدة SQLite صالحة');
    }
    throw const HesabatiException('صيغة ملف النسخة الاحتياطية غير مدعومة');
  }

  /// فحص وتحويل كل بيانات JSON في الذاكرة قبل لمس أي جدول في قاعدة البيانات
  Future<Map<String, List<Map<String, Object?>>>> _prepareValidatedJsonRows(
    String path,
    Database db,
  ) async {
    String raw;
    try {
      raw = await File(path).readAsString();
    } catch (_) {
      throw const HesabatiException('ملف JSON غير صالح أو تعذرت قراءته');
    }

    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      throw const HesabatiException('ملف JSON غير صالح');
    }

    if (decoded is! Map) {
      throw const HesabatiException('بنية النسخة الاحتياطية غير مفهومة');
    }

    if (decoded.containsKey('app') && decoded['app'] != 'hesabati') {
      throw const HesabatiException('هذا الملف لا يخص تطبيق حساباتي');
    }
    if (decoded.containsKey('version') && decoded['version'] != null) {
      final ver = decoded['version'];
      if (ver is! int || ver < 1) {
        throw const HesabatiException('إصدار النسخة الاحتياطية غير صالح');
      }
    }

    final rawTablesObj = decoded['tables'];
    if (rawTablesObj is! Map) {
      throw const HesabatiException('بنية النسخة الاحتياطية غير مفهومة');
    }

    final rawTables = <String, Object?>{};
    rawTablesObj.forEach((k, v) {
      rawTables[k.toString()] = v;
    });

    final hasAnyKnownTable = rawTables.keys.any(_tables.contains);
    if (!hasAnyKnownTable) {
      throw const HesabatiException('ملف النسخة الاحتياطية لا يحتوي على جداول حساباتي');
    }

    // جلب أعمدة كل جدول الفعلية لضمان التوافق ومنع فشل الإدراج بسبب حقول زائدة
    final schemaColumns = <String, Set<String>>{};
    for (final table in _tables) {
      final info = await db.rawQuery('PRAGMA table_info($table)');
      schemaColumns[table] = info
          .map((c) => c['name']?.toString() ?? '')
          .where((n) => n.isNotEmpty)
          .toSet();
    }

    final prepared = <String, List<Map<String, Object?>>>{};
    for (final table in _tables) {
      // التوافق مع النسخ الاحتياطية القديمة: غياب جدول جديد مثل home_goods مقبول ويعامل كجدول فارغ
      if (!rawTables.containsKey(table) || rawTables[table] == null) {
        prepared[table] = const <Map<String, Object?>>[];
        continue;
      }

      final rowsObj = rawTables[table];
      if (rowsObj is! List) {
        throw HesabatiException('بيانات الجدول $table تالفة في النسخة الاحتياطية');
      }

      final validColumns = schemaColumns[table]!;
      final cleanRows = <Map<String, Object?>>[];
      for (final rowObj in rowsObj) {
        if (rowObj is! Map) {
          throw HesabatiException('يوجد سجل تالف داخل جدول $table في النسخة الاحتياطية');
        }
        final rawRow = <String, Object?>{};
        rowObj.forEach((key, value) {
          final col = key.toString();
          if (validColumns.contains(col)) {
            rawRow[col] = value;
          }
        });
        final validated = _validateAndNormalizeRow(table, rawRow);
        cleanRows.add(validated);
      }
      prepared[table] = cleanRows;
    }

    return prepared;
  }

  Map<String, Object?> _validateAndNormalizeRow(
    String table,
    Map<String, Object?> row,
  ) {
    if (row.isEmpty) {
      throw HesabatiException('سجل فارغ أو غير متوافق في جدول $table');
    }

    double reqFiniteNum(String field, {double? fallbackIfNull}) {
      final val = row[field];
      if (val == null && fallbackIfNull != null) return fallbackIfNull;
      if (val is num && val.isFinite) return val.toDouble();
      throw HesabatiException('قيمة رقمية غير صالحة للحقل $field في جدول $table');
    }

    String reqNonEmptyText(String field) {
      final val = row[field];
      if (val is String && val.trim().isNotEmpty) return val;
      throw HesabatiException('حقل نصي مطلوب مفقود ($field) في جدول $table');
    }

    void checkOptionalIntId() {
      if (row.containsKey('id') && row['id'] != null && row['id'] is! int) {
        throw HesabatiException('معرّف السجل (id) غير صالح في جدول $table');
      }
    }

    final out = Map<String, Object?>.from(row);
    switch (table) {
      case 'shop_days':
        out['date'] = reqNonEmptyText('date');
        out['lacis'] = reqFiniteNum('lacis', fallbackIfNull: 0);
        out['worker'] = reqFiniteNum('worker', fallbackIfNull: 0);
        out['daily_profit'] = reqFiniteNum('daily_profit', fallbackIfNull: 0);
        break;

      case 'shop_expenses':
      case 'shop_goods':
      case 'home_income':
      case 'home_expenses':
      case 'home_purchases':
      case 'home_goods':
        checkOptionalIntId();
        final date = reqNonEmptyText('date');
        out['date'] = date;
        out['amount'] = reqFiniteNum('amount');
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = date;
        }
        break;

      case 'transfers':
        checkOptionalIntId();
        out['kind'] = reqNonEmptyText('kind');
        final date = reqNonEmptyText('date');
        out['date'] = date;
        out['amount'] = reqFiniteNum('amount');
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = date;
        }
        break;

      case 'openings':
        out['box'] = reqNonEmptyText('box');
        out['amount'] = reqFiniteNum('amount', fallbackIfNull: 0);
        break;

      case 'meta':
        out['key'] = reqNonEmptyText('key');
        if (out['value'] != null && out['value'] is! String) {
          out['value'] = out['value'].toString();
        }
        break;

      case 'audit_log':
        checkOptionalIntId();
        out['entity'] = reqNonEmptyText('entity');
        out['action'] = reqNonEmptyText('action');
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;
    }
    return out;
  }

  Future<void> _applyValidatedJsonRows(
    Database db,
    Map<String, List<Map<String, Object?>>> validatedTables,
  ) async {
    await db.transaction((txn) async {
      for (final table in _tables) {
        await txn.delete(table);
        final rows = validatedTables[table] ?? const <Map<String, Object?>>[];
        for (final row in rows) {
          await txn.insert(table, row);
        }
      }
      await _service.audit(txn, 'meta', 'restore', 'json restore', syncOp: false);
    });
  }

  Future<String> _uniqueSafetyPath(String safetyDir) async {
    final now = DateTime.now();
    final base = 'hesabati_safety_${_stamp(now)}';
    var candidate = p.join(safetyDir, '$base.db');
    var counter = 1;
    while (await File(candidate).exists()) {
      candidate = p.join(safetyDir, '${base}_$counter.db');
      counter++;
    }
    return candidate;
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
    String three(int v) => v.toString().padLeft(3, '0');
    return '${d.year}${two(d.month)}${two(d.day)}_${two(d.hour)}${two(d.minute)}${two(d.second)}_${three(d.millisecond)}';
  }
}
