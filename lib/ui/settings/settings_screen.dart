import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/auth_repository.dart';
import '../../data/backup_repository.dart';
import '../../data/otp_service.dart';
import '../../services/app_update_service.dart';
import '../update/update_dialog.dart';
import '../widgets.dart';
import 'opening_balances_screen.dart';

/// شاشة إعدادات التطبيق الموحّدة — الحساب، تعديل PIN، الأرصدة الافتتاحية، النسخ الاحتياطي، الاستعادة، OTP، اللغة والمظهر، وتسجيل الخروج
class SettingsScreen extends StatefulWidget {
  final DatabaseService service;
  final AuthRepository auth;
  final HesabatiAccount account;
  final VoidCallback onLoggedOut;
  final VoidCallback? onDataChanged;
  final AppUpdateService? updateService;

  const SettingsScreen({
    super.key,
    required this.service,
    required this.auth,
    required this.account,
    required this.onLoggedOut,
    this.onDataChanged,
    this.updateService,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final BackupRepository _backup;
  late final OtpService _otp;
  final _url = TextEditingController();
  final _anonKey = TextEditingController();
  bool _otpConfigured = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _backup = BackupRepository(widget.service);
    _otp = OtpService(widget.auth);
    _loadOtp();
  }

  Future<void> _loadOtp() async {
    final cfg = await widget.auth.getOtpConfig();
    final configured = await widget.auth.isOtpConfigured();
    if (!mounted) return;
    setState(() {
      _url.text = cfg.url;
      _anonKey.text = cfg.anonKey;
      _otpConfigured = configured;
    });
  }

  @override
  void dispose() {
    _url.dispose();
    _anonKey.dispose();
    super.dispose();
  }

  Future<void> _exportDb() async {
    setState(() => _busy = true);
    try {
      final dir = await getTemporaryDirectory();
      final path = p.join(dir.path, 'hesabati_full_${isoDate(DateTime.now())}.db');
      await _backup.exportDatabaseTo(path);
      await Share.shareXFiles([XFile(path)], subject: 'Hesabati DB Backup', text: 'نسخة SQLite كاملة من حساباتي');
      if (mounted) showSnack(context, S.backupShared);
    } catch (e) {
      if (mounted) showSnack(context, '${S.errorGeneric}: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exportJson() async {
    setState(() => _busy = true);
    try {
      final dir = await getTemporaryDirectory();
      final path = p.join(dir.path, 'hesabati_backup_${isoDate(DateTime.now())}.json');
      await _backup.exportJsonTo(path);
      await Share.shareXFiles([XFile(path)], subject: 'Hesabati JSON Backup', text: 'نسخة JSON من حساباتي');
      if (mounted) showSnack(context, S.backupShared);
    } catch (e) {
      if (mounted) showSnack(context, '${S.errorGeneric}: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openBackupChoices() async {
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
              SectionHeader(icon: Icons.cloud_upload_rounded, title: S.backupSection),
              const SizedBox(height: 14),
              PrimaryButton(
                label: S.exportDb,
                icon: Icons.storage_rounded,
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _exportDb();
                },
              ),
              const SizedBox(height: 10),
              SecondaryButton(
                label: S.exportJson,
                icon: Icons.data_object_rounded,
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _exportJson();
                },
              ),
            ],
          ),
        ),
      ),
    );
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

  Future<void> _restoreFromPickedFile() async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      if (files.isEmpty) return;
      final pickedPath = files.first.path;
      if (pickedPath == null) return;
      setState(() => _busy = true);
      await _backup.restoreFromFile(pickedPath);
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

  Future<void> _openOtpSheet() async {
    final night = nightOf(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
        child: StatefulBuilder(
          builder: (ctx, setSheetState) => Container(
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
                    SectionHeader(
                      icon: Icons.verified_user_rounded,
                      title: S.otpSection,
                      trailing: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: _otpConfigured ? kGood.withValues(alpha: 0.14) : kGoldSoft.withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _otpConfigured ? S.otpEnabled : S.otpDisabled,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            color: _otpConfigured ? kGood : const Color(0xFF8A6D1B),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      S.otpSetupBody,
                      style: TextStyle(fontSize: 11.5, color: night ? kNightMuted : kMuted, height: 1.55),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _url,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: S.supabaseUrl,
                        hintText: 'https://xxxx.supabase.co',
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _anonKey,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: S.anonKey,
                        hintText: 'eyJhbGciOi...',
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 12),
                    PrimaryButton(
                      label: S.saveOtpSetup,
                      icon: Icons.save_rounded,
                      onPressed: () async {
                        await widget.auth.setOtpConfig(url: _url.text, anonKey: _anonKey.text);
                        final configured = await widget.auth.isOtpConfigured();
                        if (!mounted) return;
                        setState(() => _otpConfigured = configured);
                        setSheetState(() {});
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        if (mounted) showSnack(context, S.otpSetupSaved);
                      },
                    ),
                    if (_otpConfigured) ...[
                      const SizedBox(height: 8),
                      SecondaryButton(
                        label: S.testOtpSend,
                        icon: Icons.send_rounded,
                        onPressed: () async {
                          final result = await _otp.sendOtp(widget.account.phone);
                          if (!mounted) return;
                          if (result.ok) {
                            showSnack(context, S.otpSent);
                          } else {
                            showSnack(
                              context,
                              '${S.otpSendFailed}${result.error != null ? '\n(${result.error})' : ''}',
                              isError: true,
                            );
                          }
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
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
            Text(S.appVersion, style: const TextStyle(fontWeight: FontWeight.w800)),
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

                // القائمة الموحّدة لعناصر الإعدادات كما في التصميم المرجعي
                PremiumCard(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    children: [
                      _settingsMenuTile(
                        context,
                        icon: Icons.lock_rounded,
                        title: S.editPinItem,
                        onTap: _busy ? null : _changePin,
                      ),
                      const Divider(height: 1, indent: 16, endIndent: 16),
                      _settingsMenuTile(
                        context,
                        icon: Icons.verified_user_rounded,
                        title: S.otpSecurityItem,
                        onTap: _busy ? null : _openOtpSheet,
                      ),
                      const Divider(height: 1, indent: 16, endIndent: 16),
                      _settingsMenuTile(
                        context,
                        icon: Icons.calculate_rounded,
                        title: S.openingBalancesTitle,
                        onTap: _busy ? null : _openOpeningBalances,
                      ),
                      const Divider(height: 1, indent: 16, endIndent: 16),
                      _settingsMenuTile(
                        context,
                        icon: Icons.cloud_upload_rounded,
                        title: S.backupDataItem,
                        onTap: _busy ? null : _openBackupChoices,
                      ),
                      const Divider(height: 1, indent: 16, endIndent: 16),
                      _settingsMenuTile(
                        context,
                        icon: Icons.cloud_download_rounded,
                        title: S.restoreDataItem,
                        onTap: _busy ? null : _restore,
                      ),
                      const Divider(height: 1, indent: 16, endIndent: 16),
                      _settingsMenuTile(
                        context,
                        icon: Icons.palette_rounded,
                        title: S.langThemeItem,
                        onTap: _openLangAndThemeSheet,
                      ),
                      const Divider(height: 1, indent: 16, endIndent: 16),
                      _settingsMenuTile(
                        context,
                        icon: Icons.system_update_rounded,
                        title: S.checkForUpdatesItem,
                        onTap: _busy
                            ? null
                            : () => AppUpdateCoordinator.checkFromSettings(
                                  context,
                                  service: widget.updateService ?? const AppUpdateService(),
                                ),
                      ),
                      const Divider(height: 1, indent: 16, endIndent: 16),
                      _settingsMenuTile(
                        context,
                        icon: Icons.info_rounded,
                        title: S.aboutAppItem,
                        onTap: _showAboutDialog,
                      ),
                      const Divider(height: 1, indent: 16, endIndent: 16),
                      _settingsMenuTile(
                        context,
                        icon: Icons.headset_mic_rounded,
                        title: S.helpSupportItem,
                        onTap: _showHelpDialog,
                      ),
                    ],
                  ),
                ),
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

  Widget _settingsMenuTile(
    BuildContext context, {
    required IconData icon,
    required String title,
    required VoidCallback? onTap,
  }) {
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
