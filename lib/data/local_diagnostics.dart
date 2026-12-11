import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// تقرير تشخيصي محلي — **قراءة فقط**.
///
/// الغرض: تحديد الحساب المحلي والبيانات والمفاتيح الحقيقية *قبل* إصلاح الدخول،
/// دون فتح الحساب ودون تجاوز أي حماية. لا يُصدر هذا التقرير أي سرّ:
/// لا PIN، ولا كلمة مرور، ولا مفتاح، ولا تجزئة، ولا Recovery Key، ولا مبالغ.
class LocalDiagnostics {
  const LocalDiagnostics._();

  static const List<String> financialTables = <String>[
    'shop_days',
    'shop_expenses',
    'shop_goods',
    'home_income',
    'home_expenses',
    'home_purchases',
    'home_goods',
    'transfers',
    'openings',
    'money_shadow',
  ];

  /// مقنّع بريد: `j***@gmail.com`
  static String maskEmail(String? email) {
    final e = (email ?? '').trim();
    if (e.isEmpty || !e.contains('@')) return 'لا يوجد';
    final at = e.indexOf('@');
    final head = e.substring(0, at);
    final tail = e.substring(at);
    final keep = head.isEmpty ? '' : head.substring(0, 1);
    return '$keep***$tail';
  }

  /// مختصر مُعرّف: أول 8 خانات فقط.
  static String shortId(String? value) {
    final v = (value ?? '').trim();
    if (v.isEmpty) return 'لا يوجد';
    return v.length <= 8 ? v : '${v.substring(0, 8)}…';
  }


  /// مسح **قراءة فقط** للقرص: يبحث عن أي نسخة أقدم من قاعدة Hesabati
  /// (قواعد بيانات، لقطات أمان، نسخ احتياطية) ويعدّ أنواع السجلات فقط.
  /// لا يفتح حساباً ولا يكتب ولا يحذف ولا يدمج.
  static Future<String> scanFiles(String appDir) async {
    final b = StringBuffer();
    final dirs = <String>[appDir];
    try {
      final d = await getApplicationDocumentsDirectory();
      if (!dirs.contains(d.path)) dirs.add(d.path);
    } catch (_) {}
    try {
      final d = await getExternalStorageDirectory();
      if (d != null && !dirs.contains(d.path)) dirs.add(d.path);
    } catch (_) {}
    for (final guess in <String>[
      '/storage/emulated/0/Download',
      '/storage/emulated/0/Documents',
    ]) {
      if (!dirs.contains(guess)) dirs.add(guess);
    }

    const exts = <String>{'.db', '.sqlite', '.sqlite3', '.bak', '.json'};
    var found = 0;
    b.writeln('8) مسح الملفات (قراءة فقط):');

    for (final d in dirs) {
      List<FileSystemEntity> entries;
      try {
        final directory = Directory(d);
        if (!await directory.exists()) continue;
        entries = await directory.list(followLinks: false).toList();
      } catch (_) {
        b.writeln('   • $d — غير قابل للقراءة (صلاحية)');
        continue;
      }
      var inDir = 0;
      for (final e in entries) {
        if (e is! File) continue;
        final name = p.basename(e.path);
        final ext = p.extension(name).toLowerCase();
        if (!exts.contains(ext)) continue;
        if (ext == '.json' && !name.toLowerCase().startsWith('hesabati')) continue;
        try {
          final stat = await e.stat();
          final kb = (stat.size / 1024).toStringAsFixed(1);
          final when = stat.modified.toIso8601String().substring(0, 16).replaceFirst('T', ' ');
          var detail = '';
          if (ext == '.db' || ext == '.sqlite' || ext == '.sqlite3') {
            detail = await _describeDb(e.path);
          }
          b.writeln('   • [$d] $name · $kb ك.ب · $when$detail');
          found++;
          inDir++;
        } catch (_) {}
      }
      if (inDir == 0) b.writeln('   • $d — لا ملفات مطابقة');
    }

    if (found == 0) {
      b.writeln('   لم يُعثر على أي قاعدة أو نسخة احتياطية في المسارات المتاحة للتطبيق.');
      b.writeln('   المسارات المفحوصة: ${dirs.join(" | ")}');
    }
    return b.toString();
  }

  /// هل الملف قاعدة SQLite صريحة؟ (المشفّرة لا تحمل الترويسة)
  static Future<bool> _isPlainSqlite(String path) async {
    try {
      final f = File(path);
      if (!await f.exists() || await f.length() < 16) return false;
      final handle = await f.open();
      try {
        final head = await handle.read(16);
        const magic = <int>[
          0x53, 0x51, 0x4C, 0x69, 0x74, 0x65, 0x20, 0x66, 0x6F, 0x72, 0x6D, 0x61, 0x74, 0x20, 0x33, 0x00,
        ];
        if (head.length < magic.length) return false;
        for (var i = 0; i < magic.length; i++) {
          if (head[i] != magic[i]) return false;
        }
        return true;
      } finally {
        await handle.close();
      }
    } catch (_) {
      return false;
    }
  }

  /// يعدّ الجداول والسجلات داخل ملف قاعدة، بلا أي قيمة مالية.
  static Future<String> _describeDb(String path) async {
    Database? db;
    try {
      // قاعدة مشفّرة (SQLCipher) لا تُفتح هنا إطلاقاً: التشخيص لا يملك المفتاح،
      // ومحاولة الفتح الصريح كانت ستعطي خطأ مضلّلاً.
      if (!await _isPlainSqlite(path)) {
        return '$path\n   قاعدة مشفّرة (SQLCipher) — لا تُقرأ في التشخيص بلا مفتاح.';
      }
      db = await openDatabase(path, readOnly: true, singleInstance: false);
      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
      );
      final names = tables.map((r) => r['name'].toString()).toSet();
      var accounts = 0;
      if (names.contains('accounts')) {
        final r = await db.rawQuery('SELECT COUNT(*) c FROM accounts');
        accounts = (r.first['c'] as num?)?.toInt() ?? 0;
      }
      final parts = <String>[];
      for (final t in financialTables) {
        if (!names.contains(t)) continue;
        final r = await db.rawQuery('SELECT COUNT(*) c FROM $t');
        final c = (r.first['c'] as num?)?.toInt() ?? 0;
        if (c > 0) parts.add('$t=$c');
      }
      final ops = <String>[];
      for (final t in <String>['_ops', '_history', 'op']) {
        if (!names.contains(t)) continue;
        final r = await db.rawQuery('SELECT COUNT(*) c FROM "$t"');
        final c = (r.first['c'] as num?)?.toInt() ?? 0;
        if (c > 0) ops.add('$t=$c');
      }
      final bits = <String>[];
      if (accounts > 0) bits.add('حسابات=$accounts');
      if (parts.isNotEmpty) bits.add('مالي: ${parts.join(",")}');
      if (ops.isNotEmpty) bits.add('سجل: ${ops.join(",")}');
      if (bits.isEmpty) bits.add('لا سجلات مالية');
      return ' · ${bits.join(" · ")}';
    } catch (err) {
      return ' · غير قابل للقراءة';
    } finally {
      try {
        await db?.close();
      } catch (_) {}
    }
  }

  static Future<int?> _count(Database db, String sql, [List<Object?>? args]) async {
    try {
      final rows = await db.rawQuery(sql, args);
      if (rows.isEmpty) return 0;
      final v = rows.first.values.first;
      return v is int ? v : int.tryParse('$v');
    } catch (_) {
      return null; // الجدول غير موجود في هذه النسخة — لا نعتبره خطأ
    }
  }

  static Future<bool> _hasColumn(Database db, String table, String column) async {
    try {
      final rows = await db.rawQuery('PRAGMA table_info($table)');
      return rows.any((r) => (r['name']?.toString() ?? '') == column);
    } catch (_) {
      return false;
    }
  }

  /// يُبنى التقرير نصياً ليعرض في شاشة «تأكيد الملكية» بلا أي عملية كتابة.
  static Future<String> report(
    Database db, {
    required bool isLegacyHash,
    String appDir = '',
  }) async {
    final b = StringBuffer();

    // 1) الحساب المحلي
    int? accountId;
    String? createdAt;
    String? phoneTail;
    try {
      final rows = await db.rawQuery(
        'SELECT id, phone, created_at FROM accounts ORDER BY id LIMIT 1',
      );
      if (rows.isEmpty) {
        b.writeln('1) الحساب المحلي: غير موجود');
      } else {
        final r = rows.first;
        accountId = (r['id'] as num?)?.toInt();
        createdAt = r['created_at']?.toString();
        final phone = (r['phone'] ?? '').toString();
        if (phone.length >= 3) phoneTail = phone.substring(phone.length - 3);
        b.writeln('1) الحساب المحلي: موجود · مرجع #$accountId · '
            'هاتف ينتهي بـ***$phoneTail · أُنشئ ${createdAt ?? "—"}');
      }
    } catch (e) {
      b.writeln('1) الحساب المحلي: تعذّرت القراءة');
    }

    // 2) تجزئة PIN: النوع فقط
    b.writeln('2) تجزئة PIN: ${isLegacyHash ? "نمط قديم (لا تحمل معلومة عن الرمز)" : "نمط حديث (PBKDF2 مع الرمز)"}');

    // 3) MK المحلي والبيانات المشفرة
    int? cipherOps = await _count(db, 'SELECT COUNT(*) FROM _ops WHERE ciphertext IS NOT NULL');
    int? opsTotal = await _count(db, 'SELECT COUNT(*) FROM _ops');
    final mkKeys = <String>[];
    try {
      final rows = await db.rawQuery(
        "SELECT key FROM meta WHERE key LIKE '%mk%' OR key LIKE '%key%'",
      );
      for (final r in rows) {
        mkKeys.add(r['key'].toString());
      }
    } catch (_) {}
    b.writeln('3) MK محلي: ${mkKeys.isEmpty ? "لا توجد إشارة إلى مفتاح رئيسي محلي في meta" : "توجد مدخلات مفتاح (${mkKeys.length}) بأسماء محجوبة"}'
        ' · عمليات مشفّرة محلياً: ${cipherOps ?? "—"} من ${opsTotal ?? "—"}');

    // 4) Gmail المرتبط محلياً
    String email = 'لا يوجد';
    if (await _hasColumn(db, 'accounts', 'cloud_login_email')) {
      try {
        final rows = await db.rawQuery('SELECT cloud_login_email FROM accounts ORDER BY id LIMIT 1');
        if (rows.isNotEmpty) email = maskEmail(rows.first['cloud_login_email']?.toString());
      } catch (_) {}
    }
    b.writeln('4) Gmail مرتبط محلياً: $email');

    // 5) Supabase user_id المحفوظ محلياً
    String uid = 'لا يوجد';
    if (await _hasColumn(db, 'accounts', 'cloud_user_id')) {
      try {
        final rows = await db.rawQuery('SELECT cloud_user_id FROM accounts ORDER BY id LIMIT 1');
        if (rows.isNotEmpty) uid = shortId(rows.first['cloud_user_id']?.toString());
      } catch (_) {}
    }
    b.writeln('5) Supabase user_id محفوظ: $uid');

    // 6) عدد السجلات المالية حسب النوع (بلا مبالغ)
    final parts = <String>[];
    for (final t in financialTables) {
      final c = await _count(db, 'SELECT COUNT(*) FROM $t');
      if (c != null && c > 0) parts.add('$t: $c');
    }
    b.writeln('6) السجلات المالية في قاعدة الحسابات: ${parts.isEmpty ? "لا توجد" : parts.join(" · ")}'
        '  (البيانات المالية الحقيقية تعيش في ملفات hesabati_user_*.db — انظر البند 8)');

    // 7) النسخ الاحتياطي والمزامنة
    final syncParts = <String>[];
    try {
      final rows = await db.rawQuery('SELECT key, value, updated_at FROM _sync_state ORDER BY key LIMIT 12');
      for (final r in rows) {
        final k = r['key'].toString();
        if (k.contains('token') || k.contains('secret') || k.contains('key')) continue;
        syncParts.add('$k=${r['value']}');
      }
    } catch (_) {}
    int? pending = await _count(db, "SELECT COUNT(*) FROM _ops WHERE state = 'pending'");
    // ignore: unused_local_variable
    final historyCount = await _count(db, 'SELECT COUNT(*) FROM _history');
    b.writeln('7) المزامنة: ${syncParts.isEmpty ? "لا حالة مزامنة مسجلة" : syncParts.join(" · ")}'
        ' · عمليات معلّقة: ${pending ?? "—"}');
    b.writeln('   سجل التعديلات المحلي: ${historyCount ?? "—"} مدخلاً');

    b.write(await scanFiles(appDir));

    if (accountId != null) {
      b.writeln('');
      b.writeln('الخلاصة: هذا التقرير قراءة فقط. لم يُفتح الحساب ولم يُغيَّر أي شيء.');
    }
    return b.toString();
  }
}
