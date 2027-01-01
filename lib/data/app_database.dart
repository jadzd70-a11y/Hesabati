import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;

import '../core/ids.dart';
import '../sync/op_log.dart';
import '../sync/op_recorder.dart';
import 'db_migrator.dart';
import 'encrypted_open.dart';
import 'schema_v1.dart';
import 'schema_v2.dart';
import 'schema_v3.dart';
import 'schema_v4.dart';
import 'schema_v5.dart';
import 'schema_v6.dart';
import 'schema_v7.dart';
import 'schema_v8.dart';
import 'schema_v9.dart';
import 'schema_v10.dart';
import 'schema_v11.dart';
import 'schema_v12.dart';
import 'schema_v13.dart';
import 'schema_v14.dart';
import 'schema_v15.dart';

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
  static const int schemaVersion = SchemaV15.version;

  /// جداول المزامنة المساعدة (v2) — ليست جداول مالية ولا تدخل في أي حساب أو تقرير،
  /// ولا تُمسح مع `wipeAll` في هذه المرحلة حفاظاً على عدم تغيير السلوك.
  static const List<String> syncTables = SchemaV2.syncTables;

  /// جداول صفحات المالك الأساسية (v3) — مستقلة تماماً: لا تدخل في أي رصيد أو
  /// ربح أو تقرير مالي، ولا تُمسح عند التصفير المالي.
  static const List<String> ownerTables = SchemaV3.ownerTables;

  /// كل جداول بيانات المالك (بما أُضيف بعد v3) بالترتيب الآمن للاسترجاع.
  /// التصفير المالي لا يمسّها؛ النسخ الاحتياطي JSON يستخدمها كاملة.
  static const List<String> ownerDataTables = <String>[
    'plate_jobs',
    'plate_payments',
    'goods_categories',
    'goods_items',
    'goods_images',
    'goods_stock_moves',
    'plate_materials',
    'plate_logos',
    'plate_brands',
    'cage_types',
    'goods_suppliers',
    'plate_types',
  ];

  /// إعدادات/حالات محلية مرتبطة بالمحل. تدخل النسخة الاحتياطية كي لا يعود
  /// المستخدم إلى تاريخ محل قديم أو يفقد أيام التوقف بعد إعادة التثبيت.
  static const List<String> localStateTables = <String>[
    'shop_date_settings',
    'shop_stop_days',
    'lacis_pending_days',
  ];

  /// جداول النسخ الاحتياطي/الاسترجاع: الدفتر المالي + كل بيانات المالك +
  /// إعدادات المحل المحلية. جداول المزامنة الداخلية (`_ops`, `_history`,
  /// `_sync_state`) ومظلّة النقد لا تُنسخ في JSON.
  /// (التصفير المالي يستخدم `ledgerTables` وحدها ⇒ بيانات المالك تبقى.)
  static const List<String> backupTables = <String>[
    ...ledgerTables,
    ...ownerDataTables,
    ...localStateTables,
  ];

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

  /// نسخ الاسترداد الصريحة الموجودة على القرص (نسخ ما قبل الترحيل + نسخ الأمان).
  /// تُعرض للمستخدم كي يقرر حذفها — لا تُحذف تلقائياً أبداً.
  Future<List<String>> plainRecoveryCopies() async {
    final out = <String>[];
    final dir = Directory(p.dirname(dbPath));
    if (!await dir.exists()) return out;
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.startsWith('$dbPath.plain.bak.')) {
        out.add(entity.path);
      }
    }
    final safetyDir = Directory(p.join(p.dirname(dbPath), 'safety_backups'));
    if (await safetyDir.exists()) {
      await for (final entity in safetyDir.list()) {
        if (entity is File && (entity.path.endsWith('.db') || entity.path.endsWith('.sqlite'))) {
          out.add(entity.path);
        }
      }
    }
    out.sort();
    return out;
  }

  /// يحذف نسخ الاسترداد الصريحة بعد موافقة صريحة من المستخدم، ويسجّل الحذف.
  Future<int> deletePlainRecoveryCopies() async {
    var deleted = 0;
    for (final path in await plainRecoveryCopies()) {
      if (_samePath(path, dbPath)) continue; // حماية مطلقة للقاعدة النشطة
      try {
        await File(path).delete();
        deleted++;
      } catch (_) {}
    }
    if (deleted > 0) {
      final db = await database;
      await audit(db, 'meta', 'delete_plain_recovery', '$deleted files');
    }
    return deleted;
  }

  /// فتح خام بلا مخطط — يستخدمه المُهاجِر فقط (مصدر صريح / هدف مشفّر).
  static Future<Database> _openRaw(String path, String? password) {
    if (password == null) return openDatabase(path);
    return sqlcipher.openDatabase(path, password: password);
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

    final outcome = await EncryptedOpen.open(
      path: dbPath,
      password: encryptionPassword,
      openPlainLive: openPlain,
      openCipherLive: openCipher,
      rawOpen: _openRaw,
    );
    encryptionDegradedReason = outcome.degradedReason;
    _db = outcome.db;
    return outcome.db;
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
    await SchemaV3.migrate(db);
    await SchemaV4.migrate(db);
    await SchemaV5.migrate(db);
    await SchemaV6.migrate(db);
    await SchemaV7.migrate(db);
    await SchemaV8.migrate(db);
    await SchemaV9.migrate(db);
    await SchemaV10.migrate(db);
    await SchemaV11.migrate(db);
    await SchemaV12.migrate(db);
    await SchemaV13.migrate(db);
    await SchemaV14.migrate(db);
    await SchemaV15.migrate(db);
  }

  /// كاتب سجل التدقيق للمزامنة (ساعة HLC تُهيَّأ عند أول استخدام).
  final OpRecorder _auditRecorder = OpRecorder();

  /// هل يُزامَن سجل النشاط؟ الافتراضي **لا**، كي تبقى الحسابات المحلية
  /// وأدوات الاختبار بلا عمليات إضافية. يُفعّله منسّق المزامنة عند الربط
  /// بالسحابة (`SyncCoordinator`) — أي في التطبيق الفعلي فقط.
  bool syncAudit = false;

  /// جدول التدقيق — كل عملية مالية تترك أثراً.
  ///
  /// يُسجَّل الحدث أيضاً كعملية مزامنة (`audit_log`) كي ينجو سجل النشاط من
  /// إعادة التثبيت والاسترجاع على جهاز آخر. [syncOp] خطأ للأحداث المحلية
  /// البحتة (استرجاع نسخة، إصلاحات داخلية) كي لا تنتقل بين الأجهزة.
  Future<void> audit(
    DatabaseExecutor db,
    String entity,
    String action,
    String? details, {
    bool syncOp = true,
  }) async {
    final createdAt = DateTime.now().toIso8601String();
    final uid = uuidV4();
    final row = <String, Object?>{
      'uuid': uid,
      'entity': entity,
      'action': action,
      'details': details,
      'created_at': createdAt,
    };
    await db.insert('audit_log', row);
    if (!syncOp || !syncAudit) return;
    try {
      await _auditRecorder.record(
        db,
        entity: 'audit_log',
        entityKey: uid,
        type: OpType.insert,
        after: row,
      );
    } catch (_) {
      // قاعدة بلا جداول مزامنة (حساب قديم/اختبار): الحدث يبقى محلياً فقط.
    }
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
          final encryptedAtRest = await _fileIsEncryptedAtRest();

          // قاعدة مشفّرة على القرص (SQLCipher): لا VACUUM INTO ولا نسخ بايتات —
          // كلاهما يُنتج ملفاً مشفّراً لا يمكن التحقق منه كـSQLite، وهو سبب رسالة
          // «هذا الملف ليس قاعدة SQLite صالحة». الحل: نسخة صريحة عبر الاتصال نفسه.
          if (encryptedAtRest) {
            try {
              await exportPlainSnapshotFrom(db, tmpPath);
              await validateSqliteFile(tmpPath, requireLedgerTables: true);
              exportedViaVacuum = true;
            } catch (e) {
              final partial = File(tmpPath);
              if (await partial.exists()) {
                try {
                  await partial.delete();
                } catch (_) {}
              }
              throw HesabatiException(
                'تعذّر إنشاء نسخة صريحة من قاعدة البيانات المشفّرة: $e',
              );
            }
          }

          if (!exportedViaVacuum && allowVacuumInto && !encryptedAtRest) {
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
            // المسار التالي صالح للقواعد الصريحة فقط: نسخ ملف مشفّر بايتاً بايت
            // ينتج نسخة لا تُفتح ولا تُسترجع؛ لذلك يُمنع صراحةً.
            if (encryptedAtRest) {
              throw const HesabatiException(
                'قاعدة البيانات مشفّرة: تعذّر إنتاج نسخة صريحة قابلة للاسترجاع',
              );
            }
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

  /// عدد السجلات لكل جدول في الدفتر — يُستخدم للتحقق الفعلي بعد الاسترجاع
  /// وللتحقق من التراجع. جداول غير موجودة تُحسب صفراً بدل رمي استثناء.
  static Future<Map<String, int>> countLedgerTables(DatabaseExecutor db) async {
    final existing = <String>{};
    for (final row in await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    )) {
      final name = row['name'] as String?;
      if (name != null) existing.add(name);
    }
    final counts = <String, int>{};
    for (final table in backupTables) {
      if (!existing.contains(table)) {
        counts[table] = 0;
        continue;
      }
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM "$table"');
      counts[table] = rows.isEmpty ? 0 : ((rows.first['c'] as num?) ?? 0).toInt();
    }
    return counts;
  }

  /// عدد السجلات لكل جدول في القاعدة النشطة الآن.
  Future<Map<String, int>> tableCounts() async {
    return countLedgerTables(await database);
  }

  /// عدد السجلات لكل جدول داخل ملف نسخة صريح (يُفتح للقراءة فقط ثم يُغلق).
  static Future<Map<String, int>> tableCountsOfFile(String path) async {
    final db = await openDatabase(path, readOnly: true, singleInstance: false);
    try {
      return await countLedgerTables(db);
    } finally {
      await db.close();
    }
  }

  /// هل الملف الحالي على القرص مشفّر (ليس ترويسة SQLite صريحة)؟
  ///
  /// يُستخدم لمنع تصدير/نسخ ملف مشفّر كما هو، لأن أي فحص SQLite سيفشل عليه.
  Future<bool> _fileIsEncryptedAtRest() async {
    final file = File(dbPath);
    if (!await file.exists() || await file.length() < 16) return false;
    return !(await isPlainSqliteFile(dbPath));
  }

  /// إنشاء نسخة **صريحة** (غير مشفّرة) من قاعدة مفتوحة — تعمل سواء كانت القاعدة
  /// الأم مشفّرة (SQLCipher) أم صريحة، لأن النسخ يمرّ عبر الاتصال نفسه (صفوفاً
  /// وجدولاً جدولاً) لا عبر نسخ الملف.
  ///
  /// بعد النسخ يُتحقّق من عدد صفوف كل جدول في المصدر والهدف، ثم تُضبط
  /// `user_version` كي يبقى إصدار المخطط معروفاً عند الاسترجاع.
  static Future<void> exportPlainSnapshotFrom(
    Database src,
    String destPath,
  ) async {
    final dest = File(destPath);
    for (final suffix in <String>['', '-wal', '-shm', '-journal']) {
      final f = File('$destPath$suffix');
      if (await f.exists()) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    if (await dest.exists()) {
      try {
        await dest.delete();
      } catch (_) {}
    }

    Database? dst;
    try {
      dst = await openDatabase(destPath);
      final schemaRows = await src.rawQuery(
        'SELECT type, name, sql FROM sqlite_master '
        "WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' "
        "ORDER BY CASE type WHEN 'table' THEN 0 ELSE 1 END",
      );

      await dst.transaction((txn) async {
        for (final row in schemaRows) {
          final sql = (row['sql'] as String?)?.trim() ?? '';
          if (sql.isEmpty) continue;
          await txn.execute(sql);
        }
        for (final row in schemaRows) {
          if ((row['type'] as String?) != 'table') continue;
          final name = row['name'] as String;
          final rows = await src.query(name);
          for (final r in rows) {
            await txn.insert(name, r);
          }
        }
      });

      // التحقق: لا صف مفقود في أي جدول
      for (final row in schemaRows) {
        if ((row['type'] as String?) != 'table') continue;
        final name = row['name'] as String;
        final srcCount = await _countRows(src, name);
        final dstCount = await _countRows(dst, name);
        if (srcCount != dstCount) {
          throw HesabatiException('نسخ الصفوف غير مكتمل في الجدول $name ($srcCount != $dstCount)');
        }
      }

      final versionRows = await src.rawQuery('PRAGMA user_version');
      final userVersion = versionRows.isEmpty
          ? 0
          : ((versionRows.first.values.first as num?) ?? 0).toInt();
      await dst.execute('PRAGMA user_version = $userVersion');
    } finally {
      await dst?.close();
      for (final suffix in <String>['-wal', '-shm', '-journal']) {
        final f = File('$destPath$suffix');
        if (await f.exists()) {
          try {
            await f.delete();
          } catch (_) {}
        }
      }
    }
  }

  static Future<int> _countRows(Database db, String table) async {
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM "$table"');
    if (rows.isEmpty) return 0;
    return ((rows.first['c'] as num?) ?? 0).toInt();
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
