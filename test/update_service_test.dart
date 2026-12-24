import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/formatters.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/reports_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/services/app_update_service.dart';
import 'package:hesabati/ui/main_shell.dart';
import 'package:hesabati/ui/settings/settings_screen.dart';
import 'package:hesabati/ui/update/update_dialog.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const String _kFakeReleaseCert =
    'A1B2C3D4E5F60718293A4B5C6D7E8F90A1B2C3D4E5F60718293A4B5C6D7E8F90';

String _sha256HexOfBytes(List<int> bytes) {
  final d = sha256.convert(bytes);
  return d.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
}

class _FakePlatformBridge implements UpdatePlatformBridge {
  InstalledAppInfo installed;
  VerifiedArchiveInfo Function(String apkPath)? archiveInspector;
  bool canInstall = true;
  int openedPermSettingsCount = 0;
  final List<String> launchedInstallerPaths = [];

  _FakePlatformBridge({required this.installed});

  @override
  Future<InstalledAppInfo> getInstalledAppInfo() async => installed;

  @override
  Future<VerifiedArchiveInfo> verifyDownloadedApk(String apkPath) async {
    if (archiveInspector != null) return archiveInspector!(apkPath);
    return VerifiedArchiveInfo(
      validArchive: true,
      packageId: installed.packageId,
      versionName: '1.2.0',
      versionCode: installed.versionCode + 1,
      signingCertSha256: installed.signingCertSha256,
      isDebugSigned: false,
      packageMatches: true,
      signatureMatches: true,
    );
  }

  @override
  Future<bool> canRequestPackageInstalls() async => canInstall;

  @override
  Future<void> openUnknownSourcesSettings() async {
    openedPermSettingsCount++;
    canInstall = true;
  }

  @override
  Future<InstallerLaunchState> launchAndroidInstaller(String apkPath) async {
    if (!canInstall) {
      return InstallerLaunchState.permissionRequired;
    }
    launchedInstallerPaths.add(apkPath);
    return InstallerLaunchState.installerOpenedAwaitingConfirmation;
  }
}

class _FakeHttpsTransport implements SecureUpdateTransport {
  bool online = true;
  int manifestStatusCode = 200;
  String manifestBody;
  Uint8List apkPayload;
  bool failNextDownload;
  int downloadAttempts = 0;

  _FakeHttpsTransport({
    required this.manifestBody,
    required this.apkPayload,
    this.failNextDownload = false,
  });

  @override
  Future<bool> hasInternetConnection(Uri manifestUri) async => online;

  @override
  Future<({int statusCode, String body})> fetchHttpsText(Uri uri) async {
    if (uri.scheme != 'https') {
      throw const UpdateException(
        UpdateErrorCode.insecureUrl,
        'HTTPS required',
        'HTTPS requis',
      );
    }
    if (!online) {
      throw const UpdateException(
        UpdateErrorCode.networkFailure,
        'انقطع الاتصال بالإنترنت.',
        'Connexion perdue.',
      );
    }
    return (statusCode: manifestStatusCode, body: manifestBody);
  }

  @override
  Future<void> downloadHttpsFile({
    required Uri uri,
    required File destination,
    required void Function(int receivedBytes, int totalBytes) onProgress,
    UpdateCancelToken? cancelToken,
  }) async {
    downloadAttempts++;
    if (uri.scheme != 'https') {
      throw const UpdateException(
        UpdateErrorCode.insecureUrl,
        'HTTPS required',
        'HTTPS requis',
      );
    }
    if (failNextDownload) {
      failNextDownload = false;
      throw const UpdateException(
        UpdateErrorCode.networkFailure,
        'انقطع الاتصال بالإنترنت أثناء تحميل التحديث. يمكنك إعادة المحاولة بأمان.',
        'Connexion interrompue pendant le téléchargement.',
      );
    }

    await destination.parent.create(recursive: true);
    final sink = destination.openWrite();
    final half = apkPayload.length ~/ 2;
    sink.add(apkPayload.sublist(0, half));
    onProgress(half, apkPayload.length);
    sink.add(apkPayload.sublist(half));
    onProgress(apkPayload.length, apkPayload.length);
    await sink.flush();
    await sink.close();
  }
}

Future<void> _pumpRealAsync(WidgetTester tester, {int steps = 12}) async {
  for (int i = 0; i < steps; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 40));
    });
    await tester.pump(const Duration(milliseconds: 40));
  }
  await tester.pump(const Duration(milliseconds: 200));
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test(
    '1-5) فحص التحديثات عبر HTTPS، التحقق من SHA-256 والتوقيع الرقمي ومعرّف الحزمة، منع APK المعدّل، إعادة المحاولة عند انقطاع الإنترنت، وفتح مثبّت أندرويد الرسمي',
    () async {
      final tmpDir = await Directory.systemTemp.createTemp('hesabati_ota_unit_');
      final apkBytes = Uint8List.fromList(utf8.encode('VALID_SIGNED_APK_BINARY_PAYLOAD_V7'));
      final validSha = _sha256HexOfBytes(apkBytes);

      final manifestJson = jsonEncode({
        'appName': 'Hesabati',
        'packageId': kOfficialReleasePackageId,
        'versionName': '1.2.0',
        'versionCode': 7,
        'minSupportedVersionCode': 2,
        'releaseDate': '2026-12-04',
        'apkUrl': 'https://github.com/jadzd70-a11y/Hesabati/releases/download/v1.2.0%2B7/hesabati.apk',
        'apkSizeBytes': apkBytes.length,
        'sha256': validSha,
        'signingCertSha256': _kFakeReleaseCert,
        'changelogAr': ['دعم التحديث المباشر الآمن', 'تحسين سرعة التقارير'],
        'changelogFr': ['Mise à jour directe sécurisée'],
      });

      final bridge = _FakePlatformBridge(
        installed: const InstalledAppInfo(
          packageId: kOfficialReleasePackageId,
          versionName: '1.1.0',
          versionCode: 6,
          signingCertSha256: _kFakeReleaseCert,
          isDebugSigned: false,
          canInstallPackages: true,
        ),
      );
      final transport = _FakeHttpsTransport(
        manifestBody: manifestJson,
        apkPayload: apkBytes,
      );
      final service = AppUpdateService(
        platformBridge: bridge,
        transport: transport,
        downloadDirectoryProvider: () async => tmpDir,
      );

      // أ) اكتشاف إصدار أحدث (7 > 6)
      final available = await service.checkForUpdate();
      expect(available.status, UpdateCheckStatus.updateAvailable);
      expect(available.manifest!.versionCode, 7);
      expect(available.manifest!.versionName, '1.2.0');
      expect(available.isMandatory, isFalse);

      // ب) عدم عرض تحديث عندما يكون الإصدار الحالي هو الأحدث (7 == 7)
      bridge.installed = const InstalledAppInfo(
        packageId: kOfficialReleasePackageId,
        versionName: '1.2.0',
        versionCode: 7,
        signingCertSha256: _kFakeReleaseCert,
        isDebugSigned: false,
        canInstallPackages: true,
      );
      final upToDate = await service.checkForUpdate();
      expect(upToDate.status, UpdateCheckStatus.upToDate);

      // إعادة الإصدار المثبّت إلى 6 لإكمال اختبارات التحميل والأمان
      bridge.installed = const InstalledAppInfo(
        packageId: kOfficialReleasePackageId,
        versionName: '1.1.0',
        versionCode: 6,
        signingCertSha256: _kFakeReleaseCert,
        isDebugSigned: false,
        canInstallPackages: true,
      );

      // ج) حالة انقطاع الإنترنت قبل الفحص
      transport.online = false;
      final offlineRes = await service.checkForUpdate();
      expect(offlineRes.status, UpdateCheckStatus.offline);
      transport.online = true;

      // د) رفض أي رابط غير HTTPS في البيان
      expect(
        () => ReleaseManifest.fromJson({
          'versionName': '1.2.0',
          'versionCode': 7,
          'apkUrl': 'http://insecure.example.com/app.apk',
          'sha256': validSha,
        }),
        throwsA(
          isA<UpdateException>().having((e) => e.code, 'code', UpdateErrorCode.insecureUrl),
        ),
      );

      // هـ) منع تثبيت وحذف ملف APK معدّل (بصمة SHA-256 غير مطابقة!)
      transport.apkPayload = Uint8List.fromList(utf8.encode('TAMPERED_MALICIOUS_APK_BYTES'));
      await expectLater(
        () => service.downloadAndVerifyUpdate(
          manifest: available.manifest!,
          installed: bridge.installed,
          onProgress: (_, __) {},
        ),
        throwsA(
          isA<UpdateException>().having((e) => e.code, 'code', UpdateErrorCode.sha256Mismatch),
        ),
      );
      final otaDir = Directory('${tmpDir.path}/ota_updates');
      expect(otaDir.listSync().whereType<File>(), isEmpty);

      // و) منع تثبيت APK يختلف في شهادة التوقيع الرقمية (حماية من خطأ تعارض الحزم)
      transport.apkPayload = apkBytes;
      bridge.archiveInspector = (_) => const VerifiedArchiveInfo(
            validArchive: true,
            packageId: kOfficialReleasePackageId,
            versionName: '1.2.0',
            versionCode: 7,
            signingCertSha256: 'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF',
            isDebugSigned: false,
            packageMatches: true,
            signatureMatches: false,
          );
      await expectLater(
        () => service.downloadAndVerifyUpdate(
          manifest: available.manifest!,
          installed: bridge.installed,
          onProgress: (_, __) {},
        ),
        throwsA(
          isA<UpdateException>().having((e) => e.code, 'code', UpdateErrorCode.signatureMismatch),
        ),
      );
      expect(otaDir.listSync().whereType<File>(), isEmpty);

      // ز) منع تثبيت APK موقّع بمفتاح Debug مؤقت
      bridge.archiveInspector = (_) => const VerifiedArchiveInfo(
            validArchive: true,
            packageId: kOfficialReleasePackageId,
            versionName: '1.2.0',
            versionCode: 7,
            signingCertSha256: _kFakeReleaseCert,
            isDebugSigned: true,
            packageMatches: true,
            signatureMatches: true,
          );
      await expectLater(
        () => service.downloadAndVerifyUpdate(
          manifest: available.manifest!,
          installed: bridge.installed,
          onProgress: (_, __) {},
        ),
        throwsA(
          isA<UpdateException>().having((e) => e.code, 'code', UpdateErrorCode.debugSignatureForbidden),
        ),
      );

      // ح) انقطاع الإنترنت أثناء التحميل ثم نجاح إعادة المحاولة وفتح مثبّت أندرويد الرسمي
      bridge.archiveInspector = null;
      bridge.canInstall = false; // نختبر أيضاً مسار طلب إذن التثبيت أولاً ثم فتح المثبّت!
      transport.failNextDownload = true;

      await expectLater(
        () => service.downloadAndVerifyUpdate(
          manifest: available.manifest!,
          installed: bridge.installed,
          onProgress: (_, __) {},
        ),
        throwsA(
          isA<UpdateException>().having((e) => e.code, 'code', UpdateErrorCode.networkFailure),
        ),
      );

      final progressEvents = <int>[];
      final verifiedApk = await service.downloadAndVerifyUpdate(
        manifest: available.manifest!,
        installed: bridge.installed,
        onProgress: (rec, _) => progressEvents.add(rec),
      );
      expect(await verifiedApk.exists(), isTrue);
      expect(progressEvents.last, apkBytes.length);

      // الطلب الأول يعيد الحاجة لإذن المصادر، وبعد منح الإذن يفتح مثبّت أندرويد الرسمي بانتظار تأكيد النظام
      final firstLaunch = await service.openOfficialInstaller(verifiedApk);
      expect(firstLaunch, InstallerLaunchState.permissionRequired);
      await bridge.openUnknownSourcesSettings();
      final secondLaunch = await service.openOfficialInstaller(verifiedApk);
      expect(secondLaunch, InstallerLaunchState.installerOpenedAwaitingConfirmation);
      expect(bridge.launchedInstallerPaths, [verifiedApk.path]);
    },
  );

  test(
    '6) الحفاظ التام على جميع بيانات وحسابات المستخدم في قاعدة SQLite بعد ترقية الإصدار',
    () async {
      final dir = await Directory.systemTemp.createTemp('hesabati_ota_preserve_');
      final auth = AuthRepository(dir.path);
      final reg = await auth.register(
        name: 'محمد الإدريسي',
        phone: '0661122334',
        pin: '2580',
      );
      final dbPath = auth.ledgerPathFor(reg.account!.id);

      // جلسة الإصدار القديم (مثلاً v1.1.0+6): إدخال أرصدة وعمليات حقيقية
      final oldService = DatabaseService(dbPath);
      final oldShop = ShopRepository(oldService);
      final oldLedger = LedgerRepository(oldService);
      await oldLedger.saveOpeningBalances(
        shop: 300,
        home: 1200,
        bank: 8500,
        savings: 2400,
        startDate: '2026-12-01',
      );
      await oldShop.saveDay(date: '2026-12-04', lacisToday: 420, worker: 100, dailyProfit: 600);
      await oldShop.addGoods('2026-12-04', 250, 'سلع قبل التحديث');
      await oldLedger.addHomeOtherIncome('2026-12-04', 400, 'دخل إضافي');

      final wealthBeforeUpgrade = (await ReportsRepository(oldService).loadComprehensive(
        fromDate: DateTime(2026, 12, 1),
        toDate: DateTime(2026, 12, 4),
        periodKind: 'custom',
      ))
          .totalCurrentWealth;
      await oldService.close();

      // محاكاة تشغيل التطبيق بعد تثبيت التحديث الجديد (v1.2.0+7) على نفس مسار بيانات المستخدم
      final upgradedAuth = AuthRepository(dir.path);
      final currentAcc = await upgradedAuth.currentAccount();
      expect(currentAcc, isNotNull);
      expect(currentAcc!.name, 'محمد الإدريسي');

      final upgradedService = DatabaseService(upgradedAuth.ledgerPathFor(currentAcc.id));
      final bundleAfter = await ReportsRepository(upgradedService).loadComprehensive(
        fromDate: DateTime(2026, 12, 1),
        toDate: DateTime(2026, 12, 4),
        periodKind: 'custom',
      );
      expect(bundleAfter.totalCurrentWealth, equals(wealthBeforeUpgrade));
      expect(bundleAfter.shopBalanceNow, 420);
      expect(bundleAfter.bankBalanceNow, 8500);
      expect(bundleAfter.savingsBalanceNow, 2400);
      await upgradedService.close();
    },
  );

  testWidgets(
    '5 & 7) واجهة المستخدم: النافذة التلقائية عند وجود تحديث، الصمت عند عدم وجود تحديث، زر الإعدادات، التحميل وإعادة المحاولة وتوحيد 0123456789',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late AuthRepository auth;
      late DatabaseService dbService;
      late Directory dlDir;

      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('hesabati_ota_widget_');
        dlDir = Directory('${dir.path}/dl');
        await dlDir.create(recursive: true);
        auth = AuthRepository(dir.path);
        final reg = await auth.register(
          name: 'كريم الفاسي',
          phone: '0677889900',
          pin: '1234',
        );
        dbService = DatabaseService(auth.ledgerPathFor(reg.account!.id));
        await dbService.database;
      });
      final account = (await tester.runAsync(() => auth.currentAccount()))!;

      final apkBytes = Uint8List.fromList(utf8.encode('APK_BINARY_CONTENT_FOR_UI_TEST'));
      final validSha = _sha256HexOfBytes(apkBytes);

      Map<String, dynamic> buildManifestMap(int verCode) => {
            'appName': 'Hesabati',
            'packageId': kOfficialReleasePackageId,
            'versionName': '1.2.0',
            'versionCode': verCode,
            'minSupportedVersionCode': 1,
            'releaseDate': '2026-12-04',
            'apkUrl': 'https://github.com/jadzd70-a11y/Hesabati/releases/download/v1.2.0%2B$verCode/app.apk',
            'apkSizeBytes': apkBytes.length,
            'sha256': validSha,
            'signingCertSha256': _kFakeReleaseCert,
            'changelogAr': [
              'إضافة التحديث المباشر من داخل التطبيق دون Play Store',
              'حماية الملفات ببصمة SHA-256 وتطابق شهادة التوقيع',
            ],
          };

      final bridge = _FakePlatformBridge(
        installed: const InstalledAppInfo(
          packageId: kOfficialReleasePackageId,
          versionName: '1.1.0',
          versionCode: 6,
          signingCertSha256: _kFakeReleaseCert,
          isDebugSigned: false,
          canInstallPackages: true,
        ),
      );

      // الحالة 1: الإصدار الحالي هو الأحدث (6 == 6) -> لا تظهر أي نافذة تلقائية عند الفتح!
      final upToDateTransport = _FakeHttpsTransport(
        manifestBody: jsonEncode(buildManifestMap(6)),
        apkPayload: apkBytes,
      );
      final upToDateService = AppUpdateService(
        platformBridge: bridge,
        transport: upToDateTransport,
        downloadDirectoryProvider: () async => dlDir,
      );

      AppLanguage.instance.setLang(AppLang.ar);
      AppThemeMode.instance.setMode(ThemeMode.light);
      AppUpdateCoordinator.resetSessionState();

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar', 'MA'),
          supportedLocales: const [Locale('ar', 'MA'), Locale('ar'), Locale('fr')],
          localizationsDelegates: const [
            WesternDigitsMaterialLocalizationsDelegate(),
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: buildHesabatiTheme(),
          home: MainShell(
            service: dbService,
            auth: auth,
            account: account,
            onLoggedOut: () {},
            updateService: upToDateService,
            autoCheckUpdatesOnStartup: true,
          ),
        ),
      );
      await _pumpRealAsync(tester, steps: 10);
      expect(find.text(S.updateAvailableTitle), findsNothing);

      // الحالة 2: شاشة الإعدادات تحتوي على «التحقق من وجود تحديث» وتعرض رسالة أحدث إصدار عند الضغط
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar', 'MA'),
          supportedLocales: const [Locale('ar', 'MA'), Locale('ar'), Locale('fr')],
          localizationsDelegates: const [
            WesternDigitsMaterialLocalizationsDelegate(),
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: buildHesabatiTheme(),
          home: SettingsScreen(
            service: dbService,
            auth: auth,
            account: account,
            onLoggedOut: () {},
            updateService: upToDateService,
          ),
        ),
      );
      await _pumpRealAsync(tester, steps: 8);
      final settingsScroll = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text(S.checkForUpdatesItem),
        180,
        scrollable: settingsScroll,
      );
      expect(find.text(S.checkForUpdatesItem), findsOneWidget);
      await tester.tap(find.text(S.checkForUpdatesItem));
      await _pumpRealAsync(tester, steps: 8);
      expect(find.text(S.upToDateTitle), findsOneWidget);
      await tester.tap(find.text(S.okAgreeBtn));
      await tester.pumpAndSettle();

      // الحالة 3: وجود إصدار أحدث (7 > 6) -> تظهر النافذة التلقائية، نجرب فشل الإنترنت ثم «إعادة المحاولة» ثم فتح المثبّت الرسمي!
      final newVerTransport = _FakeHttpsTransport(
        manifestBody: jsonEncode(buildManifestMap(7)),
        apkPayload: apkBytes,
        failNextDownload: true,
      );
      final newVerService = AppUpdateService(
        platformBridge: bridge,
        transport: newVerTransport,
        downloadDirectoryProvider: () async => dlDir,
      );
      AppUpdateCoordinator.resetSessionState();

      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ar', 'MA'),
          supportedLocales: const [Locale('ar', 'MA'), Locale('ar'), Locale('fr')],
          localizationsDelegates: const [
            WesternDigitsMaterialLocalizationsDelegate(),
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          theme: buildHesabatiTheme(),
          home: MainShell(
            service: dbService,
            auth: auth,
            account: account,
            onLoggedOut: () {},
            updateService: newVerService,
            autoCheckUpdatesOnStartup: true,
          ),
        ),
      );
      await _pumpRealAsync(tester, steps: 10);
      expect(find.text(S.updateAvailableTitle), findsOneWidget);
      expect(find.text('1.2.0 (7)'), findsOneWidget);

      // التحقق من أن جميع الأرقام داخل نافذة التحديث لاتينية 0123456789
      for (final t in tester.widgetList<Text>(find.byType(Text))) {
        final s = t.data ?? t.textSpan?.toPlainText() ?? '';
        expect(hasEasternDigits(s), isFalse);
      }

      // الضغط على «تحديث الآن» -> المحاولة الأولى تفشل بسبب انقطاع الإنترنت -> يظهر زر «إعادة المحاولة»
      await tester.ensureVisible(find.text(S.updateNowBtn));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text(S.updateNowBtn));
      await _pumpRealAsync(tester, steps: 15);
      expect(find.text(S.retryDownloadBtn), findsOneWidget);

      // الضغط على «إعادة المحاولة» -> ينجح التحميل والتحقق ويفتح مثبّت أندرويد الرسمي دون ادعاء التثبيت المسبق!
      await tester.ensureVisible(find.text(S.retryDownloadBtn));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text(S.retryDownloadBtn));
      await _pumpRealAsync(tester, steps: 25);
      expect(find.text(S.installerOpenedTitle), findsOneWidget);
      expect(bridge.launchedInstallerPaths.length, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    },
  );
  test(
    '6) العقد الحقيقي المنشور: نسخة 1.2.1+21 تتعرف على 1.2.2+22 من version.json المنشور فعلياً',
    () async {
      // الملف هنا مطابق بايت-ببايت لـ version.json المنشور في Release
      // (تحقّق: SHA-256 = 0d6a02067eda25ec631ea44ee62963ef13ca8afa87624c1482cfdfd5ec6a1ea0).
      final file = File('test/fixtures/version_1_2_2_22.json');
      expect(file.existsSync(), isTrue);
      final body = await file.readAsString();
      final published = jsonDecode(body) as Map<String, dynamic>;

      // 1) مصدر التحديث الذي يقرأه التطبيق فعلاً
      const service0 = AppUpdateService();
      expect(
        service0.manifestUrl,
        'https://github.com/jadzd70-a11y/Hesabati/releases/latest/download/version.json',
      );

      // 2) الجهاز الحالي: 1.2.1 (21) بشهادة التوقيع الدائمة نفسها
      const installedCert =
          'B91D461A5187F748EBABC4BC76F625B3817C8907D22BA4A8A4ED77AD4A9A5A04';
      final bridge = _FakePlatformBridge(
        installed: const InstalledAppInfo(
          packageId: kOfficialReleasePackageId,
          versionName: '1.2.1',
          versionCode: 21,
          signingCertSha256: installedCert,
          isDebugSigned: false,
          canInstallPackages: true,
        ),
      );
      final apkBytes = Uint8List.fromList(utf8.encode('PUBLISHED_APK_1_2_2_22'));
      final tmpDir = await Directory.systemTemp.createTemp('hesabati_ota_live_');
      final transport = _FakeHttpsTransport(manifestBody: body, apkPayload: apkBytes);
      final service = AppUpdateService(
        platformBridge: bridge,
        transport: transport,
        downloadDirectoryProvider: () async => tmpDir,
      );

      final result = await service.checkForUpdate();

      // 3) يُكتشف كتحديث متاح، وليس «لا جديد» ولا «توقيع غير متوافق»
      expect(result.status, UpdateCheckStatus.updateAvailable);
      expect(result.isMandatory, isFalse);
      expect(result.manifest!.versionName, '1.2.2');
      expect(result.manifest!.versionCode, 22);
      expect(result.manifest!.formattedVersion, '1.2.2 (22)');

      // 4) الحقول الحقيقية: معرّف الحزمة، الشهادة، الرابط، البصمة، الحجم
      expect(result.manifest!.packageId, kOfficialReleasePackageId);
      expect(result.manifest!.normalizedSigningCertSha256, installedCert);
      expect(
        result.manifest!.apkUrl,
        'https://github.com/jadzd70-a11y/Hesabati/releases/download/'
        'v1.2.2%2B22/hesabati-v1.2.2+22-arm64-release.apk',
      );
      expect(
        result.manifest!.normalizedSha256,
        '562186CC1985BCCC9B5445454F35D3D8612D3F1218B17622E6CA3DC79371FC76',
      );
      expect(result.manifest!.apkSizeBytes, 35734138);
      expect(result.manifest!.minSupportedVersionCode, 1);

      // 5) الحقول تطابق ما في الملف المنشور حرفياً
      expect(published['sha256'], result.manifest!.normalizedSha256);
      expect(published['apkSizeBytes'], result.manifest!.apkSizeBytes);
      expect(published['apkUrl'], result.manifest!.apkUrl);
      expect(published['versionCode'], 22);

      // 6) نفس البيان على 1.2.2+22 ⇒ «لا يوجد تحديث»
      bridge.installed = const InstalledAppInfo(
        packageId: kOfficialReleasePackageId,
        versionName: '1.2.2',
        versionCode: 22,
        signingCertSha256: installedCert,
        isDebugSigned: false,
        canInstallPackages: true,
      );
      final same = await service.checkForUpdate();
      expect(same.status, UpdateCheckStatus.upToDate);

      // 7) شهادة مختلفة (نسخة موقّعة بمفتاح آخر) ⇒ يُحجب التحديث
      bridge.installed = const InstalledAppInfo(
        packageId: kOfficialReleasePackageId,
        versionName: '1.2.1',
        versionCode: 21,
        signingCertSha256: _kFakeReleaseCert,
        isDebugSigned: false,
        canInstallPackages: true,
      );
      final mismatch = await service.checkForUpdate();
      expect(mismatch.status, UpdateCheckStatus.incompatibleSignatureOrPackage);

      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    },
  );

  test(
    '7) العقد المنشور 1.2.3+23: نسختا 1.2.2+22 و1.2.1+21 تتعرفان على الإصدار الجديد',
    () async {
      // مطابق بايت-ببايت لـ version.json المنشور في Release v1.2.3+23
      // (تحقّق: SHA-256 = 96a56ea74eddb0a5ab0d88f590848a123632deb10e587074d4142f24d6328b1c).
      final file = File('test/fixtures/version_1_2_3_23.json');
      expect(file.existsSync(), isTrue);
      final body = await file.readAsString();
      final published = jsonDecode(body) as Map<String, dynamic>;

      const cert =
          'B91D461A5187F748EBABC4BC76F625B3817C8907D22BA4A8A4ED77AD4A9A5A04';
      final apkBytes = Uint8List.fromList(utf8.encode('PUBLISHED_APK_1_2_3_23'));
      final tmpDir = await Directory.systemTemp.createTemp('hesabati_ota_123_');

      Future<UpdateCheckResult> check(int code, String name) async {
        final bridge = _FakePlatformBridge(
          installed: InstalledAppInfo(
            packageId: kOfficialReleasePackageId,
            versionName: name,
            versionCode: code,
            signingCertSha256: cert,
            isDebugSigned: false,
            canInstallPackages: true,
          ),
        );
        final transport = _FakeHttpsTransport(manifestBody: body, apkPayload: apkBytes);
        return AppUpdateService(
          platformBridge: bridge,
          transport: transport,
          downloadDirectoryProvider: () async => tmpDir,
        ).checkForUpdate();
      }

      for (final installed in <(int, String)>[(22, '1.2.2'), (21, '1.2.1')]) {
        final r = await check(installed.$1, installed.$2);
        expect(r.status, UpdateCheckStatus.updateAvailable);
        expect(r.manifest!.versionName, '1.2.3');
        expect(r.manifest!.versionCode, 23);
        expect(r.manifest!.formattedVersion, '1.2.3 (23)');
        expect(r.isMandatory, isFalse);
      }

      final r = await check(22, '1.2.2');
      expect(r.manifest!.packageId, kOfficialReleasePackageId);
      expect(r.manifest!.normalizedSigningCertSha256, cert);
      expect(
        r.manifest!.apkUrl,
        'https://github.com/jadzd70-a11y/Hesabati/releases/download/'
        'v1.2.3%2B23/hesabati-v1.2.3+23-arm64-release.apk',
      );
      expect(
        r.manifest!.normalizedSha256,
        '20F497F7437890872242C714B450F86F1717A88E1538151228B588B420502486',
      );
      expect(r.manifest!.apkSizeBytes, 35734226);
      expect(published['sha256'], r.manifest!.normalizedSha256);
      expect(published['apkUrl'], r.manifest!.apkUrl);

      // النسخة 1.2.3+23 نفسها ⇒ «لا يوجد تحديث»
      final same = await check(23, '1.2.3');
      expect(same.status, UpdateCheckStatus.upToDate);

      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    },
  );

  test(
    '8) العقد المنشور 1.2.4+24: التطبيق المثبَّت 1.2.3+23 يرى التحديث، و1.2.4+24 يقول «لا يوجد تحديث»',
    () async {
      // مطابق بايت-ببايت لـ version.json المنشور في Release v1.2.4+24
      // (تحقّق: SHA-256 = 0ff7ec40f76ee9e898d1f1c6d9c6cbfde10acf2f8a081f6798718b5e8b546512 · 809 بايت).
      final file = File('test/fixtures/version_1_2_4_24.json');
      expect(file.existsSync(), isTrue);
      final body = await file.readAsString();
      final published = jsonDecode(body) as Map<String, dynamic>;
      expect(published['versionName'], '1.2.4');
      expect(published['versionCode'], 24);
      expect(published['apkSizeBytes'], 36063414);

      const cert =
          'B91D461A5187F748EBABC4BC76F625B3817C8907D22BA4A8A4ED77AD4A9A5A04';
      final apkBytes = Uint8List.fromList(utf8.encode('PUBLISHED_APK_1_2_4_24'));
      final tmpDir = await Directory.systemTemp.createTemp('hesabati_ota_124_');

      Future<UpdateCheckResult> check(int code, String name) async {
        final bridge = _FakePlatformBridge(
          installed: InstalledAppInfo(
            packageId: kOfficialReleasePackageId,
            versionName: name,
            versionCode: code,
            signingCertSha256: cert,
            isDebugSigned: false,
            canInstallPackages: true,
          ),
        );
        final transport = _FakeHttpsTransport(manifestBody: body, apkPayload: apkBytes);
        return AppUpdateService(
          platformBridge: bridge,
          transport: transport,
          downloadDirectoryProvider: () async => tmpDir,
        ).checkForUpdate();
      }

      // الهاتف الآن على 1.2.3+23 ⇒ يجب أن يظهر 1.2.4 (24)
      final fromCurrent = await check(23, '1.2.3');
      expect(fromCurrent.status, UpdateCheckStatus.updateAvailable);
      expect(fromCurrent.manifest!.versionName, '1.2.4');
      expect(fromCurrent.manifest!.versionCode, 24);
      expect(fromCurrent.manifest!.formattedVersion, '1.2.4 (24)');
      expect(fromCurrent.isMandatory, isFalse);
      expect(fromCurrent.manifest!.packageId, kOfficialReleasePackageId);
      expect(fromCurrent.manifest!.normalizedSigningCertSha256, cert);
      expect(
        fromCurrent.manifest!.apkUrl,
        'https://github.com/jadzd70-a11y/Hesabati/releases/download/'
        'v1.2.4%2B24/hesabati-v1.2.4+24-arm64-release.apk',
      );
      expect(
        fromCurrent.manifest!.normalizedSha256,
        '331EFA7F2A9EE2AA6A2D22038E866591AE5204F96E4AAA30ED4AED6B7987CEDF',
      );
      expect(fromCurrent.manifest!.apkSizeBytes, 36063414);

      // وأي نسخة أقدم كذلك
      final fromOld = await check(21, '1.2.1');
      expect(fromOld.status, UpdateCheckStatus.updateAvailable);
      expect(fromOld.manifest!.versionCode, 24);

      // من كان على 1.2.4+24 ⇒ لا تحديث
      final same = await check(24, '1.2.4');
      expect(same.status, UpdateCheckStatus.upToDate);

      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    },
  );

  test(
    '9) العقد المنشور 1.2.5+25: التطبيق المثبَّت 1.2.4+24 يرى التحديث، و1.2.5+25 يقول «لا يوجد تحديث»',
    () async {
      // مطابق بايت-ببايت لـ version.json المنشور في Release v1.2.5+25
      // (تحقّق: SHA-256 = 79b3c8621b47b742f77b8c44d21190730a14ab2e0af9e51154304f972f715f64 · 745 بايت).
      final file = File('test/fixtures/version_1_2_5_25.json');
      expect(file.existsSync(), isTrue);
      final body = await file.readAsString();
      final published = jsonDecode(body) as Map<String, dynamic>;
      expect(published['versionName'], '1.2.5');
      expect(published['versionCode'], 25);
      expect(published['apkSizeBytes'], 36128990);
      expect(published['packageId'], kOfficialReleasePackageId);

      const cert =
          'B91D461A5187F748EBABC4BC76F625B3817C8907D22BA4A8A4ED77AD4A9A5A04';
      final apkBytes = Uint8List.fromList(utf8.encode('PUBLISHED_APK_1_2_5_25'));
      final tmpDir = await Directory.systemTemp.createTemp('hesabati_ota_125_');

      Future<UpdateCheckResult> check(int code, String name) async {
        final bridge = _FakePlatformBridge(
          installed: InstalledAppInfo(
            packageId: kOfficialReleasePackageId,
            versionName: name,
            versionCode: code,
            signingCertSha256: cert,
            isDebugSigned: false,
            canInstallPackages: true,
          ),
        );
        final transport = _FakeHttpsTransport(manifestBody: body, apkPayload: apkBytes);
        return AppUpdateService(
          platformBridge: bridge,
          transport: transport,
          downloadDirectoryProvider: () async => tmpDir,
        ).checkForUpdate();
      }

      // الهاتف الآن على 1.2.4+24 ⇒ يجب أن يظهر 1.2.5 (25)
      final fromCurrent = await check(24, '1.2.4');
      expect(fromCurrent.status, UpdateCheckStatus.updateAvailable);
      expect(fromCurrent.manifest!.versionName, '1.2.5');
      expect(fromCurrent.manifest!.versionCode, 25);
      expect(fromCurrent.manifest!.formattedVersion, '1.2.5 (25)');
      expect(fromCurrent.isMandatory, isFalse);
      expect(fromCurrent.manifest!.packageId, kOfficialReleasePackageId);
      expect(fromCurrent.manifest!.normalizedSigningCertSha256, cert);
      expect(
        fromCurrent.manifest!.apkUrl,
        'https://github.com/jadzd70-a11y/Hesabati/releases/download/'
        'v1.2.5%2B25/hesabati-v1.2.5+25-arm64-release.apk',
      );
      expect(
        fromCurrent.manifest!.normalizedSha256,
        '0C93AF954839FFA5C9D4DC9B6A8ED45C70FF0DFA3586225D6998CD0AD3D1750C',
      );
      expect(fromCurrent.manifest!.apkSizeBytes, 36128990);

      // وأي نسخة أقدم كذلك
      final fromOld = await check(23, '1.2.3');
      expect(fromOld.status, UpdateCheckStatus.updateAvailable);
      expect(fromOld.manifest!.versionCode, 25);

      // من كان على 1.2.5+25 ⇒ لا تحديث
      final same = await check(25, '1.2.5');
      expect(same.status, UpdateCheckStatus.upToDate);

      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    },
  );

}
