import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/formatters.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/reports_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/services/backup_export_service.dart';
import 'package:hesabati/ui/settings/settings_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeBackupExportPlatform implements BackupExportPlatform {
  final Directory phoneDownloadsDir;
  bool cancelNextSave = false;
  bool dismissNextShare = false;

  int saveCalls = 0;
  int shareCalls = 0;
  String? lastSavedFilePath;
  String? lastSharedSourcePath;
  String? lastSuggestedName;
  String? lastMimeType;

  _FakeBackupExportPlatform(this.phoneDownloadsDir);

  @override
  Future<SafSaveResult> saveDocumentAs({
    required String sourcePath,
    required String suggestedName,
    required String mimeType,
  }) async {
    saveCalls++;
    lastSuggestedName = suggestedName;
    lastMimeType = mimeType;

    if (cancelNextSave) {
      cancelNextSave = false;
      return const SafSaveResult.cancelled();
    }

    await phoneDownloadsDir.create(recursive: true);
    final destPath = p.join(phoneDownloadsDir.path, suggestedName);
    final srcFile = File(sourcePath);
    await srcFile.copy(destPath);
    final written = await File(destPath).length();
    lastSavedFilePath = destPath;

    return SafSaveResult.saved(
      uri: 'content://com.android.externalstorage.documents/document/Download%2F$suggestedName',
      displayName: suggestedName,
      bytesWritten: written,
    );
  }

  @override
  Future<bool> shareBackupFile({
    required String sourcePath,
    required String subject,
    required String text,
  }) async {
    shareCalls++;
    lastSharedSourcePath = sourcePath;
    if (dismissNextShare) {
      dismissNextShare = false;
      return false;
    }
    return true;
  }
}

Future<void> _pumpRealAsync(WidgetTester tester, {int steps = 12}) async {
  for (int i = 0; i < steps; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  int maxSteps = 120,
}) async {
  for (int i = 0; i < maxSteps; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump(const Duration(milliseconds: 50));
    if (predicate()) break;
  }
  await _pumpRealAsync(tester, steps: 10);
}

/// يمرّ بحوار كلمة المرور (اتركها فارغة) ثم يؤكّد تحذير النسخة غير المشفّرة.
Future<void> _confirmPlainBackupPasswordDialog(WidgetTester tester) async {
  await _pumpUntil(
    tester,
    () => find.text('تشفير النسخة الاحتياطية').evaluate().isNotEmpty,
  );
  await tester.tap(find.text(S.confirm));
  await _pumpUntil(tester, () => find.text('نسخة غير مشفّرة').evaluate().isNotEmpty);
  await tester.tap(find.text('متابعة بدون تشفير'));
  await _pumpRealAsync(tester, steps: 8);
}

Future<void> _seedCompleteOperations(
  ShopRepository shop,
  LedgerRepository ledger,
) async {
  await ledger.saveOpeningBalances(
    shop: 1500,
    home: 800,
    bank: 4000,
    savings: 1200,
    startDate: '2026-12-01',
  );
  await shop.saveDay(
    date: '2026-12-01',
    lacisToday: 1500,
    worker: 0,
    dailyProfit: 0,
  );
  await shop.addExpense('2026-12-02', 120, 'فاتورة ماء وكهرباء');
  await shop.addGoods('2026-12-02', 550, 'سلعة محل متنوعة');
  await shop.saveDay(
    date: '2026-12-02',
    lacisToday: 2100,
    worker: 150,
    dailyProfit: 500,
  );
  await ledger.addHomeOtherIncome('2026-12-02', 300, 'مدخول إضافي');
  await ledger.addHomeExpense('2026-12-02', 95, 'مصروف البيت');
  await ledger.addHomePurchase('2026-12-02', 110, 'خضر وفواكه');
  await ledger.addHomeGoods('2026-12-02', 140, 'تموين شهري');
  await ledger.bankDeposit(date: '2026-12-02', amount: 350, note: 'إيداع للبنك');
  await ledger.bankWithdrawal(
    date: '2026-12-02',
    amount: 200,
    target: BankWithdrawTarget.goods,
    note: 'سلعة عبر البنك',
  );
  await ledger.savingsDeposit(date: '2026-12-02', amount: 250, note: 'توفير عائلي');
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  bool hasEasternDigits(String text) => RegExp(r'[٠-٩۰-۹]').hasMatch(text);

  group('اختبارات محرك الحفظ المباشر والمشاركة والاستعادة المعزولة', () {
    late Directory isolatedRoot;
    late Directory stagingDir;
    late Directory phoneDownloadsDir;
    late AuthRepository auth;
    late HesabatiAccount account;
    late DatabaseService dbService;
    late ShopRepository shop;
    late LedgerRepository ledger;
    late BackupRepository backupRepo;
    late ReportsRepository reports;
    late _FakeBackupExportPlatform fakePlatform;
    late BackupExportService exportService;

    setUp(() async {
      isolatedRoot = await Directory.systemTemp.createTemp('hesabati_isolated_backup_test_');
      stagingDir = Directory(p.join(isolatedRoot.path, 'staging_cache'));
      phoneDownloadsDir = Directory(p.join(isolatedRoot.path, 'phone_downloads'));

      auth = AuthRepository(p.join(isolatedRoot.path, 'auth_dir'));
      final reg = await auth.register(
        name: 'يوسف العلوي',
        phone: '0661122334',
        pin: '2580',
      );
      account = reg.account!;
      dbService = DatabaseService(auth.ledgerPathFor(account.id));
      shop = ShopRepository(dbService);
      ledger = LedgerRepository(dbService);
      backupRepo = BackupRepository(dbService);
      reports = ReportsRepository(dbService);

      fakePlatform = _FakeBackupExportPlatform(phoneDownloadsDir);
      exportService = BackupExportService(
        databaseService: dbService,
        platform: fakePlatform,
        stagingDirProvider: () async => stagingDir,
      );
    });

    tearDown(() async {
      await dbService.close();
      if (await isolatedRoot.exists()) {
        await isolatedRoot.delete(recursive: true);
      }
    });

    test('1) التأكد أن ملف SQLite الاحتياطي يُنشأ فعلياً وبنجاح وبصيغة أصلية صالحة', () async {
      await _seedCompleteOperations(shop, ledger);

      final prepared = await exportService.prepareVerifiedBackup(
        BackupFileFormat.sqlite,
        now: DateTime(2026, 12, 4, 22, 45),
      );

      expect(prepared.fileName, 'hesabati_backup_2026-12-04_2245.db');
      expect(hasEasternDigits(prepared.fileName), isFalse);
      expect(prepared.mimeType, 'application/octet-stream');
      expect(prepared.format, BackupFileFormat.sqlite);

      final file = File(prepared.path);
      expect(await file.exists(), isTrue);
      expect(prepared.sizeBytes, greaterThan(4096));

      final header = (await file.openRead(0, 16).first).sublist(0, 16);
      expect(header, DatabaseService.sqliteMagicHeader);

      await DatabaseService.validateSqliteFile(prepared.path, requireLedgerTables: true);
    });

    test('2) حفظ النسخة الاحتياطية مباشرة في الهاتف (.db) ثم استعادتها فعلياً بالكامل في بيئة معزولة', () async {
      await _seedCompleteOperations(shop, ledger);

      final origShop = await shop.shopBalance();
      final origHome = await ledger.homeBalance();
      final origBank = await ledger.bankBalance();
      final origSavings = await ledger.savingsBalance();
      final origComprehensive = await reports.loadComprehensive(
        fromDate: DateTime(2026, 12, 1),
        toDate: DateTime(2026, 12, 4),
        periodKind: 'custom',
      );

      final saveOutcome = await exportService.saveBackupToPhone(
        BackupFileFormat.sqlite,
        now: DateTime(2026, 12, 4, 23, 0),
      );

      expect(saveOutcome.status, BackupExportStatus.saved);
      expect(saveOutcome.fileName, 'hesabati_backup_2026-12-04_2300.db');
      expect(fakePlatform.saveCalls, 1);
      expect(fakePlatform.lastMimeType, 'application/octet-stream');

      final savedPath = fakePlatform.lastSavedFilePath!;
      final savedFile = File(savedPath);
      expect(await savedFile.exists(), isTrue);
      expect(await savedFile.length(), saveOutcome.sizeBytes);
      final savedSha256 = sha256.convert(await savedFile.readAsBytes()).toString();
      expect(savedSha256.length, 64);

      expect(await File(p.join(stagingDir.path, saveOutcome.fileName)).exists(), isFalse);

      await dbService.wipeAll();
      await ledger.addHomeExpense('2026-12-04', 999, 'بيانات مؤقتة قبل الاستعادة');
      expect(await shop.shopBalance(), 0);
      expect(await ledger.bankBalance(), 0);

      final restoreRes = await backupRepo.restoreFromFile(savedPath);
      expect(restoreRes.source, 'sqlite');

      expect(await shop.shopBalance(), origShop);
      expect(await ledger.homeBalance(), origHome);
      expect(await ledger.bankBalance(), origBank);
      expect(await ledger.savingsBalance(), origSavings);

      final restoredComprehensive = await reports.loadComprehensive(
        fromDate: DateTime(2026, 12, 1),
        toDate: DateTime(2026, 12, 4),
        periodKind: 'custom',
      );
      expect(restoredComprehensive.totalCurrentWealth, origComprehensive.totalCurrentWealth);
      expect(restoredComprehensive.netProfitOverall, origComprehensive.netProfitOverall);
      expect(restoredComprehensive.operations.length, origComprehensive.operations.length);

      final loginCheck = await auth.login(phone: account.phone, pin: '2580');
      expect(loginCheck.ok, isTrue);
    });

    test('3) اختبار إلغاء الحفظ وإلغاء المشاركة + بقاء وظيفة المشاركة الحالية تعمل وتنتج ملفاً قابلاً للاستعادة', () async {
      await _seedCompleteOperations(shop, ledger);
      final origShop = await shop.shopBalance();
      final origBank = await ledger.bankBalance();

      fakePlatform.cancelNextSave = true;
      final cancelledSave = await exportService.saveBackupToPhone(BackupFileFormat.sqlite);
      expect(cancelledSave.status, BackupExportStatus.cancelled);
      expect(fakePlatform.lastSavedFilePath, isNull);

      fakePlatform.dismissNextShare = true;
      final cancelledShare = await exportService.shareBackup(BackupFileFormat.sqlite);
      expect(cancelledShare.status, BackupExportStatus.cancelled);

      final sharedDb = await exportService.shareBackup(BackupFileFormat.sqlite);
      expect(sharedDb.status, BackupExportStatus.shared);
      expect(fakePlatform.shareCalls, 2);
      final sharedPath = fakePlatform.lastSharedSourcePath!;
      expect(await File(sharedPath).exists(), isTrue);
      await DatabaseService.validateSqliteFile(sharedPath, requireLedgerTables: true);

      await dbService.wipeAll();
      expect(await shop.shopBalance(), 0);
      await backupRepo.restoreFromFile(sharedPath);
      expect(await shop.shopBalance(), origShop);
      expect(await ledger.bankBalance(), origBank);

      final savedJson = await exportService.saveBackupToPhone(BackupFileFormat.json);
      expect(savedJson.status, BackupExportStatus.saved);
      expect(savedJson.fileName.endsWith('.json'), isTrue);
      final sharedJson = await exportService.shareBackup(BackupFileFormat.json);
      expect(sharedJson.status, BackupExportStatus.shared);
    });
  });

  testWidgets('4) اختبار واجهة المستخدم: خيارات الحفظ في الهاتف والمشاركة والإلغاء وتوحيد الأرقام 0123456789', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late Directory isolatedRoot;
    late AuthRepository auth;
    late HesabatiAccount account;
    late DatabaseService dbService;
    late _FakeBackupExportPlatform fakePlatform;
    late BackupExportService exportService;

    await tester.runAsync(() async {
      isolatedRoot = await Directory.systemTemp.createTemp('hesabati_ui_backup_test_');
      final stagingDir = Directory(p.join(isolatedRoot.path, 'staging_cache'));
      final phoneDownloadsDir = Directory(p.join(isolatedRoot.path, 'phone_downloads'));

      auth = AuthRepository(p.join(isolatedRoot.path, 'auth_dir'));
      final reg = await auth.register(
        name: 'يوسف العلوي',
        phone: '0661122334',
        pin: '2580',
      );
      account = reg.account!;
      dbService = DatabaseService(auth.ledgerPathFor(account.id));
      await _seedCompleteOperations(
        ShopRepository(dbService),
        LedgerRepository(dbService),
      );

      fakePlatform = _FakeBackupExportPlatform(phoneDownloadsDir);
      exportService = BackupExportService(
        databaseService: dbService,
        platform: fakePlatform,
        stagingDirProvider: () async => stagingDir,
      );
    });

    AppLanguage.instance.setLang(AppLang.ar);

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
          backupExportService: exportService,
        ),
      ),
    );
    await _pumpRealAsync(tester, steps: 10);

    await tester.ensureVisible(find.text(S.secBackupRestore));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text(S.secBackupRestore));
    await _pumpRealAsync(tester, steps: 4);
    // قسم «النسخ الاحتياطي والاستعادة» يفتح لوحة اختيار: نسخة أم استعادة.
    await tester.tap(find.text(S.backupNowAction));
    await _pumpRealAsync(tester, steps: 4);
    // كلمة المرور اختيارية: تُترك فارغة ⇒ تحذير + تأكيد صريح لنسخة .db عادية.
    await _confirmPlainBackupPasswordDialog(tester);
    await _pumpUntil(tester, () => find.text(S.saveDbToPhoneBtn).evaluate().isNotEmpty);

    expect(find.text(S.saveDbToPhoneBtn), findsOneWidget);
    expect(find.text(S.shareDbBtn), findsOneWidget);
    expect(find.text(S.saveJsonToPhoneBtn), findsOneWidget);
    expect(find.text(S.shareJsonBtn), findsOneWidget);

    for (final t in tester.widgetList<Text>(find.byType(Text))) {
      final s = t.data ?? t.textSpan?.toPlainText() ?? '';
      expect(hasEasternDigits(s), isFalse);
    }

    // 1) سيناريو الإلغاء: لا تظهر نافذة نجاح كاذبة
    fakePlatform.cancelNextSave = true;
    await tester.ensureVisible(find.text(S.saveDbToPhoneBtn));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text(S.saveDbToPhoneBtn));
    await _pumpUntil(tester, () => fakePlatform.saveCalls == 1);
    expect(find.text(S.successModalTitle), findsNothing);

    // 2) سيناريو الحفظ الفعلي في الهاتف: تظهر نافذة النجاح مع اسم ملف .db المحفوظ
    await tester.ensureVisible(find.text(S.secBackupRestore));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text(S.secBackupRestore));
    await _pumpRealAsync(tester, steps: 4);
    // قسم «النسخ الاحتياطي والاستعادة» يفتح لوحة اختيار: نسخة أم استعادة.
    await tester.tap(find.text(S.backupNowAction));
    await _pumpRealAsync(tester, steps: 4);
    await _confirmPlainBackupPasswordDialog(tester);
    await _pumpUntil(tester, () => find.text(S.saveDbToPhoneBtn).evaluate().isNotEmpty);

    await tester.ensureVisible(find.text(S.saveDbToPhoneBtn));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text(S.saveDbToPhoneBtn));
    await _pumpUntil(tester, () => find.text(S.successModalTitle).evaluate().isNotEmpty);

    expect(find.text(S.successModalTitle), findsOneWidget);
    expect(fakePlatform.lastSavedFilePath, isNotNull);
    await tester.ensureVisible(find.text(S.okAgreeBtn));
    await tester.tap(find.text(S.okAgreeBtn));
    await _pumpUntil(tester, () => find.text(S.successModalTitle).evaluate().isEmpty);

    // 3) سيناريو المشاركة الحالية: تبقى تعمل وتفتح المشاركة بنجاح
    await tester.ensureVisible(find.text(S.secBackupRestore));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text(S.secBackupRestore));
    await _pumpRealAsync(tester, steps: 4);
    // قسم «النسخ الاحتياطي والاستعادة» يفتح لوحة اختيار: نسخة أم استعادة.
    await tester.tap(find.text(S.backupNowAction));
    await _pumpRealAsync(tester, steps: 4);
    await _confirmPlainBackupPasswordDialog(tester);
    await _pumpUntil(tester, () => find.text(S.shareDbBtn).evaluate().isNotEmpty);

    await tester.ensureVisible(find.text(S.shareDbBtn));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text(S.shareDbBtn));
    await _pumpUntil(tester, () => fakePlatform.shareCalls == 1);

    expect(fakePlatform.shareCalls, 1);
    expect(find.text(S.backupShared), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));

    await tester.runAsync(() async {
      await dbService.close();
      if (await isolatedRoot.exists()) {
        await isolatedRoot.delete(recursive: true);
      }
    });
  });
}
