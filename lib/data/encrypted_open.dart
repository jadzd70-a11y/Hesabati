/// سياسة **واحدة** لفتح أي قاعدة بيانات محلية، مشفّرة أو لا.
///
/// الغرض: لا يوجد مسار في التطبيق يفتح قاعدة صريحة «بالصدفة»، ولا مسار يخلق
/// قاعدة فارغة مكان قاعدة مشفّرة لا يُفتح مفتاحها. القواعد:
///
///  1. مفتاح موجود + ملف صريح  ⇒ ترحيل موثّق (`DbMigrator`) ثم فتح مشفّر.
///  2. مفتاح موجود + ملف مشفّر  ⇒ فتح مشفّر؛ وإن فشل ⇒ العودة لنسخة الاسترداد
///     الصريحة إن وُجدت (بيانات المستخدم أولاً) مع سبب ظاهر.
///  3. بلا مفتاح + ملف صريح     ⇒ فتح صريح (اختبارات/سطح مكتب/جهاز بلا Keystore).
///  4. بلا مفتاح + ملف غير صريح ⇒ **لا يُفتح صريحاً أبداً**؛ تُجرَّب نسخة
///     الاسترداد، وإلا يُرمى خطأ واضح. الملف الأصلي لا يُمسّ ولا يُستبدل بقاعدة
///     فارغة.
library;

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart' show Database;

import 'db_migrator.dart';

class EncryptedOpenException implements Exception {
  final String message;
  const EncryptedOpenException(this.message);
  @override
  String toString() => message;
}

/// نتيجة الفتح: القاعدة + سبب التدهور إن وُجد (للإعراض في الواجهة).
class OpenOutcome {
  const OpenOutcome(this.db, {this.degradedReason, this.recoveredFrom});

  final Database db;
  final String? degradedReason;
  final String? recoveredFrom;
}

class EncryptedOpen {
  const EncryptedOpen._();

  /// يفتح قاعدة على `path` وفق السياسة أعلاه.
  ///
  /// - [openPlainLive]: يفتح `path` صريحاً **مع** مخطط التطبيق ودوال الفتح.
  /// - [openCipherLive]: يفتح `path` مشفّراً بنفس المخطط.
  /// - [rawOpen]: فتح خام بلا مخطط (يستخدمه الترحيل فقط).
  static Future<OpenOutcome> open({
    required String path,
    required String? password,
    required Future<Database> Function() openPlainLive,
    required Future<Database> Function(String password) openCipherLive,
    required DbOpen rawOpen,
  }) async {
    final file = File(path);
    final exists = await file.exists() && await file.length() > 0;
    final plain = exists ? await isPlainSqliteFile(path) : false;

    // 3) بلا مفتاح وملف صريح (أو غير موجود): فتح عادي.
    if (password == null) {
      if (exists && !plain) {
        final recovered = await _recoverFromBackup(path, rawOpen);
        if (recovered != null) {
          return OpenOutcome(
            recovered.db,
            degradedReason: 'تعذّر فتح مفتاح قاعدة البيانات على هذا الجهاز — '
                'فُتحت نسخة الاسترداد ${p.basename(recovered.from)}. '
                'النسخة المشفّرة محفوظة بجوارها ولم تُحذف.',
            recoveredFrom: recovered.from,
          );
        }
        throw const EncryptedOpenException(
          'قاعدة بياناتك مشفّرة، ومفتاحها غير متاح على هذا الجهاز. '
          'لم يُحذف شيء ولم تُنشأ قاعدة فارغة. '
          'الحل: استعادة الحساب من السحابة أو من نسخة احتياطية.',
        );
      }
      return OpenOutcome(await openPlainLive());
    }

    // 1) مفتاح + ملف صريح: ترحيل موثّق (يحفظ نسخة استرداد داخل المُهاجِر).
    if (exists && plain) {
      final migration = await DbMigrator(open: rawOpen).encryptInPlace(
        path,
        key: password,
        keepRecoveryCopy: true,
      );
      if (!migration.migrated) {
        // فشل الترحيل: الأصل سليم، فنفتحه بدل منع المستخدم من بياناته.
        return OpenOutcome(
          await openPlainLive(),
          degradedReason: 'تعذّر تشفير القاعدة (${migration.error}) — '
              'استمر العمل على النسخة الأصلية غير المشفّرة',
        );
      }
    }

    // 2) مفتاح + ملف مشفّر (أو جديد): فتح مشفّر مع خطة نجاة.
    try {
      return OpenOutcome(await openCipherLive(password));
    } catch (e) {
      final recovered = await _recoverFromBackup(path, rawOpen);
      if (recovered == null) rethrow;
      return OpenOutcome(
        recovered.db,
        degradedReason: 'تعذّر فتح القاعدة المشفّرة ($e) — '
            'استُعيدت نسخة الاسترداد ${p.basename(recovered.from)}، '
            'والنسخة غير القابلة للفتح محفوظة بجوارها.',
        recoveredFrom: recovered.from,
      );
    }
  }

  /// يجرّب أحدث نسخة استرداد `*.plain.bak.*` بجوار القاعدة.
  ///
  /// ترتيب الأمان: تُنقل القاعدة غير القابلة للفتح إلى `*.unopenable.<ts>`
  /// (لا تُحذف)، ثم تُنقل نسخة الاسترداد إلى مكان القاعدة وتُفتح صريحاً.
  static Future<({Database db, String from})?> _recoverFromBackup(
    String path,
    DbOpen rawOpen,
  ) async {
    final dir = Directory(p.dirname(path));
    if (!await dir.exists()) return null;

    final candidates = <File>[];
    await for (final entity in dir.list()) {
      if (entity is File && entity.path.startsWith('$path.plain.bak.')) {
        candidates.add(entity);
      }
    }
    candidates.sort((a, b) => b.path.compareTo(a.path));

    for (final backup in candidates) {
      final stamp = DateTime.now().microsecondsSinceEpoch;
      final parked = '$path.unopenable.$stamp';
      try {
        // تحقّق أولاً أن النسخة تُفتح فعلاً قبل لمس الملف الحالي.
        final probe = await rawOpen(backup.path, null);
        await probe.close();

        await _deleteSidecars(path);
        final live = File(path);
        if (await live.exists()) await live.rename(parked);
        await backup.rename(path);
        final db = await rawOpen(path, null);
        return (db: db, from: backup.path);
      } catch (_) {
        // فشل: نعيد ما أخذناه إن أمكن، ونجرّب التالي.
        try {
          if (await File(parked).exists() && !await File(path).exists()) {
            await File(parked).rename(path);
          }
        } catch (_) {}
      }
    }
    return null;
  }

  static Future<void> _deleteSidecars(String base) async {
    for (final suffix in <String>['-wal', '-shm', '-journal']) {
      final side = File('$base$suffix');
      try {
        if (await side.exists()) await side.delete();
      } catch (_) {}
    }
  }
}
