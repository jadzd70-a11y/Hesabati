import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/formatters.dart';
import '../data/app_database.dart';
import '../data/backup_crypto.dart';
import '../data/backup_repository.dart';

/// صيغة ملف النسخة الاحتياطية
enum BackupFileFormat {
  sqlite,
  json,
}

/// نتيجة استدعاء الحفظ الأصلي عبر Android Save As / Create Document
class SafSaveResult {
  final bool saved;
  final String? uri;
  final String? displayName;
  final int bytesWritten;

  const SafSaveResult._({
    required this.saved,
    this.uri,
    this.displayName,
    this.bytesWritten = 0,
  });

  const SafSaveResult.cancelled() : this._(saved: false);

  const SafSaveResult.saved({
    required String uri,
    required String displayName,
    required int bytesWritten,
  }) : this._(
          saved: true,
          uri: uri,
          displayName: displayName,
          bytesWritten: bytesWritten,
        );
}

/// معلومات ملف النسخة الاحتياطية بعد إنشائه والتحقق الفعلي من سلامته
class PreparedBackupFile {
  final String path;
  final String fileName;
  final String mimeType;
  final int sizeBytes;
  final BackupFileFormat format;

  const PreparedBackupFile({
    required this.path,
    required this.fileName,
    required this.mimeType,
    required this.sizeBytes,
    required this.format,
  });
}

/// الحالة النهائية لعملية حفظ أو مشاركة النسخة الاحتياطية
enum BackupExportStatus {
  saved,
  shared,
  cancelled,
}

/// حصيلة عملية حفظ أو مشاركة النسخة الاحتياطية
class BackupExportOutcome {
  final BackupExportStatus status;
  final BackupFileFormat format;
  final String fileName;
  final int sizeBytes;
  final String? destinationUri;

  const BackupExportOutcome({
    required this.status,
    required this.format,
    required this.fileName,
    required this.sizeBytes,
    this.destinationUri,
  });
}

/// جسر النظام لفتح نافذة الحفظ المباشر في الهاتف (SAF) أو نافذة المشاركة (Share)
abstract class BackupExportPlatform {
  Future<SafSaveResult> saveDocumentAs({
    required String sourcePath,
    required String suggestedName,
    required String mimeType,
  });

  Future<bool> shareBackupFile({
    required String sourcePath,
    required String subject,
    required String text,
  });
}

/// التنفيذ الفعلي على أندرويد عبر Intent.ACTION_CREATE_DOCUMENT و SharePlus
class NativeBackupExportPlatform implements BackupExportPlatform {
  static const MethodChannel _safChannel = MethodChannel('hesabati/backup_saf');

  const NativeBackupExportPlatform();

  @override
  Future<SafSaveResult> saveDocumentAs({
    required String sourcePath,
    required String suggestedName,
    required String mimeType,
  }) async {
    final map = await _safChannel.invokeMapMethod<String, dynamic>(
      'saveDocumentAs',
      <String, Object>{
        'sourcePath': sourcePath,
        'suggestedName': suggestedName,
        'mimeType': mimeType,
      },
    );
    final status = (map?['status']?.toString() ?? 'CANCELLED').toUpperCase();
    if (status != 'SAVED') {
      return const SafSaveResult.cancelled();
    }
    final uri = map?['uri']?.toString() ?? '';
    final displayName = map?['displayName']?.toString() ?? suggestedName;
    final rawBytes = map?['bytesWritten'];
    final bytesWritten = rawBytes is int
        ? rawBytes
        : int.tryParse(rawBytes?.toString() ?? '') ?? 0;
    return SafSaveResult.saved(
      uri: uri,
      displayName: displayName,
      bytesWritten: bytesWritten,
    );
  }

  @override
  Future<bool> shareBackupFile({
    required String sourcePath,
    required String subject,
    required String text,
  }) async {
    final result = await Share.shareXFiles(
      [XFile(sourcePath)],
      subject: subject,
      text: text,
    );
    return result.status != ShareResultStatus.dismissed;
  }
}

/// خدمة موحّدة لإنشاء النسخة الاحتياطية والتحقق الفعلي من سلامتها ثم حفظها في الهاتف أو مشاركتها
class BackupExportService {
  final BackupRepository _backup;
  final BackupExportPlatform _platform;
  final Future<Directory> Function()? _stagingDirProvider;

  BackupExportService({
    required DatabaseService databaseService,
    BackupExportPlatform platform = const NativeBackupExportPlatform(),
    Future<Directory> Function()? stagingDirProvider,
  })  : _backup = BackupRepository(databaseService),
        _platform = platform,
        _stagingDirProvider = stagingDirProvider;

  /// بناء اسم الملف الرسمي الموحّد بالأرقام اللاتينية 0123456789
  static String buildSuggestedFileName(
    BackupFileFormat format, {
    DateTime? now,
  }) {
    final t = now ?? DateTime.now();
    final yyyy = t.year.toString().padLeft(4, '0');
    final mm = t.month.toString().padLeft(2, '0');
    final dd = t.day.toString().padLeft(2, '0');
    final hh = t.hour.toString().padLeft(2, '0');
    final min = t.minute.toString().padLeft(2, '0');
    final ext = format == BackupFileFormat.sqlite ? 'db' : 'json';
    return toWesternDigits('hesabati_backup_$yyyy-$mm-${dd}_$hh$min.$ext');
  }

  Future<Directory> _resolveStagingDirectory() async {
    if (_stagingDirProvider != null) {
      final dir = await _stagingDirProvider();
      await dir.create(recursive: true);
      return dir;
    }
    final tmp = await getTemporaryDirectory();
    final dir = Directory(p.join(tmp.path, 'hesabati_exports'));
    await dir.create(recursive: true);
    return dir;
  }

  /// إنشاء ملف النسخة الاحتياطية والتحقق الفعلي من سلامته وقابليته للاستعادة قبل الحفظ أو المشاركة
  Future<PreparedBackupFile> prepareVerifiedBackup(
    BackupFileFormat format, {
    DateTime? now,
    String? encryptionPassword,
  }) async {
    final dir = await _resolveStagingDirectory();
    final fileName = buildSuggestedFileName(format, now: now);
    final filePath = p.join(dir.path, fileName);

    if (format == BackupFileFormat.sqlite) {
      await _backup.exportDatabaseTo(filePath);
      final file = File(filePath);
      if (!await file.exists()) {
        throw const HesabatiException('تعذر إنشاء ملف النسخة الاحتياطية SQLite');
      }
      final size = await file.length();
      if (size < 100) {
        throw const HesabatiException('ملف النسخة الاحتياطية SQLite فارغ أو غير مكتمل');
      }
      // التحقق الفعلي الصارم من ترويسة SQLite وسلامة PRAGMA quick_check ووجود جداول الدفتر
      await DatabaseService.validateSqliteFile(filePath, requireLedgerTables: true);
      if (encryptionPassword != null) {
        return _encryptedCopy(
          plainPath: filePath,
          fileName: fileName,
          password: encryptionPassword,
          format: BackupFileFormat.sqlite,
        );
      }
      return PreparedBackupFile(
        path: filePath,
        fileName: fileName,
        mimeType: 'application/octet-stream',
        sizeBytes: size,
        format: BackupFileFormat.sqlite,
      );
    }

    await _backup.exportJsonTo(filePath);
    final file = File(filePath);
    if (!await file.exists()) {
      throw const HesabatiException('تعذر إنشاء ملف النسخة الاحتياطية JSON');
    }
    final size = await file.length();
    if (size <= 20) {
      throw const HesabatiException('ملف النسخة الاحتياطية JSON فارغ أو غير مكتمل');
    }
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is! Map || decoded['app'] != 'hesabati' || decoded['tables'] is! Map) {
      throw const HesabatiException('بنية ملف JSON المصدّر غير صالحة');
    }
    if (encryptionPassword != null) {
      return _encryptedCopy(
        plainPath: filePath,
        fileName: fileName,
        password: encryptionPassword,
        format: BackupFileFormat.json,
      );
    }
    return PreparedBackupFile(
      path: filePath,
      fileName: fileName,
      mimeType: 'application/json',
      sizeBytes: size,
      format: BackupFileFormat.json,
    );
  }

  /// حفظ النسخة الاحتياطية مباشرة في ذاكرة الهاتف عبر نافذة الحفظ الرسمية (Android Save As / Create Document)
  /// يُشفّر نسخة جاهزة ومُتحقَّقاً منها، ويحذف النسخة الصريحة، ويعيد الملف المشفّر.
  Future<PreparedBackupFile> _encryptedCopy({
    required String plainPath,
    required String fileName,
    required String password,
    required BackupFileFormat format,
  }) async {
    final encName = BackupCrypto.encryptedName(fileName);
    final encPath = p.join(p.dirname(plainPath), encName);
    await BackupCrypto.encryptFile(
      sourcePath: plainPath,
      targetPath: encPath,
      password: password,
    );
    // النسخة الصريحة تُحذف: لا يُترك ملف قابل للقراءة على القرص.
    final plain = File(plainPath);
    if (await plain.exists()) await plain.delete();
    final size = await File(encPath).length();
    return PreparedBackupFile(
      path: encPath,
      fileName: encName,
      mimeType: 'application/octet-stream',
      sizeBytes: size,
      format: format,
    );
  }

  Future<BackupExportOutcome> saveBackupToPhone(
    BackupFileFormat format, {
    DateTime? now,
    String? encryptionPassword,
  }) async {
    final prepared = await prepareVerifiedBackup(
      format,
      now: now,
      encryptionPassword: encryptionPassword,
    );
    try {
      final safRes = await _platform.saveDocumentAs(
        sourcePath: prepared.path,
        suggestedName: prepared.fileName,
        mimeType: prepared.mimeType,
      );
      if (!safRes.saved) {
        return BackupExportOutcome(
          status: BackupExportStatus.cancelled,
          format: format,
          fileName: prepared.fileName,
          sizeBytes: 0,
        );
      }
      return BackupExportOutcome(
        status: BackupExportStatus.saved,
        format: format,
        fileName: toWesternDigits(safRes.displayName ?? prepared.fileName),
        sizeBytes: safRes.bytesWritten > 0 ? safRes.bytesWritten : prepared.sizeBytes,
        destinationUri: safRes.uri,
      );
    } finally {
      // بعد اكتمال النسخ إلى المجلد المختار أو إلغائه، ننظف النسخة المؤقتة من الكاش
      final tmpFile = File(prepared.path);
      if (await tmpFile.exists()) {
        try {
          await tmpFile.delete();
        } catch (_) {}
      }
    }
  }

  /// مشاركة النسخة الاحتياطية عبر قائمة مشاركة أندرويد الحالية (WhatsApp / Drive / إلخ)
  Future<BackupExportOutcome> shareBackup(
    BackupFileFormat format, {
    DateTime? now,
    String? encryptionPassword,
  }) async {
    final prepared = await prepareVerifiedBackup(
      format,
      now: now,
      encryptionPassword: encryptionPassword,
    );
    final subject = format == BackupFileFormat.sqlite
        ? 'Hesabati DB Backup'
        : 'Hesabati JSON Backup';
    final text = format == BackupFileFormat.sqlite
        ? 'نسخة SQLite كاملة من حساباتي'
        : 'نسخة JSON من حساباتي';

    final didShare = await _platform.shareBackupFile(
      sourcePath: prepared.path,
      subject: subject,
      text: text,
    );
    if (!didShare) {
      return BackupExportOutcome(
        status: BackupExportStatus.cancelled,
        format: format,
        fileName: prepared.fileName,
        sizeBytes: 0,
      );
    }
    return BackupExportOutcome(
      status: BackupExportStatus.shared,
      format: format,
      fileName: prepared.fileName,
      sizeBytes: prepared.sizeBytes,
      destinationUri: prepared.path,
    );
  }
}
