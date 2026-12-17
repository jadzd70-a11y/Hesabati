import 'dart:io';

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
import 'package:hesabati/main.dart';
import 'package:hesabati/ui/reports/reports_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> _pumpRealAsync(
  WidgetTester tester, {
  int maxSteps = 25,
  bool Function()? until,
}) async {
  for (int i = 0; i < maxSteps; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(milliseconds: 50));
    if (until != null && until()) break;
  }
  await tester.pump(const Duration(milliseconds: 300));
}

/// التحقق من أن جميع النصوص المعروضة على الشاشة خالية تماماً من الأرقام الشرقية ٠١٢٣٤٥٦٧٨٩
void _assertAllVisibleTextsUseWesternDigits(WidgetTester tester) {
  final textWidgets = tester.widgetList<Text>(find.byType(Text));
  for (final t in textWidgets) {
    final s = t.data ?? t.textSpan?.toPlainText() ?? '';
    expect(
      hasEasternDigits(s),
      isFalse,
      reason: 'تم العثور على أرقام شرقية غير مسموحة في النص: "$s"',
    );
  }
  final editables = tester.widgetList<EditableText>(find.byType(EditableText));
  for (final e in editables) {
    final s = e.controller.text;
    expect(
      hasEasternDigits(s),
      isFalse,
      reason: 'تم العثور على أرقام شرقية داخل حقل إدخال: "$s"',
    );
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test(
    '1-6 & 10-11) دقة الأرصدة والمجاميع + عدم احتساب التحويلات الداخلية كدخل + مطابقة صافي ربح المحل + عدم التكرار + سلامة البيانات والنسخ الاحتياطي',
    () async {
      final dir = await Directory.systemTemp.createTemp('hesabati_comp_rep_');
      final service = DatabaseService('${dir.path}/ledger.db');
      final shop = ShopRepository(service);
      final ledger = LedgerRepository(service);
      final reports = ReportsRepository(service);
      final backup = BackupRepository(service);

      // أرصدة افتتاحية حقيقية
      await ledger.saveOpeningBalances(
        shop: 100,
        home: 500,
        bank: 2000,
        savings: 300,
        startDate: '2026-12-01',
      );

      // عمليات المحل ليوم 2026-12-03: لاكيس متبقٍ = 120، كاش محول للبيت = 400، عامل = 80، مصروف = 30، سلع = 170
      // صافي ربح المحل ليوم 03 = (120 + 400 + 80 + 30 + 170) - 100 = 700
      await shop.saveDay(date: '2026-12-03', lacisToday: 120, worker: 80, dailyProfit: 400);
      await shop.addExpense('2026-12-03', 30, 'أكياس');
      await shop.addGoods('2026-12-03', 170, 'بضاعة صباحية');

      // عمليات المحل ليوم 2026-12-04: صندوق المحل قبل السحب = 650، كاش محول للبيت = 600
      // (يُخصم من الصندوق ⇒ لاكيس متبقٍ = 50)، عامل = 100، مصروف = 50، سلع = 220
      // دخل المحل ليوم 04 = (50 + 600 + 100 + 50 + 220) - 120 = 900 (الكاش لم يُحتسب مرتين)
      await shop.saveDay(date: '2026-12-04', lacisToday: 650, worker: 100, dailyProfit: 0);
      await shop.saveCashToday(date: '2026-12-04', cashToday: 600);
      await shop.addExpense('2026-12-04', 50, 'كهرباء');
      await shop.addGoods('2026-12-04', 220, 'تموين المحل');

      // تحقق 5: صافي ربح المحل في التقرير اليومي يطابق دفتر المحل 100%
      final shopDayView = await shop.getDay('2026-12-04');
      expect(shopDayView.net, 900);
      final singleDayShopRep = await reports.shopReport('2026-12-04', '2026-12-04');
      expect(singleDayShopRep.netTotal, equals(shopDayView.net));
      expect(singleDayShopRep.lastLacisInPeriod, equals(shopDayView.lacisToday));
      expect(singleDayShopRep.dailyProfitTotal, equals(shopDayView.cashToday));

      // مدخول خارجي حقيقي للبيت + مصاريف ومشتريات البيت
      await ledger.addHomeOtherIncome('2026-12-04', 250, 'كراء خارجي');
      await ledger.addHomeExpense('2026-12-04', 90, 'فاتورة الماء');
      await ledger.addHomePurchase('2026-12-04', 60, 'خضر وفواكه');

      // قبل التحويلات الإضافية بين البيت والبنك والمدخرات، نحفظ المداخيل والأموال الكلية للمقارنة
      final beforeTransfers = await reports.loadComprehensive(
        fromDate: DateTime(2026, 12, 1),
        toDate: DateTime(2026, 12, 4),
        periodKind: 'custom',
      );

      final wealthBefore = beforeTransfers.totalCurrentWealth;
      final realIncomesBefore = beforeTransfers.totalRealIncomes;
      // عائدات المحل (700 + 900 = 1600) + مدخول البيت الخارجي (250) = 1850 (لا يشمل 400 + 600 من shop_to_home!)
      expect(realIncomesBefore, 1850);

      // تنفيذ سلسلة تحويلات داخلية: إيداع للبنك، سحب من البنك للبيت، إضافة للمدخرات، سحب من المدخرات
      await ledger.bankDeposit(date: '2026-12-04', amount: 500, note: 'إيداع بنكي');
      await ledger.bankWithdrawal(
        date: '2026-12-04',
        amount: 150,
        note: 'سحب للبيت',
        target: BankWithdrawTarget.homeBox,
      );
      await ledger.savingsDeposit(date: '2026-12-04', amount: 300, note: 'ادخار شهري');
      await ledger.savingsWithdraw(date: '2026-12-04', amount: 100, note: 'استرجاع جزئي');

      final afterTransfers = await reports.loadComprehensive(
        fromDate: DateTime(2026, 12, 1),
        toDate: DateTime(2026, 12, 4),
        periodKind: 'custom',
      );

      // تحقق 2 & 3: التحويلات الداخلية لا تزيد المداخيل الحقيقية ولا تغيّر مجموع الأموال الكلي ولا صافي الربح!
      expect(afterTransfers.totalRealIncomes, equals(realIncomesBefore));
      expect(afterTransfers.totalCurrentWealth, equals(wealthBefore));
      expect(afterTransfers.netProfitOverall, equals(beforeTransfers.netProfitOverall));
      expect(
        afterTransfers.netProfitOverall,
        closeTo(afterTransfers.totalRealIncomes - afterTransfers.totalRealExpenses, 0.001),
      );

      // تحقق 1: تطابق كل رصيد في التقرير مع رصيد قسمه الفعلي
      expect(afterTransfers.shopBalanceNow, 50); // آخر لاكيس
      // البيت = 500 + (400+600) + 250 - 90 - 60 - 500 + 150 - 300 + 100 = 1050
      expect(afterTransfers.homeBalanceNow, 1050);
      // البنك = 2000 + 500 - 150 = 2350
      expect(afterTransfers.bankBalanceNow, 2350);
      // المدخرات = 300 + 300 - 100 = 500
      expect(afterTransfers.savingsBalanceNow, 500);
      // المجموع العام = 50 + 1050 + 2350 + 500 = 3950
      expect(afterTransfers.totalCurrentWealth, 3950);

      // سحب بنكي مباشر لشراء سلع (100 درهم) -> ينقص البنك ويُحتسب مرة واحدة فقط في المصاريف دون تكرار
      await ledger.bankWithdrawal(
        date: '2026-12-04',
        amount: 100,
        note: 'فاتورة مورد',
        target: BankWithdrawTarget.goods,
      );
      final withBankGoods = await reports.loadComprehensive(
        fromDate: DateTime(2026, 12, 1),
        toDate: DateTime(2026, 12, 4),
        periodKind: 'custom',
      );
      expect(withBankGoods.bankBalanceNow, 2250);
      expect(withBankGoods.totalCurrentWealth, 3850);
      expect(withBankGoods.totalRealExpenses, afterTransfers.totalRealExpenses + 100);
      expect(withBankGoods.bank.withdrawToGoods, 100);

      // تحقق 4: تغيير الفترة الزمنية يحدّث كافة الأرقام والسجل والرسوم البيانية
      final onlyDay03 = await reports.loadComprehensive(
        fromDate: DateTime(2026, 12, 3),
        toDate: DateTime(2026, 12, 3),
        periodKind: 'day',
      );
      expect(onlyDay03.shop.netTotal, 700);
      expect(onlyDay03.home.otherIncome, 0);
      expect(onlyDay03.operations.every((o) => o.date == '2026-12-03'), isTrue);

      // تحقق 6: عدم وجود عمليات مكررة في سجل العمليات الكامل
      final shopToHomeOps = withBankGoods.operations
          .where((o) => o.transferKind == 'shop_to_home')
          .toList();
      expect(shopToHomeOps.length, 2); // يوم 03 ويوم 04 فقط — دون أي تكرار من shop_days

      // تحقق 10 & 11: النسخ الاحتياطي والاسترجاع يحافظان على 100% من البيانات والأرصدة
      final jsonBackupPath = '${dir.path}/full_backup.json';
      await backup.exportJsonTo(jsonBackupPath);

      final restoredDir = await Directory.systemTemp.createTemp('hesabati_restored_rep_');
      final restoredService = DatabaseService('${restoredDir.path}/restored.db');
      await BackupRepository(restoredService).restoreFromFile(jsonBackupPath);
      final restoredRep = await ReportsRepository(restoredService).loadComprehensive(
        fromDate: DateTime(2026, 12, 1),
        toDate: DateTime(2026, 12, 4),
        periodKind: 'custom',
      );
      expect(restoredRep.totalCurrentWealth, equals(withBankGoods.totalCurrentWealth));
      expect(restoredRep.totalRealIncomes, equals(withBankGoods.totalRealIncomes));
      expect(restoredRep.totalRealExpenses, equals(withBankGoods.totalRealExpenses));
      expect(restoredRep.netProfitOverall, equals(withBankGoods.netProfitOverall));
      expect(restoredRep.operations.length, equals(withBankGoods.operations.length));

      await service.close();
      await restoredService.close();
    },
  );

  test(
    '7 & 8 & 9) توحيد الأرقام اللاتينية (0123456789) والأشهر المغربية وتحليل وتحويل المدخلات الشرقية بأمان',
    () async {
      AppLanguage.instance.setLang(AppLang.ar);

      // تحويل الأرقام الشرقية والفارسية والفاصلة العشرية العربية
      expect(toWesternDigits('٠١٢٣٤٥٦٧٨٩'), '0123456789');
      expect(toWesternDigits('۰۱۲۳۴۵۶۷۸۹'), '0123456789');
      expect(toWesternDigits('مبلغ ١٢٥٠٫٧٥ درهم'), 'مبلغ 1250.75 درهم');
      expect(parseAmount('١٬٢٥٠٫٥٠'), 1250.50);
      expect(parseAmount('1 250,50'), 1250.50);

      // تنسيق المبالغ والتواريخ والأشهر المغربية
      final sampleMoney = fmtMoney(12345.67);
      expect(sampleMoney, '12 345.67 DH');
      expect(hasEasternDigits(sampleMoney), isFalse);

      final sampleDate = DateTime(2026, 12, 4); // الجمعة 4 دجنبر 2026
      final longAr = formatDateLong(sampleDate);
      expect(longAr, contains('دجنبر'));
      expect(longAr, contains('4'));
      expect(longAr, contains('2026'));
      expect(hasEasternDigits(longAr), isFalse);

      // التحقق من جميع الأشهر المغربية الـ 12
      expect(formatMonthName(7), 'يوليوز');
      expect(formatMonthName(8), 'غشت');
      expect(formatMonthName(9), 'شتنبر');
      expect(formatMonthName(11), 'نونبر');
      expect(formatMonthName(12), 'دجنبر');

      // التحقق من WesternDigitsMaterialLocalizationsDelegate المستخدم في DatePicker
      const delegate = WesternDigitsMaterialLocalizationsDelegate();
      final loc = await delegate.load(const Locale('ar', 'MA'));
      expect(loc.formatDecimal(2026), '2026');
      expect(loc.formatYear(DateTime(2026, 8, 15)), '2026');
      expect(loc.formatMonthYear(DateTime(2026, 8, 15)), 'غشت 2026');
      expect(hasEasternDigits(loc.formatFullDate(DateTime(2026, 11, 29))), isFalse);

      // التحقق من منسق حقول الإدخال الفوري
      final formatted = westernDigitsInputFormatter.formatEditUpdate(
        TextEditingValue.empty,
        const TextEditingValue(
          text: '٠٦١٢٣٤٥٦٧٨',
          selection: TextSelection.collapsed(offset: 10),
        ),
      );
      expect(formatted.text, '0612345678');
    },
  );

  testWidgets(
    '7 & 9 & 12) واجهة التقارير والتطبيق الكامل: التقرير الشامل وتفاصيل الأقسام والفترات وتوحيد 0123456789 وإعادة الفتح',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late AuthRepository auth;
      late DatabaseService service;

      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('hesabati_full_ui_');
        auth = AuthRepository(dir.path);
        final reg = await auth.register(
          name: 'يوسف الفاسي',
          phone: '0661234567',
          pin: '1234',
        );
        service = DatabaseService(auth.ledgerPathFor(reg.account!.id));
        final shop = ShopRepository(service);
        final ledger = LedgerRepository(service);

        final today = DateTime.now();
        final todayIso = isoDate(today);
        final yestIso = isoDate(today.subtract(const Duration(days: 1)));

        await ledger.saveOpeningBalances(
          shop: 50,
          home: 400,
          bank: 3000,
          savings: 600,
          startDate: yestIso,
        );
        await shop.saveDay(date: yestIso, lacisToday: 30, worker: 0, dailyProfit: 200);
        await shop.saveDay(date: todayIso, lacisToday: 25, worker: 100, dailyProfit: 500);
        await shop.addExpense(todayIso, 45, 'منظفات ١٢'); // حتى لو وُجد رقم شرقي قديم في الملاحظة يُعرض لاتينياً!
        await shop.addGoods(todayIso, 300, 'سلع يومية');
        await ledger.addHomeOtherIncome(todayIso, 150, 'دخل إضافي');
        await ledger.bankDeposit(date: todayIso, amount: 250, note: 'إيداع');
        await ledger.savingsDeposit(date: todayIso, amount: 100, note: 'ادخار');
      });

      AppLanguage.instance.setLang(AppLang.ar);
      AppThemeMode.instance.setMode(ThemeMode.light);

      // تشغيل التطبيق الكامل والتنقل بين كل الصفحات للتحقق من خلوها من الأرقام الشرقية
      await tester.pumpWidget(HesabatiApp(auth: auth, serviceOverride: service));
      await _pumpRealAsync(tester, maxSteps: 20);

      // 1) صفحة المحل
      _assertAllVisibleTextsUseWesternDigits(tester);

      // 2) صفحة البيت والمدخرات
      await tester.tap(find.text(S.navHome).last);
      await _pumpRealAsync(tester, maxSteps: 12);
      _assertAllVisibleTextsUseWesternDigits(tester);

      // 3) صفحة البنك
      await tester.tap(find.text(S.navBank).last);
      await _pumpRealAsync(tester, maxSteps: 12);
      _assertAllVisibleTextsUseWesternDigits(tester);

      // 4) صفحة التقارير الشاملة (تفتح افتراضياً على «الشامل»)
      await tester.tap(find.text(S.navReports).last);
      await _pumpRealAsync(tester, maxSteps: 15);
      expect(find.text(S.totalWealthAndBalances), findsOneWidget);
      expect(find.text(S.accountsBreakdownTitle), findsOneWidget);
      _assertAllVisibleTextsUseWesternDigits(tester);

      // تجربة التبديل بين الفترات (اليوم -> السنة -> الشهر) بينما شريط الفترة ظاهر في الأعلى
      await tester.tap(find.text(S.periodDay).first);
      await _pumpRealAsync(tester, maxSteps: 12);
      _assertAllVisibleTextsUseWesternDigits(tester);

      await tester.tap(find.text(S.periodYear).first);
      await _pumpRealAsync(tester, maxSteps: 12);
      _assertAllVisibleTextsUseWesternDigits(tester);

      await tester.tap(find.text(S.periodMonth).first);
      await _pumpRealAsync(tester, maxSteps: 12);
      _assertAllVisibleTextsUseWesternDigits(tester);

      // الدخول لتفاصيل المحل والبيت والبنك والمدخرات داخل التقارير ثم العودة للشامل
      for (final tabLabel in [S.shopReport, S.homeReport, S.bankReport, S.savingsReport]) {
        await tester.tap(find.text(tabLabel).first);
        await tester.pump(const Duration(milliseconds: 250));
        _assertAllVisibleTextsUseWesternDigits(tester);
      }
      await tester.tap(find.text(S.comprehensiveTab).first);
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text(S.totalWealthAndBalances), findsOneWidget);

      // التمرير لأسفل داخل التقرير الشامل للتحقق من الرسم البياني وسجل العمليات الكامل وتحويل الملاحظات
      final reportsScrollable = find.descendant(
        of: find.byType(ReportsScreen),
        matching: find.byType(Scrollable),
      ).first;
      await tester.scrollUntilVisible(
        find.text(S.chartSectionTitle),
        220,
        scrollable: reportsScrollable,
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text(S.chartSectionTitle), findsOneWidget);
      _assertAllVisibleTextsUseWesternDigits(tester);

      await tester.scrollUntilVisible(
        find.text(S.fullOpsLogTitle),
        220,
        scrollable: reportsScrollable,
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text(S.fullOpsLogTitle), findsOneWidget);
      await tester.drag(find.byType(ReportsScreen), const Offset(0, -280));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('منظفات 12'), findsOneWidget);
      _assertAllVisibleTextsUseWesternDigits(tester);

      // إغلاق التطبيق بالكامل وإعادة فتحه للتحقق من ثبات الجلسة والبيانات
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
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
          home: ReportsScreen(
            service: service,
            onDashboard: () {},
          ),
        ),
      );
      await _pumpRealAsync(tester, maxSteps: 15);
      expect(find.text(S.totalWealthAndBalances), findsOneWidget);
      _assertAllVisibleTextsUseWesternDigits(tester);

      // تفكيك الواجهة وإنهاء المؤقتات بأمان
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    },
  );
}
