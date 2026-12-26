import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../core/preview.dart';
import '../../data/app_database.dart';
import '../../data/demo_session.dart';
import '../../data/auth_repository.dart';
import '../../data/backup_crypto.dart';
import '../../data/backup_repository.dart';
import '../../data/financial_scope.dart';
import '../../services/app_update_service.dart';
import '../../sync/cloud_sync_service.dart';
import '../../sync/sync_coordinator.dart';
import '../../services/backup_export_service.dart';
import '../backup/backup_options_sheet.dart';
import 'activity_screen.dart';
import 'backfill_plan_screen.dart';
import 'cloud_account_screen.dart';
import 'financial_reset_dialog.dart';
import '../update/update_dialog.dart';
import '../widgets.dart';
import '../../core/preview.dart';
import 'opening_balances_screen.dart';

/// شاشة إعدادات التطبيق الموحّدة — الحساب، تعديل PIN، الأرصدة الافتتاحية، النسخ الاحتياطي، الاستعادة، OTP، اللغة والمظهر، وتسجيل الخروج
class SettingsScreen extends StatefulWidget {
  final DatabaseService service;
  final AuthRepository auth;
  final HesabatiAccount account;
  final VoidCallback onLoggedOut;
  final VoidCallback? onDataChanged;
  final AppUpdateService? updateService;
  final BackupExportService? backupExportService;
  final CloudSyncService? cloud;

  const SettingsScreen({
    super.key,
    required this.service,
    required this.auth,
    required this.account,
    required this.onLoggedOut,
    this.onDataChanged,
    this.updateService,
    this.backupExportService,
    this.cloud,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final BackupRepository _backup;
  bool _busy = false;

  /// الإعدادات المتقدمة: مخفية حتى 7 نقرات على رقم الإصدار (نمط Android القياسي).
  bool _advanced = false;
  int _versionTaps = 0;

  @override
  void initState() {
    super.initState();
    _backup = BackupRepository(widget.service);
  }

  @override
  void dispose() {
    super.dispose();
  }

  Future<void> _openBackupChoices() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final password = await _askBackupPassword();
      if (password == null) return; // ألغى المستخدم
      if (!mounted) return;
      await showBackupOptionsSheet(
        context,
        databaseService: widget.service,
        exportService: widget.backupExportService,
        encryptionPassword: password.isEmpty ? null : password,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openCloudAccount() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => CloudAccountScreen(
          service: widget.service,
          cloud: widget.cloud,
        ),
      ),
    );
  }

  /// نسخ الاسترداد الصريحة: تُعرض وتُحذف بقرار المستخدم فقط، مع تسجيل الحذف.
  /// تصفير **البيانات المالية المحلية فقط** مع عرض تقرير المصادر أولاً.
  /// يحافظ على الحساب السحابي والجلسة والمفاتيح ومعرّف الجهاز واللغة والمظهر.
  Future<void> _resetLocalFinancials() async {
    final decision = await showFinancialResetDialog(
      context,
      service: widget.service,
      allowKeep: false,
    );
    if (!mounted || decision != ScopeDecision.wipe) return;
    final cloud = widget.cloud;
    if (cloud != null && cloud.isLinked) {
      await cloud.resetLocalFinancialData();
    } else {
      final db = await widget.service.database;
      await FinancialScope.reset(db);
    }
    widget.onDataChanged?.call();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('صُفّرت البيانات المالية المحلية. الأرصدة الآن 0.00.')),
    );
  }

  Future<void> _managePlainCopies() async {
    final copies = await widget.service.plainRecoveryCopies();
    if (!mounted) return;
    final names = copies.map((c) => p.basename(c)).join('\n');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('نسخ الاسترداد الصريحة'),
        content: SingleChildScrollView(
          child: Text(
            copies.isEmpty
                ? 'لا توجد نسخ صريحة على القرص. قاعدة بياناتك المشفّرة هي المصدر الوحيد.'
                : 'هذه نسخ غير مشفّرة تُحفظ للاسترداد بعد الترحيل أو قبل الاسترجاع:\n\n'
                    '$names\n\nحذفها يوفّر الحماية الكاملة، لكنه يلغي الرجوع إليها '
                    'إذا فشل فتح القاعدة المشفّرة. لا تُحذف القاعدة النشطة أبداً.',
            style: const TextStyle(height: 1.5),
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(S.cancel),
          ),
          if (copies.isNotEmpty)
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('حذفها الآن'),
            ),
        ],
      ),
    );
    if (confirmed != true) return;
    final deleted = await widget.service.deletePlainRecoveryCopies();
    if (mounted) {
      showSnack(context, 'حُذفت $deleted نسخة صريحة وسُجّل الحذف في السجل.');
    }
  }

  Future<void> _restore() async {
    final safetyFiles = await _backup.listSafetyBackups();
    if (!mounted) return;
    if (safetyFiles.isEmpty) {
      await _restoreFromPickedFile();
      return;
    }

    final isAr = AppLanguage.instance.value == AppLang.ar;
    final night = nightOf(context);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
        decoration: BoxDecoration(
          color: night ? kNightBg : kIvory,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SectionHeader(icon: Icons.cloud_download_rounded, title: S.restoreDataItem),
              const SizedBox(height: 14),
              PrimaryButton(
                label: S.restoreFromFile,
                icon: Icons.folder_open_rounded,
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _restoreFromPickedFile();
                },
              ),
              const SizedBox(height: 10),
              SecondaryButton(
                label: isAr
                    ? 'استرجاع آخر نسخة أمان تلقائية (${safetyFiles.length})'
                    : 'Restaurer la sauvegarde de sécurité (${safetyFiles.length})',
                icon: Icons.shield_rounded,
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _restoreFromSafetyBackup(safetyFiles.first);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// كلمة مرور اختيارية للنسخة الاحتياطية: فارغة = نسخة عادية، null = إلغاء.
  Future<String?> _askBackupPassword() => askBackupEncryptionPassword(context);

  /// يطلب كلمة مرور ملف مشفّر قبل الاسترجاع.
  Future<String?> _askDecryptPassword() async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('نسخة مشفّرة'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Text('أدخل كلمة المرور التي شفّرت بها هذه النسخة.'),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'كلمة المرور'),
            ),
          ],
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
    return result;
  }

  Future<void> _restoreFromPickedFile() async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      if (files.isEmpty) return;
      final pickedPath = files.first.path;
      if (pickedPath == null) return;
      String? password;
      if (await BackupCrypto.isEncryptedFile(pickedPath)) {
        if (!mounted) return;
        password = await _askDecryptPassword();
        if (password == null || password.isEmpty) return;
      }
      setState(() => _busy = true);
      await _backup.restoreFromFile(pickedPath, password: password);
      widget.onDataChanged?.call();
      if (mounted) {
        await showHesabatiSuccessDialog(context, subtitle: S.restoreDone);
      }
    } catch (e) {
      if (mounted) showSnack(context, '${S.errorGeneric}: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreFromSafetyBackup(File safetyFile) async {
    final isAr = AppLanguage.instance.value == AppLang.ar;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Text(
          isAr ? 'استرجاع نسخة الأمان' : 'Restaurer la copie de sécurité',
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
        ),
        content: Text(
          isAr
              ? 'سيتم استرجاع قاعدة البيانات من نسخة الأمان المحفوظة:\n${p.basename(safetyFile.path)}'
              : 'Restaurer les données depuis la copie de sécurité :\n${p.basename(safetyFile.path)}',
          style: const TextStyle(fontSize: 13.5, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(S.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(S.confirm),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    setState(() => _busy = true);
    try {
      await _backup.restoreSafetyBackup(safetyFile.path);
      widget.onDataChanged?.call();
      if (mounted) {
        await showHesabatiSuccessDialog(context, subtitle: S.restoreDone);
      }
    } catch (e) {
      if (mounted) showSnack(context, '${S.errorGeneric}: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openOpeningBalances() async {
    final updated = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => OpeningBalancesScreen(service: widget.service),
      ),
    );
    if (updated == true) {
      widget.onDataChanged?.call();
    }
  }

  Future<void> _changePin() async {
    final state = await widget.auth.securityStateFor(widget.account.phone);
    if (!mounted) return;
    if (state != AccountSecurityState.healthy) {
      showSnack(context, state == AccountSecurityState.locked ? S.lockedOut : S.legacyAccountLockedMsg);
      return;
    }
    final oldCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? error;
    final changed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          title: Row(
            children: [
              const Icon(Icons.lock_reset_rounded, color: kEmerald),
              const SizedBox(width: 10),
              Expanded(child: Text(S.changePin, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _dialogField(oldCtrl, S.oldPin),
              const SizedBox(height: 8),
              _dialogField(newCtrl, S.newPinLabel),
              const SizedBox(height: 8),
              _dialogField(confirmCtrl, S.confirmPin),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(error!, style: const TextStyle(color: kBad, fontSize: 12, fontWeight: FontWeight.w700)),
              ],
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(S.cancel)),
            FilledButton(
              onPressed: () async {
                if (newCtrl.text != confirmCtrl.text) {
                  setDialogState(() => error = S.pinMismatch);
                  return;
                }
                final ok = await widget.auth.changePin(
                  userId: widget.account.id,
                  oldPin: oldCtrl.text,
                  newPin: newCtrl.text,
                );
                if (!ctx.mounted) return;
                if (ok) {
                  Navigator.of(ctx).pop(true);
                } else {
                  setDialogState(() => error = S.pinChangeFailed);
                }
              },
              child: Text(S.confirm),
            ),
          ],
        ),
      ),
    );
    if (changed == true && mounted) {
      await showHesabatiSuccessDialog(context, subtitle: S.pinChanged);
    }
  }

  Widget _dialogField(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      inputFormatters: const [westernDigitsInputFormatter],
      obscureText: true,
      keyboardType: TextInputType.number,
      textDirection: TextDirection.ltr,
      maxLength: 12,
      decoration: InputDecoration(labelText: label, counterText: '', isDense: true),
    );
  }

  Future<void> _openLangAndThemeSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final night = nightOf(ctx);
          final isAr = AppLanguage.instance.value == AppLang.ar;
          final mode = AppThemeMode.instance.value;
          return Container(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
            decoration: BoxDecoration(
              color: night ? kNightBg : kIvory,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SectionHeader(icon: Icons.translate_rounded, title: S.languageSection),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _choicePill(
                          ctx,
                          label: S.arabic,
                          selected: isAr,
                          onTap: () async {
                            AppLanguage.instance.setLang(AppLang.ar);
                            await widget.auth.setLang('ar');
                            if (mounted) setState(() {});
                            setSheetState(() {});
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: _choicePill(
                          ctx,
                          label: S.french,
                          selected: !isAr,
                          onTap: () async {
                            AppLanguage.instance.setLang(AppLang.fr);
                            await widget.auth.setLang('fr');
                            if (mounted) setState(() {});
                            setSheetState(() {});
                          },
                        ),
                      ),
                    ],
                  ),
                  if (previewActive) ...<Widget>[
                    const SizedBox(height: 16),
                    SectionHeader(
                      icon: Icons.science_rounded,
                      title: 'وضع التجربة (Demo)',
                    ),
                    const SizedBox(height: 6),
                    ValueListenableBuilder<bool>(
                      valueListenable: DemoSession.instance.active,
                      builder: (ctx, on, _) => SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: on,
                        activeTrackColor: kEmerald,
                        onChanged: (v) async {
                          if (v) {
                            await DemoSession.instance.start();
                          } else {
                            await DemoSession.instance.stop();
                          }
                          setSheetState(() {});
                          if (mounted) setState(() {});
                        },
                        title: const Text(
                          'تجربة بلا حفظ',
                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w900),
                        ),
                        subtitle: const Text(
                          'كل الإضافات في الذاكرة فقط — لا تُكتب في القاعدة ولا تُرسل للسحابة.',
                          style: TextStyle(fontSize: 10.5),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  SectionHeader(icon: Icons.dark_mode_rounded, title: S.appearanceSection),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _choicePill(
                          ctx,
                          label: S.themeLight,
                          selected: mode == ThemeMode.light,
                          onTap: () async {
                            await _setTheme(ThemeMode.light);
                            setSheetState(() {});
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _choicePill(
                          ctx,
                          label: S.themeDark,
                          selected: mode == ThemeMode.dark,
                          onTap: () async {
                            await _setTheme(ThemeMode.dark);
                            setSheetState(() {});
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _choicePill(
                          ctx,
                          label: S.themeSystem,
                          selected: mode == ThemeMode.system,
                          onTap: () async {
                            await _setTheme(ThemeMode.system);
                            setSheetState(() {});
                          },
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _choicePill(
    BuildContext context, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final night = nightOf(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: selected ? kGoldGradient : null,
          color: selected ? null : (night ? kNightSurfaceHigh : kWhite),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: selected ? kGold : (night ? kNightBorder : const Color(0xFFE3DFD0)),
            width: selected ? 2 : 1,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w800,
            color: selected ? kEmeraldDark : (night ? kNightMuted : kMuted),
          ),
        ),
      ),
    );
  }

  Future<void> _setTheme(ThemeMode mode) async {
    AppThemeMode.instance.setMode(mode);
    await widget.auth.setThemeMode(AppThemeMode.instance.asString);
    if (mounted) setState(() {});
  }

  void _showAboutDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Row(
          children: [
            const AppLogo(size: 32, withGlow: false),
            const SizedBox(width: 10),
            Expanded(child: Text(S.aboutAppItem, style: const TextStyle(fontWeight: FontWeight.w800))),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            GestureDetector(
              onTap: _registerVersionTap,
              child: Text(S.appVersion, style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
            const SizedBox(height: 2),
            Text(S.advancedHint,
                style: const TextStyle(fontSize: 11, color: kMuted)),
            const SizedBox(height: 8),
            Text(S.dataLocalNote, style: const TextStyle(fontSize: 13, height: 1.55)),
          ],
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(S.okAgreeBtn),
          ),
        ],
      ),
    );
  }

  void _showHelpDialog() {
    final isAr = AppLanguage.instance.value == AppLang.ar;
    final body = isAr
        ? '• المحل: سجّل لاكيس اليوم وأجرة العامل والمصاريف ومشتريات السلع، وتابع الربح الصافي تلقائياً.\n'
          '• البيت: استقبل التحويلات من المحل وأدر المصاريف والمشتريات والسلع والمدخرات المستقلة.\n'
          '• البنك: أودع من البيت أو اسحب مع ربط الوجهة تلقائياً (سلع / صندوق البيت / مصروفات) دون تكرار.\n'
          '• النسخ الاحتياطي: احفظ نسخة دورية من بياناتك واسترجعها بأمان في أي وقت.'
        : '• Boutique : enregistrez la caisse, le salaire, les dépenses et marchandises.\n'
          '• Maison : suivez la caisse familiale, les virements boutique et l’épargne hors banque.\n'
          '• Banque : dépôts et retraits liés automatiquement sans doublon.\n'
          '• Sauvegarde : exportez et restaurez vos données en toute sécurité.';
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
        title: Row(
          children: [
            const Icon(Icons.headset_mic_rounded, color: kEmerald),
            const SizedBox(width: 10),
            Expanded(child: Text(S.helpSupportItem, style: const TextStyle(fontWeight: FontWeight.w800))),
          ],
        ),
        content: Text(body, style: const TextStyle(fontSize: 13, height: 1.65)),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(S.okAgreeBtn),
          ),
        ],
      ),
    );
  }

  Future<void> _logout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(S.logout, style: const TextStyle(fontWeight: FontWeight.w800)),
        content: Text(S.logoutConfirm),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(S.cancel)),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: kBad),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(S.logout),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      // الخروج يشمل السحابة: إلغاء الجلسة على الخادم + مسح رموزها محلياً،
      // ثم إغلاق الجلسة المحلية. لا يمسّ هذا أي بيانات مالية أو مفاتيح.
      await widget.cloud?.detach();
      await widget.auth.logout();
      if (mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
        widget.onLoggedOut();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    final isAr = AppLanguage.instance.value == AppLang.ar;

    return Scaffold(
      backgroundColor: night ? kNightBg : kIvory,
      body: Column(
        children: [
          UnifiedPageHeader(
            title: S.appSettingsHeader,
            onLeading: () => Navigator.of(context).pop(),
            leadingIcon: isAr ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
            leadingTooltip: S.back,
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
              children: [
                // بطاقة الحساب الحالي
                PremiumCard(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 24,
                        backgroundColor: kEmerald,
                        child: Text(
                          widget.account.name.trim().isEmpty
                              ? '?'
                              : widget.account.name.trim()[0].toUpperCase(),
                          style: const TextStyle(color: kGoldLight, fontWeight: FontWeight.w800, fontSize: 20),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              widget.account.name,
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                                color: night ? kNightText : kEmeraldDark,
                              ),
                            ),
                            Text(
                              toWesternDigits(widget.account.phone),
                              textDirection: TextDirection.ltr,
                              style: TextStyle(
                                color: night ? kNightMuted : kMuted,
                                fontSize: 12.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.verified_user_rounded, color: kGold, size: 24),
                    ],
                  ),
                ),
                const SizedBox(height: 14),

                // القائمة الموحّدة: 9 أقسام كما في التصميم المرجعي
                PremiumCard(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    children: <Widget>[
                      _sectionTile(context, Icons.account_circle_rounded, S.secAccountGmail, _busy ? null : _openCloudAccount),
                      _divider(),
                      _sectionTile(context, Icons.lock_rounded, S.secSecurityPin, _busy ? null : _changePin),
                      _divider(),
                      _sectionTile(context, Icons.calculate_rounded, S.openingBalancesTitle, _busy ? null : _openOpeningBalances),
                      _divider(),
                      _sectionTile(context, Icons.cloud_upload_rounded, S.secBackupRestore, _busy ? null : _openBackupAndRestoreSheet),
                      _divider(),
                      _sectionTile(context, Icons.cloud_sync_rounded, S.secSync, _busy ? null : _openSyncSheet),
                      _divider(),
                      _sectionTile(context, Icons.palette_rounded, S.langThemeItem, _openLangAndThemeSheet),
                      // نسخة المعاينة لا تفحص تحديثات OTA الرسمية إطلاقاً.
                      if (!previewActive) ...<Widget>[
                        _divider(),
                        _sectionTile(context, Icons.system_update_rounded, S.checkForUpdatesItem,
                            _busy ? null : () => AppUpdateCoordinator.checkFromSettings(
                                  context,
                                  service: widget.updateService ?? const AppUpdateService(),
                                )),
                      ],
                      _divider(),
                      _sectionTile(context, Icons.info_rounded, S.aboutAppItem, _showAboutDialog),
                      _divider(),
                      _sectionTile(context, Icons.headset_mic_rounded, S.helpSupportItem, _showHelpDialog),
                    ],
                  ),
                ),
                if (_advanced) ...<Widget>[
                  const SizedBox(height: 14),
                  PremiumCard(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Column(
                      children: <Widget>[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
                          child: Row(
                            children: <Widget>[
                              const Icon(Icons.tune_rounded, size: 18, color: kGold),
                              const SizedBox(width: 8),
                              Text(
                                S.secAdvanced,
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13.5,
                                  color: night ? kNightMuted : kMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _sectionTile(context, Icons.enhanced_encryption_rounded, 'حالة تشفير قاعدة البيانات', _showEncryptionStatus),
                        _divider(),
                        _sectionTile(context, Icons.cleaning_services_rounded, 'نسخ الاسترداد الصريحة', _managePlainCopies),
                        _divider(),
                        _sectionTile(
                          context,
                          Icons.restore_page_rounded,
                          'تصفير البيانات المالية (مع تقرير المصادر)',
                          _resetLocalFinancials,
                        ),
                        _divider(),
                        _sectionTile(
                          context,
                          Icons.history_rounded,
                          'سجل التعديلات والتعارضات',
                          () => Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(
                              builder: (_) => ActivityScreen(service: widget.service),
                            ),
                          ),
                        ),
                        _divider(),
                        _sectionTile(
                          context,
                          Icons.fact_check_outlined,
                          'تقرير الترحيل (قراءة فقط)',
                          () => Navigator.of(context).push<void>(
                            MaterialPageRoute<void>(
                              builder: (_) => BackfillPlanScreen(service: widget.service),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 18),

                // زر تسجيل الخروج الزمردي الكامل
                SizedBox(
                  height: 54,
                  child: FilledButton.icon(
                    onPressed: _busy ? null : _logout,
                    icon: const Icon(Icons.logout_rounded, size: 20),
                    label: Text(S.logout),
                    style: FilledButton.styleFrom(
                      backgroundColor: kEmerald,
                      foregroundColor: kWhite,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                      textStyle: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _divider() => const Divider(height: 1, indent: 16, endIndent: 16);

  /// شاشة اختيار: نسخة احتياطية أم استعادة (كلتاهما كانتا بندين منفصلين).
  Future<void> _openBackupAndRestoreSheet() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: nightOf(context) ? kNightSurface : kWhite,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const SizedBox(height: 10),
            ListTile(
              leading: const Icon(Icons.save_alt_rounded, color: kEmerald),
              title: Text(S.backupNowAction),
              onTap: () => Navigator.of(ctx).pop('backup'),
            ),
            ListTile(
              leading: const Icon(Icons.settings_backup_restore_rounded, color: kGold),
              title: Text(S.restoreNowAction),
              onTap: () => Navigator.of(ctx).pop('restore'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'backup') {
      await _openBackupChoices();
    } else if (action == 'restore') {
      await _restore();
    }
  }

  /// لوحة المزامنة: الحالة، عدد العمليات المنتظرة، وآخر مزامنة + زر فوري.
  Future<void> _openSyncSheet() async {
    final cloud = widget.cloud;
    var status = cloud?.status.value ?? const SyncStatus.initial();
    final linked = cloud?.isLinked ?? false;
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: nightOf(context) ? kNightSurface : kWhite,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(S.secSync, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
                const SizedBox(height: 12),
                _syncRow(S.syncLinkedLabel, linked ? '✓' : '—'),
                _syncRow(S.syncPendingLabel, toWesternDigits('${status.pending}')),
                _syncRow(
                  S.syncLastLabel,
                  status.lastSyncAt == null
                      ? S.syncNeverLabel
                      : toWesternDigits(status.lastSyncAt!.toLocal().toString().substring(0, 16)),
                ),
                if (!linked) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(S.syncUnlinkedLabel, style: const TextStyle(fontSize: 12.5, color: kMuted)),
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: linked
                        ? () async {
                            await cloud!.syncNow();
                            if (ctx.mounted) setSheet(() => status = cloud.status.value);
                          }
                        : null,
                    icon: const Icon(Icons.sync_rounded),
                    label: Text(S.syncNowAction),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _syncRow(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: <Widget>[
            Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600))),
            Text(value, textDirection: TextDirection.ltr, style: const TextStyle(fontWeight: FontWeight.w800)),
          ],
        ),
      );

  /// حالة تشفير القاعدة (كانت بنداً ظاهراً في القائمة الرئيسية ⇒ نُقلت للمتقدّم).
  Future<void> _showEncryptionStatus() async {
    final label = await widget.service.encryptionStatusLabel();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تشفير قاعدة البيانات'),
        content: Text(label, style: const TextStyle(height: 1.5)),
        actions: <Widget>[
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(S.close)),
        ],
      ),
    );
  }

  /// فتح الإعدادات المتقدمة بعد 7 نقرات على رقم الإصدار.
  void _registerVersionTap() {
    _versionTaps++;
    if (_versionTaps >= 7 && !_advanced) {
      setState(() => _advanced = true);
      if (mounted) showSnack(context, S.advancedUnlocked);
    }
  }

  Widget _sectionTile(
    BuildContext context,
    IconData icon,
    String title,
    VoidCallback? onTap,
  ) {
    final night = nightOf(context);
    final isAr = AppLanguage.instance.value == AppLang.ar;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: (night ? kNightEmerald : kEmerald).withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 20, color: night ? kNightEmerald : kEmerald),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 14.5,
                  color: night ? kNightText : kEmeraldDark,
                ),
              ),
            ),
            Icon(
              isAr ? Icons.chevron_left_rounded : Icons.chevron_right_rounded,
              color: night ? kNightMuted : kMuted,
              size: 22,
            ),
          ],
        ),
      ),
    );
  }
}
