import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../services/backup_export_service.dart';
import '../widgets.dart';

enum _SelectedBackupAction {
  saveDb,
  shareDb,
  saveJson,
  shareJson,
}

/// يسأل المستخدم عن كلمة مرور التشفير **قبل** أي نسخة احتياطية.
///
/// - كلمة مرور غير فارغة ⇒ نسخة مشفّرة `.hsbenc`.
/// - حقل فارغ ⇒ تحذير صريح + طلب تأكيد؛ إن وافق تُنشأ نسخة `.db` صريحة.
/// - إلغاء ⇒ `null` (لا نسخة إطلاقاً).
Future<String?> askBackupEncryptionPassword(BuildContext context) async {
  final controller = TextEditingController();
  final typed = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('تشفير النسخة الاحتياطية'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Text(
              'أدخل كلمة مرور لتشفير الملف (ChaCha20-Poly1305): لن يُقرأ إلا بها، '
              'وبفقدانها لا يمكن فكّه. الكلمة اختيارية: إن تركتها فارغة ستُطلب '
              'منك موافقة صريحة على نسخة غير مشفّرة.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'كلمة مرور النسخة (اختياري)',
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(null),
          child: Text(S.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(controller.text),
          child: Text(S.confirm),
        ),
      ],
    ),
  );
  controller.dispose();

  if (typed == null) return null; // ألغى المستخدم
  if (typed.trim().isNotEmpty) return typed; // نسخة مشفّرة

  // نسخة صريحة: تحذير واضح + تأكيد صريح قبل الحفظ.
  if (!context.mounted) return null;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.warning_amber_rounded, color: Color(0xFFB45309)),
      title: const Text('نسخة غير مشفّرة'),
      content: const SingleChildScrollView(
        child: Text(
          'بدون كلمة مرور سيُحفظ ملف ‎.db‎ صريح يحتوي كل بياناتك المالية، '
          'ويمكن لأي شخص يصل إليه فتحه وقراءته.\n\n'
          'الأفضل: الرجوع وإدخال كلمة مرور (ملف ‎.hsbenc‎). '
          'أو المتابعة الآن بمسؤوليتك.',
          style: TextStyle(height: 1.5, fontSize: 13),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('رجوع — أضف كلمة مرور'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB45309)),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('متابعة بدون تشفير'),
        ),
      ],
    ),
  );
  return confirmed == true ? '' : null;
}

/// عرض نافذة خيارات النسخ الاحتياطي الموحّدة (حفظ مباشر في الهاتف عبر Save As أو مشاركة عبر تطبيقات أندرويد)
Future<BackupExportOutcome?> showBackupOptionsSheet(
  BuildContext context, {
  required DatabaseService databaseService,
  BackupExportService? exportService,
  String? encryptionPassword,
}) async {
  final night = nightOf(context);
  final selected = await showModalBottomSheet<_SelectedBackupAction>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Container(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
      decoration: BoxDecoration(
        color: night ? kNightBg : kIvory,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: kMuted.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
              SectionHeader(
                icon: Icons.cloud_upload_rounded,
                title: S.backupSection,
              ),
              const SizedBox(height: 6),
              Text(
                S.backupSheetSubtitle,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  fontWeight: FontWeight.w600,
                  color: night ? kWhite.withValues(alpha: 0.78) : kMuted,
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: night ? kNightSurface : const Color(0xFFFFFEFA),
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: kEmerald.withValues(alpha: 0.22)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.storage_rounded, size: 17, color: kEmerald),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            S.sqlitePrimaryGroupLabel,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: night ? kWhite : kEmeraldDark,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    PrimaryButton(
                      label: S.saveDbToPhoneBtn,
                      icon: Icons.save_alt_rounded,
                      onPressed: () => Navigator.of(ctx).pop(_SelectedBackupAction.saveDb),
                    ),
                    const SizedBox(height: 10),
                    SecondaryButton(
                      label: S.shareDbBtn,
                      icon: Icons.share_rounded,
                      onPressed: () => Navigator.of(ctx).pop(_SelectedBackupAction.shareDb),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: night ? kNightSurface.withValues(alpha: 0.75) : kWhite.withValues(alpha: 0.7),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: kGold.withValues(alpha: 0.28)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.data_object_rounded, size: 16, color: kGold),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            S.jsonSupportGroupLabel,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: night ? kGoldLight : kEmeraldDark,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => Navigator.of(ctx).pop(_SelectedBackupAction.saveJson),
                          icon: const Icon(Icons.download_rounded, size: 17, color: kEmerald),
                          label: Text(
                            S.saveJsonToPhoneBtn,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: night ? kWhite : kEmeraldDark,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(color: kEmerald.withValues(alpha: 0.35)),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => Navigator.of(ctx).pop(_SelectedBackupAction.shareJson),
                          icon: const Icon(Icons.share_outlined, size: 17, color: kGold),
                          label: Text(
                            S.shareJsonBtn,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: night ? kWhite : kEmeraldDark,
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            side: BorderSide(color: kGold.withValues(alpha: 0.45)),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  if (selected == null || !context.mounted) return null;

  final svc = exportService ?? BackupExportService(databaseService: databaseService);
  try {
    final BackupExportOutcome outcome;
    switch (selected) {
      case _SelectedBackupAction.saveDb:
        outcome = await svc.saveBackupToPhone(BackupFileFormat.sqlite, encryptionPassword: encryptionPassword);
        break;
      case _SelectedBackupAction.shareDb:
        outcome = await svc.shareBackup(BackupFileFormat.sqlite, encryptionPassword: encryptionPassword);
        break;
      case _SelectedBackupAction.saveJson:
        outcome = await svc.saveBackupToPhone(BackupFileFormat.json, encryptionPassword: encryptionPassword);
        break;
      case _SelectedBackupAction.shareJson:
        outcome = await svc.shareBackup(BackupFileFormat.json, encryptionPassword: encryptionPassword);
        break;
    }

    if (!context.mounted) return outcome;

    switch (outcome.status) {
      case BackupExportStatus.saved:
        await showHesabatiSuccessDialog(
          context,
          subtitle: toWesternDigits('${S.backupSavedSuccessPrefix}\n${outcome.fileName}'),
        );
        break;
      case BackupExportStatus.shared:
        showSnack(context, S.backupShared);
        break;
      case BackupExportStatus.cancelled:
        // عند إلغاء نافذة الاختيار لا نعرض رسالة نجاح مضللة ولا خطأ مزعج
        break;
    }
    return outcome;
  } catch (e) {
    if (context.mounted) {
      showSnack(context, '${S.errorGeneric}: $e', isError: true);
    }
    return null;
  }
}
