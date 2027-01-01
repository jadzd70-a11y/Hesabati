import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../sync/backfill.dart';
import 'app_database.dart';
import 'backup_crypto.dart';

/// حصيلة الاسترجاع — نوع المصدر ومسار نسخة الأمان الحقيقية القابلة للاسترجاع
class RestoreResult {
  final String source; // 'json' أو 'sqlite'
  final String safetyBackupPath;

  /// عدد السجلات لكل جدول **بعد** الاسترجاع ومطابقته مع النسخة (تحقّق فعلي، لا تقدير)
  final Map<String, int> tableCounts;

  const RestoreResult({
    required this.source,
    required this.safetyBackupPath,
    this.tableCounts = const <String, int>{},
  });
}

/// النسخ الاحتياطي والاسترجاع الآمن — SQLite كاملة (مع WAL) أو JSON مقروءة ومتوافقة عكسياً
class BackupRepository {
  final DatabaseService _service;

  /// خطّاف للاختبارات فقط: يُنفّذ بعد استبدال قاعدة البيانات لاختبار التراجع.
  final Future<void> Function()? _afterReplaceForTest;

  /// الصفوف المستعادة تصل بلا سجل عمليات ⇒ تبقى محلية ولا تُرفع أبداً.
  /// تُولَّد لها عمليات الآن (مرة واحدة، وبدون تكرار بفضل فحص `_known`).
  Future<void> _enqueueRestoredRowsForSync() async {
    try {
      final db = await _service.database;
      await const LedgerBackfill().run(db);
      // جداول صفحات المالك: كل صف مستورد بلا عملية يُولَّد له سجل مزامنة،
      // فينجو من إعادة التثبيت ويصل إلى بقية أجهزة المالك.
      await const LedgerBackfill().runOwnerTables(db);
    } catch (_) {
      // استرجاع ناجح لا يُفشل بسبب التوليد؛ تُعاد المحاولة في الجولة التالية.
    }
  }

  /// مصدر مفتاح الجهاز (الافتراضي: مفتاح قاعدة البيانات الحالي).
  /// قابل للحقن في الاختبارات كي لا نلمس المفتاح الحقيقي.
  final String? Function() _deviceKeyProvider;

  BackupRepository(
    this._service, {
    Future<void> Function()? afterReplaceForTest,
    String? Function()? deviceKeyProvider,
  })  : _afterReplaceForTest = afterReplaceForTest,
        _deviceKeyProvider =
            deviceKeyProvider ?? (() => DatabaseService.encryptionPassword);

  String? get _deviceKey {
    final key = _deviceKeyProvider();
    return (key == null || key.isEmpty) ? null : key;
  }

  /// يشمل جداول الدفتر المالي **وجداول صفحات المالك** (v3) كي تنجو من
  /// إعادة التثبيت. التصفير المالي لا يمسّ جداول المالك (يستخدم ledgerTables).
  static const List<String> _tables = DatabaseService.backupTables;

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
    final deviceKey = _deviceKey;
    if (deviceKey == null) {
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
      final deviceKey = _deviceKey;
      if (deviceKey == null) {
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
      final safetyCounts = await DatabaseService.tableCountsOfFile(sourcePath);
      final preRestoreSafety = await createSafetyBackup(safetyDir: safetyDir);
      await _service.replaceWithFile(sourcePath);
      final db = await _service.database;
      await _service.audit(db, 'meta', 'restore_safety', 'safety from ${p.basename(safetyFilePath)}', syncOp: false);
      final afterCounts = await _service.tableCounts();
      _verifyCounts(
        stage: 'تحقّق ما بعد استرجاع نسخة الأمان',
        expected: safetyCounts,
        actual: afterCounts,
        allowAuditRow: true,
      );
      return RestoreResult(
        source: 'sqlite',
        safetyBackupPath: preRestoreSafety,
        tableCounts: afterCounts,
      );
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

    // 2) عدد سجلات الوضع الحالي **قبل** أي تعديل: أساس التحقق من التراجع
    final beforeCounts = await _service.tableCounts();

    // 3) نسخة أمان حقيقية قابلة للاسترجاع فعلياً وحفظها في المجلد الدائم قبل أي تعديل
    final safetyPath = await createSafetyBackup(safetyDir: safetyDir);

    // 4) التحقق الكامل المسبق ثم التنفيذ مع تراجع مضمون ومُتحقَّق منه
    var mutated = false;
    try {
      if (detectedKind == 'json') {
        final db = await _service.database;
        final validatedTables = await _prepareValidatedJsonRows(path, db);
        mutated = true;
        await _applyValidatedJsonRows(db, validatedTables);
        await _afterReplaceForTest?.call();
        final afterCounts = await _service.tableCounts();
        _verifyCounts(
          stage: 'تحقّق ما بعد الاسترجاع (JSON)',
          expected: <String, int>{
            for (final entry in validatedTables.entries)
              entry.key: entry.value.length,
          },
          actual: afterCounts,
          allowAuditRow: true,
        );
        await _enqueueRestoredRowsForSync();
        return RestoreResult(
          source: 'json',
          safetyBackupPath: safetyPath,
          tableCounts: afterCounts,
        );
      }

      await DatabaseService.validateSqliteFile(path, requireLedgerTables: true);
      final backupCounts = await DatabaseService.tableCountsOfFile(path);
      mutated = true;
      await _service.replaceWithFile(path);
      await _afterReplaceForTest?.call();
      final db = await _service.database;
      await _service.audit(db, 'meta', 'restore', 'sqlite from ${p.basename(path)}', syncOp: false);

      // 5) تحقّق فعلي من عدد سجلات كل جدول بعد الاسترجاع مقابل النسخة
      final afterCounts = await _service.tableCounts();
      _verifyCounts(
        stage: 'تحقّق ما بعد الاسترجاع',
        expected: backupCounts,
        actual: afterCounts,
        allowAuditRow: true,
      );
      await _enqueueRestoredRowsForSync();
      return RestoreResult(
        source: 'sqlite',
        safetyBackupPath: safetyPath,
        tableCounts: afterCounts,
      );
    } catch (e) {
      if (mutated) {
        try {
          await _rollbackToSafety(safetyPath, beforeCounts);
        } catch (rollbackError) {
          throw HesabatiException(
            'فشل الاسترجاع ($e)، وتعذّر إرجاع نسخة الأمان آلياً ($rollbackError). '
            'نسخة الأمان محفوظة كما هي: ${p.basename(safetyPath)}',
          );
        }
        if (e is HesabatiException) {
          throw HesabatiException('${e.message} — أُعيدت نسخة الأمان الأصلية وتحقّقنا من أعدادها');
        }
        throw HesabatiException(
          'فشل الاسترجاع وتمّ إرجاع نسخة الأمان الأصلية والتحقق من أعداد سجلاتها: $e',
        );
      }
      if (e is HesabatiException) rethrow;
      throw HesabatiException('فشل الاسترجاع وتم الحفاظ على بياناتك الأصلية بأمان: $e');
    }
  }

  /// يقارن عدد السجلات المتوقّع بالفعلي لكل جدول دفتر.
  ///
  /// [allowAuditRow] يسمح بفارق صف واحد في `audit_log` لأن التطبيق يسجّل حدث
  /// الاسترجاع نفسه **بعد** الاستبدال (سطر واحد فقط، لا أكثر).
  void _verifyCounts({
    required String stage,
    required Map<String, int> expected,
    required Map<String, int> actual,
    bool allowAuditRow = false,
  }) {
    final diffs = <String>[];
    for (final table in _tables) {
      final want = expected[table] ?? 0;
      final got = actual[table] ?? 0;
      final allowance = allowAuditRow && table == 'audit_log' ? 1 : 0;
      if (got != want && got != want + allowance) {
        diffs.add('$table: متوقع $want · فعلي $got');
      }
    }
    if (diffs.isNotEmpty) {
      throw HesabatiException('$stage — فرق في عدد السجلات: ${diffs.join(' · ')}');
    }
  }

  /// إرجاع نسخة الأمان **فعلياً** بعد فشل الاسترجاع، والتحقق من أعداد السجلات.
  ///
  /// يعمل مع النسخ الصريحة `*.db` والنسخ المشفّرة `*.db.enc` (بمفتاح الجهاز نفسه،
  /// بلا أي مفتاح جديد): يفكّها إلى ملف مؤقت، يتحقق منها، يستبدل، ثم يقارن
  /// الأعداد بما كان قبل الاسترجاع.
  Future<void> _rollbackToSafety(
    String safetyPath,
    Map<String, int> beforeCounts,
  ) async {
    var sourcePath = safetyPath;
    Directory? tempDir;
    try {
      final isEncrypted = safetyPath.endsWith('.enc') ||
          await BackupCrypto.isEncryptedFile(safetyPath);
      if (isEncrypted) {
        final deviceKey = _deviceKey;
        if (deviceKey == null) {
          throw const HesabatiException(
            'نسخة الأمان مشفّرة بمفتاح الجهاز وهذا المفتاح غير متاح الآن',
          );
        }
        tempDir = await Directory.systemTemp.createTemp('hesabati_rollback_');
        final tmpPath = p.join(tempDir.path, 'safety.db');
        await BackupCrypto.decryptFile(
          sourcePath: safetyPath,
          targetPath: tmpPath,
          password: deviceKey,
        );
        sourcePath = tmpPath;
      }
      await DatabaseService.validateSqliteFile(sourcePath, requireLedgerTables: true);
      await _service.replaceWithFile(sourcePath);

      // التحقق من أن البيانات الأصلية رجعت فعلاً وبنفس الأعداد
      final afterCounts = await _service.tableCounts();
      final diffs = <String>[];
      for (final table in _tables) {
        final before = beforeCounts[table] ?? 0;
        final after = afterCounts[table] ?? 0;
        if (before != after) {
          diffs.add('$table: قبل $before · بعد $after');
        }
      }
      if (diffs.isNotEmpty) {
        throw HesabatiException(
          'التراجع أُعيد لكن أعداد السجلات لا تطابق ما قبل الاسترجاع: ${diffs.join(' · ')}',
        );
      }
    } finally {
      if (tempDir != null) {
        try {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        } catch (_) {}
      }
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
  /// جداول أُضيفت بعد تنسيق النسخة القديم. إن غابت عن ملف قديم لا نحذف
  /// بياناتها الحالية: الاسترجاع لا يجوز أن يمسح تصنيفات/شعارات/ماركات/إعدادات
  /// لم تكن النسخة القديمة تعرفها.
  static final Set<String> _preserveIfMissing = <String>{
    ...DatabaseService.ownerDataTables,
    ...DatabaseService.localStateTables,
  };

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
      // التوافق مع النسخ الاحتياطية القديمة: غياب جدول جديد مثل home_goods مقبول.
      // أما جداول بيانات المالك/الإعدادات المحلية التي أُضيفت لاحقاً فتُحفظ كما
      // هي بدل مسحها عند استرجاع نسخة أقدم لا تحتويها.
      if (!rawTables.containsKey(table) || rawTables[table] == null) {
        if (_preserveIfMissing.contains(table)) {
          prepared[table] = (await db.query(table))
              .map((r) => Map<String, Object?>.from(r))
              .toList(growable: false);
        } else {
          prepared[table] = const <Map<String, Object?>>[];
        }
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

      // ---------- جداول صفحات المالك (مستقلة، بلا أي أثر مالي) ----------
      case 'plate_jobs':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['date'] = reqNonEmptyText('date');
        out['customer_name'] = reqNonEmptyText('customer_name');
        out['plate_no'] = reqNonEmptyText('plate_no');
        out['quality'] = reqNonEmptyText('quality');
        out['total'] = reqFiniteNum('total', fallbackIfNull: 0);
        out['paid'] = reqFiniteNum('paid', fallbackIfNull: 0);
        out['remaining'] = reqFiniteNum('remaining', fallbackIfNull: 0);
        out['status'] = (out['status'] as String?)?.trim().isNotEmpty == true
            ? out['status']
            : 'unpaid';
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = out['date'];
        }
        break;

      case 'plate_payments':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['job_uuid'] = reqNonEmptyText('job_uuid');
        out['date'] = reqNonEmptyText('date');
        out['amount'] = reqFiniteNum('amount', fallbackIfNull: 0);
        break;

      case 'goods_items':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['name'] = reqNonEmptyText('name');
        out['purchase_price'] = reqFiniteNum('purchase_price', fallbackIfNull: 0);
        out['sale_price'] = reqFiniteNum('sale_price', fallbackIfNull: 0);
        final qtyDefined = ((out['qty_defined'] as num?) ?? (out['qty'] == null ? 0 : 1)) != 0;
        // الكمية غير المحددة تبقى NULL ولا تتحول إلى صفر عند الاسترجاع.
        out['qty'] = qtyDefined ? reqFiniteNum('qty', fallbackIfNull: 0) : null;
        out['qty_defined'] = qtyDefined ? 1 : 0;
        out['low_stock'] = reqFiniteNum('low_stock', fallbackIfNull: 1);
        out['status'] = !qtyDefined
            ? 'unknown'
            : ((out['status'] as String?)?.trim().isNotEmpty == true
                ? out['status']
                : (((out['qty'] as num?) ?? 0) > 0 ? 'available' : 'out'));
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;

      case 'goods_images':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['goods_uuid'] = reqNonEmptyText('goods_uuid');
        out['data_b64'] = reqNonEmptyText('data_b64');
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;

      case 'goods_stock_moves':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['goods_uuid'] = reqNonEmptyText('goods_uuid');
        out['delta'] = reqFiniteNum('delta', fallbackIfNull: 0);
        out['qty_after'] = reqFiniteNum('qty_after', fallbackIfNull: 0);
        break;

      // ---------- بقية بيانات المالك (v4–v12) ----------
      case 'goods_categories':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['name'] = reqNonEmptyText('name');
        out['sort_order'] = reqFiniteNum('sort_order', fallbackIfNull: 0);
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;

      case 'plate_materials':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['job_uuid'] = reqNonEmptyText('job_uuid');
        out['goods_uuid'] = reqNonEmptyText('goods_uuid');
        out['qty'] = reqFiniteNum('qty', fallbackIfNull: 0);
        out['unit_cost'] = reqFiniteNum('unit_cost', fallbackIfNull: 0);
        out['role'] = (out['role'] as String?)?.trim().isNotEmpty == true ? out['role'] : 'extra';
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;

      case 'plate_logos':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['name'] = reqNonEmptyText('name');
        out['mime'] = (out['mime'] as String?)?.trim().isNotEmpty == true ? out['mime'] : 'image/png';
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;

      case 'plate_brands':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['name'] = reqNonEmptyText('name');
        out['vehicle'] = (out['vehicle'] as String?)?.trim().isNotEmpty == true ? out['vehicle'] : 'car';
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;

      // ---------- قوائم المالك المضافة (v11–v12) ----------
      case 'cage_types':
      case 'plate_types':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['key'] = reqNonEmptyText('key');
        out['name'] = reqNonEmptyText('name');
        out['sort_order'] = reqFiniteNum('sort_order', fallbackIfNull: 0);
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;

      case 'goods_suppliers':
        out['uuid'] = reqNonEmptyText('uuid');
        out['owner_uid'] = reqNonEmptyText('owner_uid');
        out['name'] = reqNonEmptyText('name');
        out['phone'] = (out['phone'] as String?) ?? '';
        out['note'] = (out['note'] as String?) ?? '';
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;

      // ---------- إعدادات المحل المحلية (v14–v15) ----------
      case 'shop_stop_days':
        out['date'] = reqNonEmptyText('date');
        out['reason'] = reqNonEmptyText('reason');
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;

      case 'lacis_pending_days':
        out['date'] = reqNonEmptyText('date');
        final createdAt = out['created_at'];
        if (createdAt is! String || createdAt.trim().isEmpty) {
          out['created_at'] = DateTime.now().toIso8601String();
        }
        break;

      case 'shop_date_settings':
        if (out['id'] != 1) {
          throw HesabatiException('معرّف إعدادات تاريخ المحل غير صالح في جدول $table');
        }
        final offset = reqFiniteNum('offset_days', fallbackIfNull: 0);
        out['offset_days'] = offset >= 1 ? 1 : 0;
        final updatedAt = out['updated_at'];
        if (updatedAt is! String || updatedAt.trim().isEmpty) {
          out['updated_at'] = DateTime.now().toIso8601String();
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
