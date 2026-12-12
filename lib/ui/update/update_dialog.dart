import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../services/app_update_service.dart';
import '../design/adaptive.dart';

/// منسّق واجهة التحديثات المباشرة (الفحص التلقائي الصامت عند الفتح + الفحص اليدوي من الإعدادات)
class AppUpdateCoordinator {
  static bool _checkedThisSession = false;

  static void resetSessionState() {
    _checkedThisSession = false;
  }

  /// فحص تلقائي صامت عند فتح التطبيق: لا يعرض أي نافذة إلا عند توفر إصدار أحدث متوافق فعلياً
  static Future<void> checkOnStartup(
    BuildContext context, {
    AppUpdateService service = const AppUpdateService(),
  }) async {
    if (_checkedThisSession) return;
    _checkedThisSession = true;

    try {
      final res = await service.checkForUpdate();
      if (!context.mounted) return;
      if (res.status == UpdateCheckStatus.updateAvailable && res.manifest != null) {
        await showUpdateAvailableDialog(
          context,
          installed: res.installed,
          manifest: res.manifest!,
          isMandatory: res.isMandatory,
          service: service,
        );
      }
    } catch (_) {
      // صامت تماماً عند الفتح التلقائي لعدم إزعاج المستخدم
    }
  }

  /// فحص يدوي بطلب المستخدم من شاشة الإعدادات («التحقق من وجود تحديث»)
  static Future<void> checkFromSettings(
    BuildContext context, {
    AppUpdateService service = const AppUpdateService(),
  }) async {
    final isAr = AppLanguage.instance.value == AppLang.ar;

    // إظهار مؤشر فحص أنيق ريثما يكتمل الاتصال بـ HTTPS
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: Dialog(
          backgroundColor: const Color(0xFFFFFEFA),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 22),
            child: Row(
              children: [
                const SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(strokeWidth: 2.8, color: kEmerald),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    S.checkingForUpdates,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      color: appText(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    UpdateCheckResult res;
    try {
      res = await service.checkForUpdate();
    } finally {
      if (context.mounted && Navigator.of(context, rootNavigator: true).canPop()) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }

    if (!context.mounted) return;

    switch (res.status) {
      case UpdateCheckStatus.updateAvailable:
        if (res.manifest != null) {
          await showUpdateAvailableDialog(
            context,
            installed: res.installed,
            manifest: res.manifest!,
            isMandatory: res.isMandatory,
            service: service,
          );
        }
        break;
      case UpdateCheckStatus.upToDate:
        await _showStatusDialog(
          context,
          icon: Icons.verified_rounded,
          iconColor: kEmerald,
          title: S.upToDateTitle,
          message: S.upToDateExplain,
          installed: res.installed,
        );
        break;
      case UpdateCheckStatus.offline:
        await _showStatusDialog(
          context,
          icon: Icons.wifi_off_rounded,
          iconColor: const Color(0xFFB8841E),
          title: S.checkForUpdatesItem,
          message: S.updateOfflineMsg,
          installed: res.installed,
          onRetry: () => checkFromSettings(context, service: service),
        );
        break;
      case UpdateCheckStatus.previewOrDebugChannel:
        await _showStatusDialog(
          context,
          icon: Icons.security_update_good_rounded,
          iconColor: const Color(0xFFB8841E),
          title: S.checkForUpdatesItem,
          message: S.previewChannelUpdateNote,
          installed: res.installed,
        );
        break;
      case UpdateCheckStatus.incompatibleSignatureOrPackage:
      case UpdateCheckStatus.error:
        final errMsg = isAr
            ? (res.errorAr ?? S.errorGeneric)
            : (res.errorFr ?? S.errorGeneric);
        await _showStatusDialog(
          context,
          icon: Icons.gpp_maybe_rounded,
          iconColor: kBad,
          title: S.checkForUpdatesItem,
          message: errMsg,
          installed: res.installed,
          onRetry: res.status == UpdateCheckStatus.error
              ? () => checkFromSettings(context, service: service)
              : null,
        );
        break;
    }
  }

  static Future<void> _showStatusDialog(
    BuildContext context, {
    required IconData icon,
    required Color iconColor,
    required String title,
    required String message,
    required InstalledAppInfo installed,
    VoidCallback? onRetry,
  }) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: const Color(0xFFFFFEFA),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: Color(0xFFD8AF49), width: 1.3),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 22, 20, 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: iconColor.withValues(alpha: 0.13),
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, color: iconColor, size: 30),
              ),
              const SizedBox(height: 12),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 16.5,
                  color: appText(context),
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: const Color(0xFFF5EFE0),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 5,
                  children: [
                    Text(
                      '${S.currentVersionLabel}:',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: kMuted,
                      ),
                    ),
                    Text(
                      installed.formattedVersion,
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                        color: appText(context),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Text(
                toWesternDigits(message),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  height: 1.45,
                  color: Color(0xFF475750),
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  if (onRetry != null)
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.of(ctx).pop();
                        onRetry();
                      },
                      style: FilledButton.styleFrom(
                        backgroundColor: kEmerald,
                        foregroundColor: kWhite,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: Text(S.retryDownloadBtn),
                    ),
                  FilledButton(
                    onPressed: () => Navigator.of(ctx).pop(),
                    style: FilledButton.styleFrom(
                      backgroundColor: onRetry == null ? kEmerald : const Color(0xFFEDE7D5),
                      foregroundColor: onRetry == null ? kWhite : kEmeraldDark,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: Text(S.okAgreeBtn),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// فتح نافذة التحديث المتوفر الأنيقة بالهوية الزمردية والذهبية
Future<void> showUpdateAvailableDialog(
  BuildContext context, {
  required InstalledAppInfo installed,
  required ReleaseManifest manifest,
  required bool isMandatory,
  AppUpdateService service = const AppUpdateService(),
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: !isMandatory,
    builder: (ctx) => UpdateAvailableDialog(
      installed: installed,
      manifest: manifest,
      isMandatory: isMandatory,
      service: service,
    ),
  );
}

enum _DialogStage {
  idle,
  downloading,
  verifying,
  needInstallPermission,
  installerLaunched,
  failed,
}

class UpdateAvailableDialog extends StatefulWidget {
  final InstalledAppInfo installed;
  final ReleaseManifest manifest;
  final bool isMandatory;
  final AppUpdateService service;

  const UpdateAvailableDialog({
    super.key,
    required this.installed,
    required this.manifest,
    required this.isMandatory,
    this.service = const AppUpdateService(),
  });

  @override
  State<UpdateAvailableDialog> createState() => _UpdateAvailableDialogState();
}

class _UpdateAvailableDialogState extends State<UpdateAvailableDialog> {
  static const Color _kGoldBright = Color(0xFFF0CC6E);
  static const Color _kGoldFrame = Color(0xFFD8AF49);

  _DialogStage _stage = _DialogStage.idle;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  UpdateCancelToken? _cancelToken;
  File? _verifiedApkFile;
  String? _errorText;
  bool _isSecurityBlock = false;

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  double? get _progressFraction {
    final expectedTotal = _totalBytes > 0
        ? _totalBytes
        : (widget.manifest.apkSizeBytes ?? 0);
    if (expectedTotal <= 0) return null;
    return (_receivedBytes / expectedTotal).clamp(0.0, 1.0);
  }

  String _formatMegabytes(int bytes) {
    final mb = bytes / (1024 * 1024);
    return toWesternDigits('${mb.toStringAsFixed(1)} MB');
  }

  String _formattedReleaseDate(String rawDate) {
    if (rawDate.trim().isEmpty) return '';
    try {
      return formatDateLong(parseIso(rawDate.trim()));
    } catch (_) {
      return toWesternDigits(rawDate);
    }
  }

  Future<void> _startDownloadAndInstall() async {
    final isAr = AppLanguage.instance.value == AppLang.ar;
    final token = UpdateCancelToken();
    setState(() {
      _cancelToken = token;
      _stage = _DialogStage.downloading;
      _receivedBytes = 0;
      _totalBytes = widget.manifest.apkSizeBytes ?? 0;
      _errorText = null;
      _isSecurityBlock = false;
    });

    try {
      final apk = await widget.service.downloadAndVerifyUpdate(
        manifest: widget.manifest,
        installed: widget.installed,
        cancelToken: token,
        onProgress: (received, total) {
          if (!mounted) return;
          final effectiveTotal = total > 0 ? total : (widget.manifest.apkSizeBytes ?? 0);
          setState(() {
            _receivedBytes = received;
            _totalBytes = effectiveTotal;
            if (effectiveTotal > 0 && received >= effectiveTotal) {
              _stage = _DialogStage.verifying;
            }
          });
        },
      );

      if (!mounted) return;
      _verifiedApkFile = apk;
      await _triggerAndroidInstaller();
    } on UpdateException catch (e) {
      if (!mounted) return;
      if (e.code == UpdateErrorCode.cancelled) {
        setState(() => _stage = _DialogStage.idle);
        return;
      }
      final securityCodes = {
        UpdateErrorCode.sha256Mismatch,
        UpdateErrorCode.packageIdMismatch,
        UpdateErrorCode.debugSignatureForbidden,
        UpdateErrorCode.signatureMismatch,
        UpdateErrorCode.insecureUrl,
        UpdateErrorCode.versionDowngrade,
      };
      setState(() {
        _stage = _DialogStage.failed;
        _isSecurityBlock = securityCodes.contains(e.code);
        _errorText = e.message(isAr: isAr);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _stage = _DialogStage.failed;
        _isSecurityBlock = false;
        _errorText = S.errorGeneric;
      });
    }
  }

  Future<void> _triggerAndroidInstaller() async {
    final apk = _verifiedApkFile;
    if (apk == null) return;
    final isAr = AppLanguage.instance.value == AppLang.ar;
    try {
      final launchState = await widget.service.openOfficialInstaller(apk);
      if (!mounted) return;
      setState(() {
        _stage = launchState == InstallerLaunchState.permissionRequired
            ? _DialogStage.needInstallPermission
            : _DialogStage.installerLaunched;
      });
    } on UpdateException catch (e) {
      if (!mounted) return;
      setState(() {
        _stage = _DialogStage.failed;
        _errorText = e.message(isAr: isAr);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _stage = _DialogStage.failed;
        _errorText = S.errorGeneric;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final isAr = AppLanguage.instance.value == AppLang.ar;
    final notes = isAr ? widget.manifest.changelogAr : widget.manifest.changelogFr;
    final relDate = _formattedReleaseDate(widget.manifest.releaseDate);
    final canDismiss = !widget.isMandatory &&
        _stage != _DialogStage.downloading &&
        _stage != _DialogStage.verifying;

    return PopScope(
      canPop: canDismiss,
      child: Dialog(
        backgroundColor: const Color(0xFFFFFEFA),
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: const BorderSide(color: _kGoldFrame, width: 1.5),
        ),
        clipBehavior: Clip.antiAlias,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // الترويسة الزمردية الذهبية الأنيقة
              Container(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xFF095B43), Color(0xFF053C2C)],
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: kGold.withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(13),
                            border: Border.all(color: _kGoldFrame.withValues(alpha: 0.55)),
                          ),
                          child: const Icon(
                            Icons.system_update_rounded,
                            color: _kGoldBright,
                            size: 25,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                S.updateAvailableTitle,
                                style: const TextStyle(
                                  color: kWhite,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 15.5,
                                ),
                              ),
                              if (relDate.isNotEmpty) ...[
                                const SizedBox(height: 2),
                                Text(
                                  '${S.releaseDateLabel}: $relDate',
                                  style: TextStyle(
                                    color: kIvory.withValues(alpha: 0.85),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _versionPill(
                          label: S.newVersionLabel,
                          version: widget.manifest.formattedVersion,
                          bg: _kGoldBright,
                          fg: kEmeraldDark,
                        ),
                        _versionPill(
                          label: S.currentVersionLabel,
                          version: widget.installed.formattedVersion,
                          bg: kWhite.withValues(alpha: 0.12),
                          fg: kIvory,
                        ),
                        if (widget.isMandatory)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                            decoration: BoxDecoration(
                              color: const Color(0xFFD9534F),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              S.mandatoryUpdateBadge,
                              style: const TextStyle(
                                color: kWhite,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),

              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // مميزات ووصف التحديث الجديد
                    if (notes.isNotEmpty) ...[
                      Text(
                        S.whatsNewHeader,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                          color: appText(context),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF7F3E7),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFE4DEC9)),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (int i = 0; i < notes.length; i++) ...[
                              if (i > 0) const SizedBox(height: 6),
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Padding(
                                    padding: EdgeInsets.only(top: 3),
                                    child: Icon(
                                      Icons.check_circle_rounded,
                                      size: 15,
                                      color: kEmerald,
                                    ),
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Text(
                                      toWesternDigits(notes[i]),
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        height: 1.4,
                                        color: appText(context),
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],

                    // شارة حفظ البيانات والأمان
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                      decoration: BoxDecoration(
                        color: kEmerald.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.shield_rounded, size: 16, color: kEmerald),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  S.dataSafeUpdateNote,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w800,
                                    color: appText(context),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            '${S.securityVerifiedBadge} • SHA-256: ${widget.manifest.normalizedSha256.substring(0, 12)}...',
                            style: const TextStyle(
                              fontSize: 10.5,
                              color: kMuted,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),

                    // الحالة التفاعلية (أزرار البدء / شريط التحميل / التحقق / الإذن / تأكيد النظام)
                    _buildInteractiveStageArea(context),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _versionPill({
    required String label,
    required String version,
    required Color bg,
    required Color fg,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        children: [
          Text(
            '$label:',
            style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: fg),
          ),
          Text(
            version,
            textDirection: TextDirection.ltr,
            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w900, color: fg),
          ),
        ],
      ),
    );
  }

  Widget _buildInteractiveStageArea(BuildContext context) {
    switch (_stage) {
      case _DialogStage.idle:
        return Wrap(
          spacing: 10,
          runSpacing: 8,
          alignment: WrapAlignment.end,
          children: [
            if (!widget.isMandatory)
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: Text(
                  S.remindLaterBtn,
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    color: kMuted,
                  ),
                ),
              ),
            FilledButton.icon(
              onPressed: _startDownloadAndInstall,
              style: FilledButton.styleFrom(
                backgroundColor: kEmerald,
                foregroundColor: kWhite,
                padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              icon: const Icon(Icons.download_rounded, size: 19),
              label: Text(
                S.updateNowBtn,
                style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 14),
              ),
            ),
          ],
        );

      case _DialogStage.downloading:
        final frac = _progressFraction;
        final pctText = frac != null
            ? toWesternDigits('${(frac * 100).round()}%')
            : '...';
        final bytesText = _totalBytes > 0
            ? '${_formatMegabytes(_receivedBytes)} / ${_formatMegabytes(_totalBytes)}'
            : _formatMegabytes(_receivedBytes);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  S.downloadingUpdateLabel,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: appText(context),
                  ),
                ),
                Text(
                  pctText,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w900,
                    color: kEmerald,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: frac,
                minHeight: 10,
                backgroundColor: const Color(0xFFE7E1CE),
                color: kEmerald,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    bytesText,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: kMuted,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => _cancelToken?.cancel(),
                  child: Text(
                    S.cancel,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      color: kBad,
                    ),
                  ),
                ),
              ],
            ),
          ],
        );

      case _DialogStage.verifying:
        return Row(
          children: [
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: kEmerald),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                S.verifyingUpdateLabel,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: appText(context),
                ),
              ),
            ),
          ],
        );

      case _DialogStage.needInstallPermission:
        return Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: const Color(0xFFFFF8E6),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _kGoldFrame),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                S.grantInstallPermTitle,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 13.5,
                  color: appText(context),
                ),
              ),
              const SizedBox(height: 5),
              Text(
                S.grantInstallPermExplain,
                style: const TextStyle(fontSize: 12, height: 1.4, color: kEmeraldDark),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    onPressed: () async {
                      await widget.service.platformBridge.openUnknownSourcesSettings();
                    },
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFFB8841E),
                      foregroundColor: kWhite,
                    ),
                    icon: const Icon(Icons.settings_rounded, size: 17),
                    label: Text(S.openPermSettingsBtn),
                  ),
                  FilledButton.icon(
                    onPressed: _triggerAndroidInstaller,
                    style: FilledButton.styleFrom(
                      backgroundColor: kEmerald,
                      foregroundColor: kWhite,
                    ),
                    icon: const Icon(Icons.install_mobile_rounded, size: 17),
                    label: Text(S.continueInstallBtn),
                  ),
                ],
              ),
            ],
          ),
        );

      case _DialogStage.installerLaunched:
        return Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: kEmerald.withValues(alpha: 0.09),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: kEmerald.withValues(alpha: 0.45)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(Icons.install_mobile_rounded, color: kEmerald, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      S.installerOpenedTitle,
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 13.5,
                        color: appText(context),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                S.installerOpenedExplain,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: appText(context),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  if (!widget.isMandatory)
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(S.okAgreeBtn),
                    ),
                  FilledButton.icon(
                    onPressed: _triggerAndroidInstaller,
                    style: FilledButton.styleFrom(
                      backgroundColor: kEmerald,
                      foregroundColor: kWhite,
                    ),
                    icon: const Icon(Icons.open_in_new_rounded, size: 16),
                    label: Text(S.continueInstallBtn),
                  ),
                ],
              ),
            ],
          ),
        );

      case _DialogStage.failed:
        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: kBad.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: kBad.withValues(alpha: 0.35)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    _isSecurityBlock ? Icons.gpp_bad_rounded : Icons.error_outline_rounded,
                    color: kBad,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      toWesternDigits(_errorText ?? S.errorGeneric),
                      style: const TextStyle(
                        fontSize: 12,
                        height: 1.4,
                        fontWeight: FontWeight.w700,
                        color: kBad,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  if (!widget.isMandatory)
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text(S.cancel),
                    ),
                  if (!_isSecurityBlock)
                    FilledButton.icon(
                      onPressed: _startDownloadAndInstall,
                      style: FilledButton.styleFrom(
                        backgroundColor: kEmerald,
                        foregroundColor: kWhite,
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 17),
                      label: Text(S.retryDownloadBtn),
                    ),
                ],
              ),
            ],
          ),
        );
    }
  }
}
