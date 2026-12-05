import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/formatters.dart';

/// المعرّف الرسمي الدائم لقناة الإصدارات الموقعة بمفتاح Release ثابت
const String kOfficialReleasePackageId = 'ma.hesabati.app';

/// الرابط الرسمي الثابت لملف بيان الإصدارات عبر HTTPS على GitHub Releases
const String kDefaultUpdateManifestUrl = String.fromEnvironment(
  'HESABATI_UPDATE_URL',
  defaultValue:
      'https://github.com/jadzd70-a11y/Hesabati/releases/latest/download/version.json',
);

/// معلومات النسخة المثبتة حالياً على جهاز المستخدم (تُقرأ من Android PackageManager مباشرة)
class InstalledAppInfo {
  final String packageId;
  final String versionName;
  final int versionCode;
  final String signingCertSha256;
  final bool isDebugSigned;
  final bool canInstallPackages;

  const InstalledAppInfo({
    required this.packageId,
    required this.versionName,
    required this.versionCode,
    required this.signingCertSha256,
    required this.isDebugSigned,
    required this.canInstallPackages,
  });

  String get normalizedCertSha256 =>
      signingCertSha256.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();

  String get formattedVersion =>
      toWesternDigits('$versionName ($versionCode)');
}

/// نتيجة فحص أرشيف APK المحمّل قبل تمريره لمثبّت أندرويد الرسمي
class VerifiedArchiveInfo {
  final bool validArchive;
  final String packageId;
  final String versionName;
  final int versionCode;
  final String signingCertSha256;
  final bool isDebugSigned;
  final bool packageMatches;
  final bool signatureMatches;
  final String? failureReason;

  const VerifiedArchiveInfo({
    required this.validArchive,
    required this.packageId,
    required this.versionName,
    required this.versionCode,
    required this.signingCertSha256,
    required this.isDebugSigned,
    required this.packageMatches,
    required this.signatureMatches,
    this.failureReason,
  });

  String get normalizedCertSha256 =>
      signingCertSha256.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();
}

/// بيان الإصدار المركزي المنشور عبر HTTPS (version.json)
class ReleaseManifest {
  final String appName;
  final String packageId;
  final String versionName;
  final int versionCode;
  final int minSupportedVersionCode;
  final String releaseDate;
  final String apkUrl;
  final int? apkSizeBytes;
  final String sha256;
  final String? signingCertSha256;
  final List<String> changelogAr;
  final List<String> changelogFr;

  const ReleaseManifest({
    required this.appName,
    required this.packageId,
    required this.versionName,
    required this.versionCode,
    required this.minSupportedVersionCode,
    required this.releaseDate,
    required this.apkUrl,
    this.apkSizeBytes,
    required this.sha256,
    this.signingCertSha256,
    required this.changelogAr,
    required this.changelogFr,
  });

  String get normalizedSha256 =>
      sha256.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '').toUpperCase();

  String? get normalizedSigningCertSha256 {
    if (signingCertSha256 == null || signingCertSha256!.trim().isEmpty) {
      return null;
    }
    return signingCertSha256!
        .replaceAll(RegExp(r'[^0-9A-Fa-f]'), '')
        .toUpperCase();
  }

  String get formattedVersion =>
      toWesternDigits('$versionName ($versionCode)');

  factory ReleaseManifest.fromJson(Map<String, dynamic> json) {
    final rawVersionName = (json['versionName'] ?? json['version'] ?? '')
        .toString()
        .trim();
    final rawCode = json['versionCode'];
    final versionCode = rawCode is int
        ? rawCode
        : int.tryParse(rawCode?.toString() ?? '');
    if (rawVersionName.isEmpty || versionCode == null || versionCode <= 0) {
      throw const UpdateException(
        UpdateErrorCode.invalidManifest,
        'بيان التحديث غير صالح: رقم الإصدار أو Version Code مفقود.',
        'Manifeste invalide : version ou versionCode manquant.',
      );
    }

    final minRaw = json['minSupportedVersionCode'] ?? 1;
    final minCode = minRaw is int
        ? minRaw
        : (int.tryParse(minRaw.toString()) ?? 1);

    final apkUrl = (json['apkUrl'] ?? '').toString().trim();
    final parsedUri = Uri.tryParse(apkUrl);
    if (parsedUri == null || parsedUri.scheme.toLowerCase() != 'https' || parsedUri.host.isEmpty) {
      throw const UpdateException(
        UpdateErrorCode.insecureUrl,
        'تم رفض رابط التحديث لأنه لا يستخدم بروتوكول HTTPS الآمن.',
        'Lien de mise à jour refusé : HTTPS obligatoire.',
      );
    }

    final rawSha = (json['sha256'] ?? '')
        .toString()
        .replaceAll(RegExp(r'[^0-9A-Fa-f]'), '')
        .toUpperCase();
    if (rawSha.length != 64) {
      throw const UpdateException(
        UpdateErrorCode.invalidManifest,
        'بيان التحديث لا يحتوي على بصمة SHA-256 صالحة.',
        'Empreinte SHA-256 invalide dans le manifeste.',
      );
    }

    final rawCertSha = json['signingCertSha256']?.toString();
    if (rawCertSha != null && rawCertSha.trim().isNotEmpty) {
      final cleanCert = rawCertSha.replaceAll(RegExp(r'[^0-9A-Fa-f]'), '');
      if (cleanCert.length != 64) {
        throw const UpdateException(
          UpdateErrorCode.invalidManifest,
          'بصمة شهادة التوقيع في بيان التحديث غير صالحة.',
          'Empreinte du certificat de signature invalide.',
        );
      }
    }

    final packageId = (json['packageId'] ?? kOfficialReleasePackageId)
        .toString()
        .trim();
    final releaseDate = (json['releaseDate'] ?? '').toString().trim();
    final sizeRaw = json['apkSizeBytes'];
    final apkSizeBytes = sizeRaw is int
        ? sizeRaw
        : int.tryParse(sizeRaw?.toString() ?? '');

    List<String> parseList(dynamic v) {
      if (v is List) {
        return v
            .map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty)
            .toList();
      }
      if (v is String && v.trim().isNotEmpty) {
        return v
            .split('\n')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
      }
      return const [];
    }

    final notesAr = parseList(json['changelogAr'] ?? json['changelog']);
    final notesFr = parseList(json['changelogFr'] ?? json['changelog']);

    return ReleaseManifest(
      appName: (json['appName'] ?? 'Hesabati').toString(),
      packageId: packageId,
      versionName: rawVersionName,
      versionCode: versionCode,
      minSupportedVersionCode: minCode,
      releaseDate: releaseDate,
      apkUrl: apkUrl,
      apkSizeBytes: apkSizeBytes,
      sha256: rawSha,
      signingCertSha256: rawCertSha,
      changelogAr: notesAr,
      changelogFr: notesFr.isEmpty ? notesAr : notesFr,
    );
  }

  Map<String, dynamic> toJson() => {
        'appName': appName,
        'packageId': packageId,
        'versionName': versionName,
        'versionCode': versionCode,
        'minSupportedVersionCode': minSupportedVersionCode,
        'releaseDate': releaseDate,
        'apkUrl': apkUrl,
        if (apkSizeBytes != null) 'apkSizeBytes': apkSizeBytes,
        'sha256': normalizedSha256,
        if (normalizedSigningCertSha256 != null)
          'signingCertSha256': normalizedSigningCertSha256,
        'changelogAr': changelogAr,
        'changelogFr': changelogFr,
      };
}

enum UpdateCheckStatus {
  updateAvailable,
  upToDate,
  offline,
  previewOrDebugChannel,
  incompatibleSignatureOrPackage,
  error,
}

class UpdateCheckResult {
  final UpdateCheckStatus status;
  final InstalledAppInfo installed;
  final ReleaseManifest? manifest;
  final String? errorAr;
  final String? errorFr;

  const UpdateCheckResult({
    required this.status,
    required this.installed,
    this.manifest,
    this.errorAr,
    this.errorFr,
  });

  bool get isMandatory =>
      manifest != null &&
      installed.versionCode < manifest!.minSupportedVersionCode;
}

enum UpdateErrorCode {
  offline,
  insecureUrl,
  networkFailure,
  cancelled,
  invalidManifest,
  sha256Mismatch,
  invalidApkArchive,
  packageIdMismatch,
  debugSignatureForbidden,
  signatureMismatch,
  versionDowngrade,
  installerError,
}

class UpdateException implements Exception {
  final UpdateErrorCode code;
  final String messageAr;
  final String messageFr;

  const UpdateException(this.code, this.messageAr, this.messageFr);

  String message({required bool isAr}) => isAr ? messageAr : messageFr;

  @override
  String toString() => 'UpdateException($code): $messageAr';
}

enum InstallerLaunchState {
  installerOpenedAwaitingConfirmation,
  permissionRequired,
}

/// رمز إلغاء تحميل التحديث الجاري بأمان
class UpdateCancelToken {
  bool _cancelled = false;
  void Function()? _onCancel;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _onCancel?.call();
  }

  void attach(void Function() cb) {
    _onCancel = cb;
    if (_cancelled) cb();
  }
}

/// جسر التجريد مع نظام أندرويد (يسهّل الاختبار الآلي الكامل دون محاكي أندرويد)
abstract class UpdatePlatformBridge {
  Future<InstalledAppInfo> getInstalledAppInfo();
  Future<VerifiedArchiveInfo> verifyDownloadedApk(String apkPath);
  Future<bool> canRequestPackageInstalls();
  Future<void> openUnknownSourcesSettings();
  Future<InstallerLaunchState> launchAndroidInstaller(String apkPath);
}

class MethodChannelUpdateBridge implements UpdatePlatformBridge {
  static const MethodChannel _channel = MethodChannel('hesabati/updater');

  const MethodChannelUpdateBridge();

  @override
  Future<InstalledAppInfo> getInstalledAppInfo() async {
    if (!Platform.isAndroid) {
      return const InstalledAppInfo(
        packageId: kOfficialReleasePackageId,
        versionName: '1.1.0',
        versionCode: 6,
        signingCertSha256: '',
        isDebugSigned: true,
        canInstallPackages: false,
      );
    }
    final raw = await _channel.invokeMapMethod<String, dynamic>('getInstalledAppInfo');
    if (raw == null) {
      throw const UpdateException(
        UpdateErrorCode.installerError,
        'تعذّر قراءة معلومات النسخة المثبتة من النظام.',
        'Impossible de lire les informations de l’application installée.',
      );
    }
    return InstalledAppInfo(
      packageId: (raw['packageId'] ?? '').toString(),
      versionName: (raw['versionName'] ?? '1.0.0').toString(),
      versionCode: (raw['versionCode'] as num?)?.toInt() ?? 1,
      signingCertSha256: (raw['signingCertSha256'] ?? '').toString(),
      isDebugSigned: raw['isDebugSigned'] == true,
      canInstallPackages: raw['canInstallPackages'] == true,
    );
  }

  @override
  Future<VerifiedArchiveInfo> verifyDownloadedApk(String apkPath) async {
    final raw = await _channel.invokeMapMethod<String, dynamic>(
      'verifyDownloadedApk',
      {'apkPath': apkPath},
    );
    if (raw == null || raw['validArchive'] != true) {
      return VerifiedArchiveInfo(
        validArchive: false,
        packageId: '',
        versionName: '',
        versionCode: 0,
        signingCertSha256: '',
        isDebugSigned: false,
        packageMatches: false,
        signatureMatches: false,
        failureReason: raw?['reason']?.toString() ?? 'INVALID_APK_ARCHIVE',
      );
    }
    return VerifiedArchiveInfo(
      validArchive: true,
      packageId: (raw['packageId'] ?? '').toString(),
      versionName: (raw['versionName'] ?? '').toString(),
      versionCode: (raw['versionCode'] as num?)?.toInt() ?? 0,
      signingCertSha256: (raw['signingCertSha256'] ?? '').toString(),
      isDebugSigned: raw['isDebugSigned'] == true,
      packageMatches: raw['packageMatches'] == true,
      signatureMatches: raw['signatureMatches'] == true,
    );
  }

  @override
  Future<bool> canRequestPackageInstalls() async {
    if (!Platform.isAndroid) return false;
    final ok = await _channel.invokeMethod<bool>('canRequestPackageInstalls');
    return ok == true;
  }

  @override
  Future<void> openUnknownSourcesSettings() async {
    if (!Platform.isAndroid) return;
    await _channel.invokeMethod<void>('openUnknownSourcesSettings');
  }

  @override
  Future<InstallerLaunchState> launchAndroidInstaller(String apkPath) async {
    final status = await _channel.invokeMethod<String>(
      'launchAndroidInstaller',
      {'apkPath': apkPath},
    );
    if (status == 'NEED_INSTALL_PERMISSION') {
      return InstallerLaunchState.permissionRequired;
    }
    return InstallerLaunchState.installerOpenedAwaitingConfirmation;
  }
}

/// تجريد جلب الشبكة عبر HTTPS ليتمكن الاختبار الآلي من محاكاة كافة حالات الشبكة وانقطاعها
abstract class SecureUpdateTransport {
  Future<bool> hasInternetConnection(Uri manifestUri);
  Future<({int statusCode, String body})> fetchHttpsText(Uri uri);
  Future<void> downloadHttpsFile({
    required Uri uri,
    required File destination,
    required void Function(int receivedBytes, int totalBytes) onProgress,
    UpdateCancelToken? cancelToken,
  });
}

class DefaultHttpsUpdateTransport implements SecureUpdateTransport {
  final Duration connectTimeout;
  final int maxRedirects;

  const DefaultHttpsUpdateTransport({
    this.connectTimeout = const Duration(seconds: 12),
    this.maxRedirects = 6,
  });

  static void _enforceHttps(Uri uri) {
    if (uri.scheme.toLowerCase() != 'https' || uri.host.isEmpty) {
      throw const UpdateException(
        UpdateErrorCode.insecureUrl,
        'يُشترط استخدام اتصال HTTPS آمن ومشفّر حصراً للتحديثات.',
        'Une connexion HTTPS sécurisée est strictement requise.',
      );
    }
  }

  @override
  Future<bool> hasInternetConnection(Uri manifestUri) async {
    try {
      final result = await InternetAddress.lookup(manifestUri.host)
          .timeout(const Duration(seconds: 5));
      return result.isNotEmpty && result.first.rawAddress.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<HttpClientResponse> _openFollowingHttpsRedirects(
    HttpClient client,
    Uri initialUri,
  ) async {
    _enforceHttps(initialUri);
    Uri current = initialUri;
    for (int hop = 0; hop <= maxRedirects; hop++) {
      final req = await client.getUrl(current).timeout(connectTimeout);
      req.followRedirects = false;
      req.headers.set(HttpHeaders.acceptHeader, 'application/json, application/octet-stream, */*');
      req.headers.set(HttpHeaders.userAgentHeader, 'Hesabati-OTA-Updater/1.0');
      final resp = await req.close().timeout(connectTimeout);
      if (resp.isRedirect ||
          resp.statusCode == HttpStatus.movedPermanently ||
          resp.statusCode == HttpStatus.found ||
          resp.statusCode == HttpStatus.seeOther ||
          resp.statusCode == HttpStatus.temporaryRedirect ||
          resp.statusCode == HttpStatus.permanentRedirect) {
        final loc = resp.headers.value(HttpHeaders.locationHeader);
        await resp.drain<void>();
        if (loc == null || loc.trim().isEmpty) {
          throw const UpdateException(
            UpdateErrorCode.networkFailure,
            'رد إعادة توجيه غير مكتمل من خادم التحديثات.',
            'Redirection incomplète depuis le serveur de mise à jour.',
          );
        }
        current = current.resolve(loc);
        // التحقق الصارم من بقاء كل إعادة توجيه على HTTPS حصراً
        _enforceHttps(current);
        continue;
      }
      return resp;
    }
    throw const UpdateException(
      UpdateErrorCode.networkFailure,
      'تجاوز عدد مرات إعادة التوجيه المسموح به.',
      'Trop de redirections réseau.',
    );
  }

  @override
  Future<({int statusCode, String body})> fetchHttpsText(Uri uri) async {
    _enforceHttps(uri);
    final client = HttpClient()..connectionTimeout = connectTimeout;
    try {
      final resp = await _openFollowingHttpsRedirects(client, uri);
      final body = await utf8.decodeStream(resp).timeout(const Duration(seconds: 15));
      return (statusCode: resp.statusCode, body: body);
    } on UpdateException {
      rethrow;
    } catch (_) {
      throw const UpdateException(
        UpdateErrorCode.networkFailure,
        'تعذّر الاتصال بمصدر التحديثات عبر HTTPS. تحقق من الإنترنت وحاول مجدداً.',
        'Impossible de joindre le serveur HTTPS de mise à jour.',
      );
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<void> downloadHttpsFile({
    required Uri uri,
    required File destination,
    required void Function(int receivedBytes, int totalBytes) onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    _enforceHttps(uri);
    final client = HttpClient()..connectionTimeout = connectTimeout;
    IOSink? sink;
    cancelToken?.attach(() => client.close(force: true));

    try {
      final resp = await _openFollowingHttpsRedirects(client, uri);
      if (resp.statusCode != HttpStatus.ok) {
        await resp.drain<void>();
        throw UpdateException(
          UpdateErrorCode.networkFailure,
          toWesternDigits('فشل تحميل ملف التحديث (رمز الاستجابة ${resp.statusCode}).'),
          toWesternDigits('Échec du téléchargement APK (HTTP ${resp.statusCode}).'),
        );
      }

      final total = resp.contentLength;
      int received = 0;
      await destination.parent.create(recursive: true);
      sink = destination.openWrite();

      await for (final chunk in resp.timeout(const Duration(seconds: 30))) {
        if (cancelToken?.isCancelled == true) {
          throw const UpdateException(
            UpdateErrorCode.cancelled,
            'تم إلغاء تحميل التحديث.',
            'Téléchargement annulé.',
          );
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (received <= 0 || (total > 0 && received != total)) {
        throw const UpdateException(
          UpdateErrorCode.networkFailure,
          'انقطع التحميل قبل اكتمال ملف التحديث. يرجى إعادة المحاولة.',
          'Téléchargement interrompu avant la fin. Veuillez réessayer.',
        );
      }
    } on UpdateException {
      await sink?.close();
      if (await destination.exists()) {
        try {
          await destination.delete();
        } catch (_) {}
      }
      rethrow;
    } catch (_) {
      await sink?.close();
      if (await destination.exists()) {
        try {
          await destination.delete();
        } catch (_) {}
      }
      if (cancelToken?.isCancelled == true) {
        throw const UpdateException(
          UpdateErrorCode.cancelled,
          'تم إلغاء تحميل التحديث.',
          'Téléchargement annulé.',
        );
      }
      throw const UpdateException(
        UpdateErrorCode.networkFailure,
        'انقطع الاتصال بالإنترنت أثناء تحميل التحديث. يمكنك إعادة المحاولة بأمان.',
        'Connexion interrompue pendant le téléchargement. Vous pouvez réessayer.',
      );
    } finally {
      client.close(force: true);
    }
  }
}

/// الخدمة المركزية لإدارة وفحص وتحميل وتوثيق التحديثات المباشرة لتطبيق حساباتي
class AppUpdateService {
  final String manifestUrl;
  final UpdatePlatformBridge platformBridge;
  final SecureUpdateTransport transport;
  final Future<Directory> Function()? downloadDirectoryProvider;

  const AppUpdateService({
    this.manifestUrl = kDefaultUpdateManifestUrl,
    this.platformBridge = const MethodChannelUpdateBridge(),
    this.transport = const DefaultHttpsUpdateTransport(),
    this.downloadDirectoryProvider,
  });

  /// التحقق من وجود تحديث جديد (يلتزم بعدم البدء بأي تحديث ما لم تكن النسخة موقعة بمفتاح Release ثابت ومتطابق)
  Future<UpdateCheckResult> checkForUpdate() async {
    final installed = await platformBridge.getInstalledAppInfo();

    // حماية شرط الانتقال الآمن: النسخ التجريبية المعزولة أو الموقعة بمفتاح Debug مؤقت لا تبدأ تحديثاً غير متوافق
    if (installed.isDebugSigned || installed.packageId != kOfficialReleasePackageId) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.previewOrDebugChannel,
        installed: installed,
      );
    }

    final uri = Uri.tryParse(manifestUrl.trim());
    if (uri == null || uri.scheme.toLowerCase() != 'https' || uri.host.isEmpty) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        installed: installed,
        errorAr: 'رابط مصدر التحديثات غير صالح أو لا يستخدم HTTPS.',
        errorFr: 'URL de mise à jour invalide (HTTPS requis).',
      );
    }

    final online = await transport.hasInternetConnection(uri);
    if (!online) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.offline,
        installed: installed,
      );
    }

    try {
      final resp = await transport.fetchHttpsText(uri);
      // في حال لم يُنشر أي Release بعد على GitHub Releases يعيد 404 → نعدّه لا يوجد تحديث جديد بهدوء
      if (resp.statusCode == HttpStatus.notFound) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          installed: installed,
        );
      }
      if (resp.statusCode != HttpStatus.ok) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.error,
          installed: installed,
          errorAr: toWesternDigits('تعذّر قراءة بيان التحديثات (HTTP ${resp.statusCode}).'),
          errorFr: toWesternDigits('Erreur serveur de mise à jour (HTTP ${resp.statusCode}).'),
        );
      }

      final decoded = jsonDecode(resp.body);
      if (decoded is! Map<String, dynamic>) {
        throw const UpdateException(
          UpdateErrorCode.invalidManifest,
          'صيغة ملف بيان الإصدارات غير صالحة.',
          'Format JSON du manifeste invalide.',
        );
      }

      final manifest = ReleaseManifest.fromJson(decoded);

      // إذا كان الإصدار المنشور مساوياً أو أقدم من الإصدار الحالي → لا يوجد تحديث
      if (manifest.versionCode <= installed.versionCode) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.upToDate,
          installed: installed,
          manifest: manifest,
        );
      }

      // التحقق المسبق من تطابق معرّف الحزمة وبصمة التوقيع المنشورة قبل عرض التحديث
      if (manifest.packageId != installed.packageId) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.incompatibleSignatureOrPackage,
          installed: installed,
          manifest: manifest,
          errorAr: 'معرّف الحزمة في الإصدار المنشور لا يطابق التطبيق المثبّت، تم حجب التحديث لحماية بياناتك.',
          errorFr: 'L’identifiant du paquet publié diffère de l’application installée.',
        );
      }

      final expectedCert = manifest.normalizedSigningCertSha256;
      if (expectedCert != null &&
          installed.normalizedCertSha256.isNotEmpty &&
          expectedCert != installed.normalizedCertSha256) {
        return UpdateCheckResult(
          status: UpdateCheckStatus.incompatibleSignatureOrPackage,
          installed: installed,
          manifest: manifest,
          errorAr: 'شهادة التوقيع الرقمية للإصدار المنشور لا تطابق شهادة التطبيق المثبّت، تم منع التحديث لتفادي أي تعارض.',
          errorFr: 'Le certificat de signature publié ne correspond pas à l’application installée.',
        );
      }

      return UpdateCheckResult(
        status: UpdateCheckStatus.updateAvailable,
        installed: installed,
        manifest: manifest,
      );
    } on UpdateException catch (e) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        installed: installed,
        errorAr: e.messageAr,
        errorFr: e.messageFr,
      );
    } catch (_) {
      return UpdateCheckResult(
        status: UpdateCheckStatus.error,
        installed: installed,
        errorAr: 'حدث خطأ أثناء قراءة بيانات التحديث. يرجى المحاولة لاحقاً.',
        errorFr: 'Erreur lors de la lecture des informations de mise à jour.',
      );
    }
  }

  /// حساب بصمة SHA-256 الفعلية لملف محمّل على القرص (بالتدفق دون استهلاك الذاكرة)
  static Future<String> computeFileSha256(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
  }

  /// تحميل ملف الـ APK عبر HTTPS والتحقق الصارم من SHA-256 و Package ID والتوقيع الرقمي
  Future<File> downloadAndVerifyUpdate({
    required ReleaseManifest manifest,
    required InstalledAppInfo installed,
    required void Function(int receivedBytes, int totalBytes) onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    final apkUri = Uri.tryParse(manifest.apkUrl.trim());
    if (apkUri == null || apkUri.scheme.toLowerCase() != 'https') {
      throw const UpdateException(
        UpdateErrorCode.insecureUrl,
        'رابط ملف الـ APK غير آمن (يجب أن يبدأ بـ https://).',
        'Lien APK non sécurisé (HTTPS requis).',
      );
    }

    final baseDir = downloadDirectoryProvider != null
        ? await downloadDirectoryProvider!()
        : await getTemporaryDirectory();
    final otaDir = Directory(p.join(baseDir.path, 'ota_updates'));
    await otaDir.create(recursive: true);

    // تنظيف أي ملفات تحديث مؤقتة قديمة لتوفير المساحة
    await for (final entity in otaDir.list()) {
      if (entity is File) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }

    final partFile = File(
      p.join(otaDir.path, 'hesabati_v${manifest.versionCode}.apk.part'),
    );
    final finalApkFile = File(
      p.join(otaDir.path, 'hesabati_v${manifest.versionCode}.apk'),
    );

    await transport.downloadHttpsFile(
      uri: apkUri,
      destination: partFile,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );

    // 1) التحقق الإلزامي من بصمة SHA-256 للملف المحمّل قبل أي خطوة أخرى
    final actualSha256 = await computeFileSha256(partFile);
    if (actualSha256 != manifest.normalizedSha256) {
      try {
        await partFile.delete();
      } catch (_) {}
      throw const UpdateException(
        UpdateErrorCode.sha256Mismatch,
        'فشل التحقق الأمني: بصمة SHA-256 لملف الـ APK المحمّل غير مطابقة للبصمة الرسمية المنشورة. تم حذف الملف لحماية جهازك.',
        'Échec de sécurité : l’empreinte SHA-256 du fichier téléchargé ne correspond pas. Fichier supprimé.',
      );
    }

    await partFile.rename(finalApkFile.path);

    // 2) التحقق الأصلي في أندرويد من سلامة الأرشيف وتطابق Package ID وشهادة التوقيع الرقمية
    final archiveCheck = await platformBridge.verifyDownloadedApk(finalApkFile.path);
    if (!archiveCheck.validArchive) {
      await _safeDelete(finalApkFile);
      throw const UpdateException(
        UpdateErrorCode.invalidApkArchive,
        'ملف الحزمة المحمّل تالف أو غير صالح للتثبيت على أندرويد.',
        'L’archive APK téléchargée est corrompue ou invalide.',
      );
    }

    if (!archiveCheck.packageMatches ||
        archiveCheck.packageId != installed.packageId ||
        archiveCheck.packageId != manifest.packageId) {
      await _safeDelete(finalApkFile);
      throw const UpdateException(
        UpdateErrorCode.packageIdMismatch,
        'تم منع التثبيت: معرّف الحزمة داخل ملف الـ APK لا يطابق تطبيق حساباتي المثبّت.',
        'Installation bloquée : le Package ID de l’APK ne correspond pas à l’application installée.',
      );
    }

    if (archiveCheck.isDebugSigned) {
      await _safeDelete(finalApkFile);
      throw const UpdateException(
        UpdateErrorCode.debugSignatureForbidden,
        'تم منع التثبيت: ملف التحديث موقّع بمفتاح Debug مؤقت وليس بمفتاح Release الرسمي الثابت.',
        'Installation bloquée : APK signé avec une clé Debug temporaire.',
      );
    }

    if (!archiveCheck.signatureMatches ||
        (manifest.normalizedSigningCertSha256 != null &&
            archiveCheck.normalizedCertSha256 != manifest.normalizedSigningCertSha256)) {
      await _safeDelete(finalApkFile);
      throw const UpdateException(
        UpdateErrorCode.signatureMismatch,
        'تم منع التثبيت: شهادة التوقيع الرقمية لملف التحديث لا تطابق شهادة التطبيق المثبّت. بياناتك محفوظة ولم يتم المساس بها.',
        'Installation bloquée : le certificat de signature de l’APK diffère de l’application installée.',
      );
    }

    if (archiveCheck.versionCode <= installed.versionCode) {
      await _safeDelete(finalApkFile);
      throw const UpdateException(
        UpdateErrorCode.versionDowngrade,
        'رقم إصدار الحزمة المحمّلة ليس أحدث من الإصدار المثبّت حالياً.',
        'La version téléchargée n’est pas plus récente que la version installée.',
      );
    }

    return finalApkFile;
  }

  /// فتح مثبّت حزم أندرويد الرسمي لتأكيد التثبيت من قبل المستخدم
  Future<InstallerLaunchState> openOfficialInstaller(File verifiedApk) {
    return platformBridge.launchAndroidInstaller(verifiedApk.path);
  }

  Future<void> _safeDelete(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }
}
