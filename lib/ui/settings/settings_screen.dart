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
import '../widgets.dart';

/// الإعدادات — الحساب، اللغة، الحماية، النسخ الاحتياطي، خدمة OTP
class SettingsScreen extends StatefulWidget {
  final DatabaseService service;
  final AuthRepository auth;
  final HesabatiAccount account;
  final VoidCallback onLoggedOut;
  const SettingsScreen({
    super.key,
    required this.service,
    required this.auth,
    required this.account,
    required this.onLoggedOut,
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

  Future<void> _restore() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['db', 'sqlite', 'json'],
      );
      if (files.isEmpty) return;
      final pickedPath = files.first.path;
      if (pickedPath == null) return;
      setState(() => _busy = true);
      final dir = await getTemporaryDirectory();
      final restored = await _backup.restoreFromFile(pickedPath, safetyDir: dir.path);
      if (mounted) {
        showSnack(context, '${S.restoreDone}\n${restored.safetyBackupPath}');
      }
    } catch (e) {
      if (mounted) showSnack(context, '${S.errorGeneric}: $e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveOtp() async {
    await widget.auth.setOtpConfig(url: _url.text, anonKey: _anonKey.text);
    final configured = await widget.auth.isOtpConfigured();
    if (!mounted) return;
    setState(() => _otpConfigured = configured);
    showSnack(context, S.otpSetupSaved);
  }

  Future<void> _testOtp() async {
    setState(() => _busy = true);
    final result = await _otp.sendOtp(widget.account.phone);
    if (!mounted) return;
    setState(() => _busy = false);
    if (result.ok) {
      showSnack(context, S.otpSent);
    } else {
      showSnack(context, '${S.otpSendFailed}${result.error != null ? '\n(${result.error})' : ''}', isError: true);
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
    if (changed == true && mounted) showSnack(context, S.pinChanged);
  }

  Widget _dialogField(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      obscureText: true,
      keyboardType: TextInputType.number,
      textDirection: TextDirection.ltr,
      maxLength: 12,
      decoration: InputDecoration(labelText: label, counterText: '', isDense: true),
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
    final isAr = AppLanguage.instance.value == AppLang.ar;

    return Scaffold(
      appBar: AppBar(
        title: Text(S.settingsTitle, style: TextStyle(fontWeight: FontWeight.w800, color: nightOf(context) ? kNightText : kEmeraldDark)),
        backgroundColor: nightOf(context) ? kNightBg : kIvory,
        foregroundColor: nightOf(context) ? kNightText : kEmeraldDark,
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
        children: [
          // الحساب
          PremiumCard(
            child: Row(
              children: [
                CircleAvatar(
                  radius: 28,
                  backgroundColor: kEmerald,
                  child: Text(
                    widget.account.name.trim().isEmpty ? '?' : widget.account.name.trim()[0].toUpperCase(),
                    style: const TextStyle(color: kGold, fontWeight: FontWeight.w800, fontSize: 22),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.account.name, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16, color: nightOf(context) ? kNightText : kEmeraldDark)),
                      const SizedBox(height: 2),
                      Text(widget.account.phone, textDirection: TextDirection.ltr, style: TextStyle(color: nightOf(context) ? kNightMuted : kMuted, fontSize: 13)),
                      Text('#${widget.account.id}', style: TextStyle(color: nightOf(context) ? kNightMuted : kMuted, fontSize: 11)),
                    ],
                  ),
                ),
                const Icon(Icons.verified_user_rounded, color: kGold, size: 28),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // اللغة
          PremiumCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionHeader(icon: Icons.translate_rounded, title: S.languageSection),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(child: _langButton(AppLang.ar, S.arabic, isAr)),
                    const SizedBox(width: 10),
                    Expanded(child: _langButton(AppLang.fr, S.french, !isAr)),
                  ],
                ),
                const SizedBox(height: 8),
                Text(S.languageNote, style: TextStyle(fontSize: 10.5, color: nightOf(context) ? kNightMuted : kMuted)),
              ],
            ),
          ),
          // المظهر
          ValueListenableBuilder<ThemeMode>(
            valueListenable: AppThemeMode.instance,
            builder: (context, themeMode, _) {
              return PremiumCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SectionHeader(icon: Icons.dark_mode_rounded, title: S.appearanceSection),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(child: _modeButton(ThemeMode.light, Icons.light_mode_rounded, S.themeLight, themeMode)),
                        const SizedBox(width: 8),
                        Expanded(child: _modeButton(ThemeMode.dark, Icons.dark_mode_rounded, S.themeDark, themeMode)),
                        const SizedBox(width: 8),
                        Expanded(child: _modeButton(ThemeMode.system, Icons.brightness_auto_rounded, S.themeSystem, themeMode)),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(S.themeNote, style: TextStyle(fontSize: 10.5, color: nightOf(context) ? kNightMuted : kMuted)),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 12),

          // الحماية
          PremiumCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionHeader(icon: Icons.shield_rounded, title: S.securitySection),
                const SizedBox(height: 10),
                SecondaryButton(label: S.changePin, icon: Icons.lock_reset_rounded, onPressed: _busy ? null : _changePin),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // النسخ الاحتياطي
          PremiumCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionHeader(icon: Icons.backup_rounded, title: S.backupSection),
                const SizedBox(height: 10),
                PrimaryButton(label: S.exportDb, icon: Icons.storage_rounded, onPressed: _busy ? null : _exportDb),
                const SizedBox(height: 8),
                SecondaryButton(label: S.exportJson, icon: Icons.data_object_rounded, onPressed: _busy ? null : _exportJson),
                const SizedBox(height: 8),
                SecondaryButton(label: S.restoreFromFile, icon: Icons.settings_backup_restore_rounded, onPressed: _busy ? null : _restore),
                const SizedBox(height: 8),
                Text(S.restoreNote, style: TextStyle(fontSize: 10.5, color: nightOf(context) ? kNightMuted : kMuted)),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // خدمة OTP عبر WhatsApp
          PremiumCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionHeader(
                  icon: Icons.message_rounded,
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
                Text(S.otpSetupBody, style: TextStyle(fontSize: 11, color: nightOf(context) ? kNightMuted : kMuted, height: 1.55)),
                const SizedBox(height: 10),
                TextField(
                  controller: _url,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(labelText: S.supabaseUrl, hintText: 'https://xxxx.supabase.co', isDense: true),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _anonKey,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(labelText: S.anonKey, hintText: 'eyJhbGciOi...', isDense: true),
                ),
                const SizedBox(height: 8),
                SecondaryButton(label: S.saveOtpSetup, icon: Icons.save_rounded, onPressed: _saveOtp),
                const SizedBox(height: 8),
                if (_otpConfigured)
                  SecondaryButton(label: S.testOtpSend, icon: Icons.send_rounded, onPressed: _busy ? null : _testOtp),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // عن التطبيق
          PremiumCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SectionHeader(icon: Icons.info_rounded, title: S.aboutSection),
                const SizedBox(height: 10),
                Text(S.appVersion, style: TextStyle(fontWeight: FontWeight.w700, color: nightOf(context) ? kNightText : kEmeraldDark)),
                const SizedBox(height: 4),
                Text(S.dataLocalNote, style: TextStyle(fontSize: 11, color: nightOf(context) ? kNightMuted : kMuted, height: 1.5)),
              ],
            ),
          ),
          const SizedBox(height: 16),

          // تسجيل الخروج
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _logout,
              style: OutlinedButton.styleFrom(
                foregroundColor: kBad,
                side: const BorderSide(color: kBad, width: 1.5),
                minimumSize: const Size.fromHeight(54),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
              icon: const Icon(Icons.logout_rounded),
              label: Text(S.logout, style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _modeButton(ThemeMode mode, IconData icon, String label, ThemeMode current) {
    final selected = current == mode;
    final night = nightOf(context);
    return GestureDetector(
      onTap: () => _setTheme(mode),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          gradient: selected ? kGoldGradient : null,
          color: selected ? null : (night ? kNightSurfaceHigh : Colors.white),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? kGold : (night ? kNightBorder : const Color(0xFFE3DFD0)), width: selected ? 2 : 1),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: selected ? kEmeraldDark : (night ? kNightMuted : kMuted)),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: selected ? kEmeraldDark : (night ? kNightMuted : kMuted),
                ),
              ),
            ],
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

  Widget _langButton(AppLang lang, String label, bool selected) {
    return GestureDetector(
      onTap: () async {
        AppLanguage.instance.setLang(lang);
        await widget.auth.setLang(lang == AppLang.ar ? 'ar' : 'fr');
        setState(() {});
      },
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          gradient: selected ? kGoldGradient : null,
          color: selected ? null : (nightOf(context) ? kNightSurfaceHigh : Colors.white),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? kGold : (nightOf(context) ? kNightBorder : const Color(0xFFE3DFD0)), width: selected ? 2 : 1),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: selected ? kEmeraldDark : (nightOf(context) ? kNightMuted : kMuted),
            ),
          ),
        ),
      ),
    );
  }
}
