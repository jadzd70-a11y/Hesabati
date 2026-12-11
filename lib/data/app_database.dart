import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;

import 'db_migrator.dart';
import 'schema_v1.dart';
import 'schema_v2.dart';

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
  /// إصدار المخطط الحالي. الترقية إضافية محضة: لا حذف ولا تعديل لأي جدول أو عمود.
  static const int schemaVersion = SchemaV2.version;

  /// جداول المزامنة المساعدة (v2) — ليست جداول مالية ولا تدخل في أي حساب أو تقرير،
  /// ولا تُمسح مع `wipeAll` في هذه المرحلة حفاظاً على عدم تغيير السلوك.
  static const List<String> syncTables = SchemaV2.syncTables;

  /// جميع جداول دفتر الحسابات المالي بالترتيب المعتمد للتصدير والاسترجاع والمسح
  static const List<String> ledgerTables = <String>[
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

  /// الجداول الأساسية للتحقق من أن ملف SQLite يخص دفتر حساباتي فعلاً (وليس ملفاً غريباً أو قاعدة الحسابات)
  static const Set<String> _coreIdentityTables = <String>{
    'shop_days',
    'shop_expenses',
    'home_expenses',
    'transfers',
    'openings',
  };

  static const List<int> sqliteMagicHeader = <int>[
    0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66,
    0x6F, 0x72, 0x6D, 0x61, 0x74, 0x20, 0x33, 0x00,
  ];

  final String dbPath;
  Database? _db;
  Future<void> _serial = Future<void>.value();
  int _lifecycleOps = 0;

  DatabaseService(this.dbPath);

  /// مفتاح تشفير القاعدة على هذا الجهاز (يُضبط مرة عند بدء التطبيق من Keystore).
  /// `null` ⇒ قاعدة عادية (اختبارات/سطح مكتب/جهاز بلا Keystore).
  static String? encryptionPassword;

  /// هل تعذّر التشفير رغم توفّر المفتاح؟ (يُعرض للمستخدم، ويُفتح الأصل بدل التعطيل)
  static String? encryptionDegradedReason;

  /// وصف مقروء لحالة التشفير على هذا الجهاز (للإعدادات).
  Future<String> encryptionStatusLabel() async {
    final reason = encryptionDegradedReason;
    if (reason != null) return 'تعذّر التشفير — $reason';
    if (encryptionPassword == null) {
      return 'قاعدة البيانات غير مشفّرة على هذا الجهاز '
          '(لا Keystore متاحاً، أو لم يُفعّل التشفير)';
    }
    final file = File(dbPath);
    if (!await file.exists() || await file.length() == 0) {
      return 'قاعدة جديدة — ستُنشأ مشفّرة (SQLCipher) عند أول استخدام';
    }
    final plain = await isPlainSqliteFile(dbPath);
    return plain
        ? 'تحذير: الملف ما زال صريحاً على القرص'
        : 'قاعدة البيانات مشفّرة (SQLCipher) والمفتاح محفوظ في Keystore';
  }

  /// فتح خام بلا مخطط — يستخدمه المُهاجِر فقط (مصدر صريح / هدف مشفّر).
  static Future<Database> _openRaw(String path, String? password) {
    if (password == null) return openDatabase(path);
    return sqlcipher.openDatabase(path, password: password);
  }

  /// يتأكد أن الملف مشفّر: يرحّل الصريح مرة واحدة، ولا يعطّل التطبيق عند الفشل.
  Future<String?> _ensureEncrypted(String key) async {
    final file = File(dbPath);
    if (!await file.exists() || await file.length() == 0) return key; // جديدة
    if (!await isPlainSqliteFile(dbPath)) return key; // مشفّرة أصلاً
    final result = await DbMigrator(open: _openRaw).encryptInPlace(
      dbPath,
      key: key,
      keepRecoveryCopy: true,
    );
    if (result.migrated) {
      encryptionDegradedReason = null;
      return key;
    }
    // فشل الترحيل: الأصل سليم في مكانه، فنفتحه صريحاً بدل منع المستخدم من بياناته.
    encryptionDegradedReason =
        result.error ?? 'تعذّر تشفير القاعدة — استمر العمل على النسخة الأصلية';
    return null;
  }

  /// تنفيذ متسلسل يمنع تداخل فتح القاعدة مع الإغلاق أو الاستبدال أو التصدير
  Future<T> _synchronized<T>(Future<T> Function() action) {
    final prev = _serial;
    final completer = Completer<void>();
    _serial = completer.future;
    return prev.then((_) => action()).whenComplete(() {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
  }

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
    if (existing != null && existing.isOpen && _lifecycleOps == 0) {
      return existing;
    }
    return _synchronized<Database>(() => _openUnlocked());
  }

  Future<Database> _openUnlocked() async {
    final existing = _db;
    if (existing != null && existing.isOpen) {
      return existing;
    }
    final dir = Directory(p.dirname(dbPath));
    await dir.create(recursive: true);

    var key = encryptionPassword;
    if (key != null) {
      key = await _ensureEncrypted(key);
    }

    final onConfigure = (Database db) async {
      await db.rawQuery('PRAGMA foreign_keys = ON');
    };
    final onCreate = (Database db, int version) => _ensureAll(db);
    final onUpgrade = (Database db, int oldVersion, int newVersion) => _ensureAll(db);
    final onDowngrade = (Database db, int oldVersion, int newVersion) => _ensureSchema(db);
    // onOpen أيضاً: ملف مستورد قد يحمل user_version=2 بلا جداول v2 (نسخة قديمة
    // أو استرجاع)، فنتأكد من اكتمال المخطط عند كل فتح. كل خطوة عديمة الأثر إن وُجدت.
    final onOpen = (Database db) => _ensureAll(db, backfillUuids: false);

    Future<Database> openPlain() => openDatabase(
          dbPath,
          version: schemaVersion,
          onConfigure: onConfigure,
          onCreate: onCreate,
          onUpgrade: onUpgrade,
          onDowngrade: onDowngrade,
          onOpen: onOpen,
        );

    Future<Database> openCipher(String password) => sqlcipher.openDatabase(
          dbPath,
          password: password,
          version: schemaVersion,
          onConfigure: onConfigure,
          onCreate: onCreate,
          onUpgrade: onUpgrade,
          onDowngrade: onDowngrade,
          onOpen: onOpen,
        );

    Database db;
    if (key == null) {
      db = await openPlain();
    } else {
      try {
        db = await openCipher(key);
      } catch (e) {
        // لا نترك التطبيق بلا بيانات أبداً: نبحث عن مخرج آمن بالترتيب التالي.
        final fallback = await _openAfterEncryptionFailure(e: e, openPlain: openPlain);
        if (fallback == null) rethrow;
        db = fallback;
      }
    }
    _db = db;
    return db;
  }

  /// مخرج طوارئ عند فشل فتح القاعدة المشفّرة:
  ///  1) الملف صريح فعلاً ⇒ نفتحه صريحاً (بيانات المستخدم أولاً).
  ///  2) يوجد أصل صريح محفوظ للاسترداد (`*.plain.bak.*`) ⇒ نعيده ونفتحه.
  ///  3) وإلا ⇒ نرمي الخطأ كما هو (لا نخمّن ولا نحذف).
  Future<Database?> _openAfterEncryptionFailure({
    required Object e,
    required Future<Database> Function() openPlain,
  }) async {
    if (await isPlainSqliteFile(dbPath)) {
      encryptionDegradedReason = 'تعذّر فتح القاعدة المشفّرة ($e) — فُتحت النسخة الأصلية';
      return openPlain();
    }

    final dir = Directory(p.dirname(dbPath));
    final backups = <File>[];
    if (await dir.exists()) {
      await for (final entity in dir.list()) {
        if (entity is File && entity.path.startsWith('$dbPath.plain.bak.')) {
          backups.add(entity);
        }
      }
    }
    backups.sort((a, b) => b.path.compareTo(a.path));
    for (final backup in backups) {
      try {
        final stamp = DateTime.now().microsecondsSinceEpoch;
        await _closeUnlocked();
        await _deleteSidecars(dbPath);
        final broken = File('$dbPath.unopenable.$stamp');
        final live = File(dbPath);
        if (await live.exists()) await live.rename(broken.path);
        await backup.rename(dbPath);
        final db = await openPlain();
        encryptionDegradedReason =
            'تعذّر فتح القاعدة المشفّرة ($e) — استُعيدت النسخة الأصلية المحفوظة '
            '(${p.basename(backup.path)})، والنسخة غير القابلة للفتح محفوظة بجوارها.';
        return db;
      } catch (_) {
        // نجرّب النسخة التالية إن وُجدت.
      }
    }
    return null;
  }

  Future<void> _closeUnlocked() async {
    final db = _db;
    _db = null;
    if (db != null && db.isOpen) {
      // إمهال أي استعلام حصل على المرجع في نفس دورة الحدث وإفراغ طابور sqflite قبل الإغلاق الفعلي
      await Future<void>.delayed(const Duration(milliseconds: 10));
      try {
        if (db.isOpen) {
          await db.transaction((_) async {});
        }
      } catch (_) {}
      if (db.isOpen) {
        await db.close();
      }
    }
  }

  /// مخطط الإصدار الأول — إضافي فقط: كل جدول يُنشأ إن لم يوجد، ولا يُحذف أو يُعدّل شيء
  Future<void> _ensureSchema(Database db) async {
    for (final sql in schemaV1Statements) {
      await db.execute(sql);
    }
  }

  /// كل ما يلزم لفتح قاعدة على أحدث إصدار: v1 إن نقص شيء، ثم إضافات v2.
  /// الاستدعاء آمن ومتكرر: كل خطوة تتحقق من وجودها قبل التنفيذ.
  /// [backfillUuids] صحيح عند إنشاء/ترقية (تغيير إصدار حقيقي)، وخطأ عند الفتح
  /// العادي: عند الفتح نكمل البنية فقط ولا نكتب بيانات، حتى يبقى التصدير
  /// والاسترجاع ثابتين تماماً.
  Future<void> _ensureAll(Database db, {bool backfillUuids = true}) async {
    await _ensureSchema(db);
    await SchemaV2.migrate(db, backfillUuids: backfillUuids);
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
    await db.transaction((txn) async {
      for (final t in ledgerTables) {
        await txn.delete(t);
      }
    });
  }

  /// فحص شامل لسلامة ملف SQLite قبل قبوله أو اعتماده كنسخة أمان
  static Future<void> validateSqliteFile(
    String filePath, {
    bool requireLedgerTables = false,
  }) async {
    final file = File(filePath);
    if (!await file.exists()) {
      throw HesabatiException('ملف قاعدة البيانات غير موجود: $filePath');
    }
    final size = await file.length();
    if (size < 100) {
      throw const HesabatiException('ملف قاعدة البيانات فارغ أو تالف');
    }

    final headerChunks = await file.openRead(0, 16).toList();
    final header = <int>[for (final c in headerChunks) ...c];
    if (header.length < 16 || !_bytesEqual(header, sqliteMagicHeader)) {
      throw const HesabatiException('هذا الملف ليس قاعدة SQLite صالحة');
    }

    // فحص القاعدة عبر نسخة فحص مؤقتة معزولة حتى لا ننشئ ملفات WAL بجانب ملف المستخدم أو نعدله
    final inspectDir = await Directory.systemTemp.createTemp('hesabati_sqlite_check_');
    final inspectPath = p.join(inspectDir.path, 'inspect.db');
    Database? inspectDb;
    try {
      await file.copy(inspectPath);
      inspectDb = await openDatabase(
        inspectPath,
        readOnly: true,
        singleInstance: false,
      );
      final checkRows = await inspectDb.rawQuery('PRAGMA quick_check');
      if (checkRows.isEmpty) {
        throw const HesabatiException('تعذر التحقق من سلامة قاعدة البيانات');
      }
      for (final row in checkRows) {
        final val = row.values.isEmpty ? '' : (row.values.first?.toString().toLowerCase() ?? '');
        if (val != 'ok') {
          throw const HesabatiException('ملف قاعدة البيانات تالف ولا يمكن استرجاعه');
        }
      }

      if (requireLedgerTables) {
        final masterRows = await inspectDb.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        );
        final names = masterRows
            .map((r) => r['name']?.toString() ?? '')
            .where((n) => n.isNotEmpty)
            .toSet();
        if (names.contains('accounts') && !names.any(_coreIdentityTables.contains)) {
          throw const HesabatiException('هذا الملف يخص قاعدة الحسابات وليس دفتر العمليات المالي');
        }
        if (!names.any(_coreIdentityTables.contains)) {
          throw const HesabatiException('ملف SQLite لا يحتوي على جداول دفتر حساباتي');
        }
      }
    } on HesabatiException {
      rethrow;
    } catch (_) {
      throw const HesabatiException('ملف قاعدة البيانات تالف أو غير متوافق');
    } finally {
      try {
        if (inspectDb != null && inspectDb.isOpen) {
          await inspectDb.close();
        }
      } catch (_) {}
      try {
        await inspectDir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// تصدير لقطة SQLite متكاملة تشمل جميع تغييرات WAL على كل إصدارات Android
  /// يجرّب VACUUM INTO أولاً، وإن لم يكن مدعوماً في إصدار SQLite على الهاتف ينفّذ
  /// wal_checkpoint(TRUNCATE) مع إغلاق متسلسل آمن ونسخ ذري ثم فحص PRAGMA quick_check.
  Future<void> exportConsistentSnapshotTo(
    String destPath, {
    bool allowVacuumInto = true,
  }) async {
    if (_samePath(destPath, dbPath)) {
      throw const HesabatiException('لا يمكن التصدير فوق ملف قاعدة البيانات النشط نفسه');
    }

    _lifecycleOps++;
    try {
      await _synchronized<void>(() async {
        final destDir = Directory(p.dirname(destPath));
        await destDir.create(recursive: true);
        final stamp = DateTime.now().microsecondsSinceEpoch;
        final tmpPath = '$destPath.tmp.$stamp';

        try {
          final db = await _openUnlocked();
          var exportedViaVacuum = false;

          if (allowVacuumInto) {
            try {
              final existingTmp = File(tmpPath);
              if (await existingTmp.exists()) {
                await existingTmp.delete();
              }
              final escaped = tmpPath.replaceAll("'", "''");
              await db.execute("VACUUM INTO '$escaped'");
              await validateSqliteFile(tmpPath, requireLedgerTables: true);
              exportedViaVacuum = true;
            } catch (_) {
              exportedViaVacuum = false;
              final partial = File(tmpPath);
              if (await partial.exists()) {
                try {
                  await partial.delete();
                } catch (_) {}
              }
            }
          }

          if (!exportedViaVacuum) {
            // مسار متوافق مع جميع أجهزة Android: تفريغ WAL ثم إغلاق الاتصال لدفع كل الإطارات للملف الرئيسي
            try {
              await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
            } catch (_) {}
            await _closeUnlocked();

            final source = File(dbPath);
            if (!await source.exists()) {
              throw const HesabatiException('قاعدة البيانات غير موجودة بعد');
            }
            await source.copy(tmpPath);
            await validateSqliteFile(tmpPath, requireLedgerTables: true);
          }

          await _moveReplace(tmpPath, destPath);
        } finally {
          final leftover = File(tmpPath);
          if (await leftover.exists()) {
            try {
              await leftover.delete();
            } catch (_) {}
          }
        }
      });
    } finally {
      _lifecycleOps--;
    }
  }

  /// استبدال ملف القاعدة بملف آخر بعد التحقق من سلامته مع حماية كاملة وتراجع تلقائي عند الفشل
  Future<void> replaceWithFile(String sourcePath) async {
    if (_samePath(sourcePath, dbPath)) {
      throw const HesabatiException('لا يمكن استبدال قاعدة البيانات بنفس المسار النشط');
    }

    // 1) التحقق الكامل من الملف الجديد قبل لمس القاعدة الحالية
    await validateSqliteFile(sourcePath, requireLedgerTables: true);

    _lifecycleOps++;
    try {
      await _synchronized<void>(() async {
        final dir = Directory(p.dirname(dbPath));
        await dir.create(recursive: true);
        final stamp = DateTime.now().microsecondsSinceEpoch;
        final incomingTmp = '$dbPath.incoming.$stamp.tmp';
        final rollbackTmp = '$dbPath.rollback.$stamp.tmp';
        var hadOriginal = false;

        try {
          await File(sourcePath).copy(incomingTmp);

          // 2) إغلاق الاتصال الحالي بأمان لدفع أي WAL قائم في القاعدة الأصلية قبل أخذ نسخة التراجع
          try {
            if (_db != null && _db!.isOpen) {
              await _db!.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
            }
          } catch (_) {}
          await _closeUnlocked();

          final liveFile = File(dbPath);
          if (await liveFile.exists() && await liveFile.length() > 0) {
            await liveFile.copy(rollbackTmp);
            hadOriginal = true;
          }

          await _deleteSidecars(dbPath);
          await _moveReplace(incomingTmp, dbPath);

          // 2.5) القاعدة المستوردة صريحة دائماً (نسخ المستخدم)؛ إن كان التشفير
          // مفعّلاً نشرّفها الآن قبل الفتح، ونحذف الأصل الصريح (توجد نسخة أمان
          // أُخذت قبل الاسترجاع، فلا حاجة لنسخة صريحة إضافية).
          final key = encryptionPassword;
          if (key != null) {
            final enc = await DbMigrator(open: _openRaw).encryptInPlace(
              dbPath,
              key: key,
              keepRecoveryCopy: false,
            );
            if (!enc.migrated) {
              throw HesabatiException(
                'تعذّر تشفير النسخة المسترجعة: ${enc.error ?? 'سبب غير معروف'}',
              );
            }
          }

          // 3) فتح القاعدة المستبدلة لتطبيق أي جداول إضافية ناقصة (مثل home_goods للنسخ القديمة) والتأكد من سلامتها
          try {
            final opened = await _openUnlocked();
            final check = await opened.rawQuery('PRAGMA quick_check');
            final ok = check.isNotEmpty &&
                check.every((r) => (r.values.first?.toString().toLowerCase() ?? '') == 'ok');
            if (!ok) {
              throw const HesabatiException('فشل فحص سلامة القاعدة بعد الاستبدال');
            }
          } catch (e) {
            await _closeUnlocked();
            await _deleteSidecars(dbPath);
            if (hadOriginal && await File(rollbackTmp).exists()) {
              await _moveReplace(rollbackTmp, dbPath);
              await _openUnlocked();
            }
            if (e is HesabatiException) rethrow;
            throw HesabatiException('تعذر تفعيل النسخة المسترجعة وتم الحفاظ على القاعدة الأصلية: $e');
          }
        } finally {
          for (final tmp in [incomingTmp, rollbackTmp]) {
            final f = File(tmp);
            if (await f.exists()) {
              try {
                await f.delete();
              } catch (_) {}
            }
          }
        }
      });
    } finally {
      _lifecycleOps--;
    }
  }

  Future<void> close() async {
    _lifecycleOps++;
    try {
      await _synchronized<void>(() async {
        await _closeUnlocked();
      });
    } finally {
      _lifecycleOps--;
    }
  }

  static Future<void> _deleteSidecars(String baseDbPath) async {
    for (final suffix in ['-wal', '-shm', '-journal']) {
      final side = File('$baseDbPath$suffix');
      if (await side.exists()) {
        await side.delete();
      }
    }
  }

  static Future<void> _moveReplace(String fromPath, String toPath) async {
    final from = File(fromPath);
    final to = File(toPath);
    try {
      if (await to.exists()) {
        await to.delete();
      }
      await from.rename(toPath);
    } on FileSystemException {
      await from.copy(toPath);
      if (await from.exists()) {
        await from.delete();
      }
    }
  }

  static bool _samePath(String a, String b) =>
      p.normalize(p.absolute(a)) == p.normalize(p.absolute(b));

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
