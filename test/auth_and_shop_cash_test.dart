import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/formatters.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/services/profit_calculator.dart';
import 'package:hesabati/ui/auth/login_screen.dart';
import 'package:hesabati/ui/auth/email_register_screen.dart';
import 'package:hesabati/ui/shop/shop_screen.dart';
import 'package:hesabati/ui/widgets.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// ضخّ متناوب بين الوقت الحقيقي (لعمليات SQLite FFI متعددة الخطوات) وFakeAsync في اختبارات الواجهة
Future<void> _pumpRealAsync(
  WidgetTester tester, {
  int maxSteps = 30,
  bool Function()? until,
}) async {
  for (int i = 0; i < maxSteps; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(milliseconds: 50));
    if (until != null && until()) break;
  }
  await tester.pump(const Duration(milliseconds: 350));
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets(
    '1 & 2) شاشة الدخول المبسّطة: ثلاث نقاط فقط، والحساب القديم بالهاتف يدخل كما كان',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late AuthRepository auth;
      HesabatiAccount? loggedInAccount;
      late HesabatiAccount seeded;

      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('hesabati_reg_flow_');
        auth = AuthRepository(dir.path);
        // حساب محلي قديم (هاتف + رمز) — نتحقق أنه يبقى قابلاً للدخول بلا تغيير.
        final created = await auth.register(
          name: 'أنس التاجر',
          phone: '0612345678',
          pin: '2580',
          autoLogin: false,
        );
        expect(created.ok, isTrue);
        seeded = created.account!;
      });

      AppLanguage.instance.setLang(AppLang.ar);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildHesabatiTheme(),
          builder: (context, child) => Directionality(
            textDirection: TextDirection.rtl,
            child: child ?? const SizedBox.shrink(),
          ),
          home: LoginScreen(
            auth: auth,
            onAuthenticated: (acc) async {
              loggedInAccount = acc;
            },
          ),
        ),
      );
      await tester.pump();

      // 1) الواجهة المبسّطة: بريد + كود + «نسيت الكود السري؟» + «إنشاء حساب جديد».
      expect(find.text('نسيت الكود السري؟'), findsOneWidget);
      expect(find.text('إنشاء حساب جديد'), findsOneWidget);
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.text('مفتاح الاسترداد'), findsNothing,
          reason: 'مفتاح الاسترداد لا يُطلب في الدخول العادي');
      expect(find.text('لدي حساب Hesabati'), findsNothing);

      // 2) «إنشاء حساب جديد» يفتح واجهة البريد: اسم + بريد + كود + تأكيد.
      await tester.ensureVisible(find.text('إنشاء حساب جديد'));
      await tester.tap(find.text('إنشاء حساب جديد'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(EmailRegisterScreen), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(EmailRegisterScreen),
          matching: find.byType(TextField),
        ),
        findsNWidgets(4),
      );
      Navigator.of(tester.element(find.byType(EmailRegisterScreen))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(EmailRegisterScreen), findsNothing);
      expect(find.byType(LoginScreen), findsOneWidget);

      // 3) الحساب القديم: الرقم + الرمز يفتحان نفس الحساب بلا أي تغيير في بياناته.
      final loginFields = find.descendant(
        of: find.byType(LoginScreen),
        matching: find.byType(TextField),
      );
      await tester.enterText(loginFields.at(0), '0612345678');
      await tester.enterText(loginFields.at(1), '2580');
      await tester.tap(find.descendant(
        of: find.byType(LoginScreen),
        matching: find.byType(PrimaryButton),
      ));
      await tester.pump();
      await _pumpRealAsync(
        tester,
        maxSteps: 35,
        until: () => loggedInAccount != null,
      );

      expect(loggedInAccount, isNotNull);
      expect(loggedInAccount!.name, equals('أنس التاجر'));
      expect(loggedInAccount!.phone, equals('0612345678'));
      expect(loggedInAccount!.id, equals(seeded.id));

      await tester.runAsync(() async {
        final session = await auth.currentAccount();
        expect(session, isNotNull);
        expect(session!.id, equals(loggedInAccount!.id));
      });

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    },
  );

  test(
    '3 & 4 & 5) الكاش اليوم يُخصم من لاكيس المحل ويُضاف للبيت مرة واحدة بلا تكرار ولا ربح إضافي',
    () async {
      final dir = await Directory.systemTemp.createTemp('hesabati_shop_calc_');
      final service = DatabaseService('${dir.path}/ledger.db');
      final shop = ShopRepository(service);
      final ledger = LedgerRepository(service);

      // البارحة: الصرف المتبقي في الصندوق = 20 درهم
      await shop.saveDay(
        date: '2026-12-03',
        lacisToday: 20,
        worker: 0,
        dailyProfit: 0,
      );

      // اليوم: صندوق المحل قبل سحب الكاش = 515 درهم
      await shop.saveDay(
        date: '2026-12-04',
        lacisToday: 515,
        worker: 0,
        dailyProfit: 0,
      );
      var view = await shop.getDay('2026-12-04');
      expect(view.lacisToday, 515);
      expect(view.cashToday, 0);
      expect(view.prevLacis, 20);
      expect(view.net, 495); // (515 + 0 + 0 + 0 + 0) - 20 = 495

      // سحب الكاش اليوم = 500 درهم: يُخصم من لاكيس المحل ويُضاف لصندوق البيت
      await shop.saveCashToday(date: '2026-12-04', cashToday: 500);
      view = await shop.getDay('2026-12-04');
      expect(view.lacisToday, 15, reason: 'الكاش المسحوب لم يبقَ في صندوق المحل');
      expect(view.cashToday, 500);
      expect(await ledger.homeBalance(), 500);
      expect(view.net, 495, reason: 'التحويل الداخلي لا يضيف ربحاً (515 = 15 + 500)');

      // تخفيض الكاش إلى 450: يُرجَع الفرق للمحل ويُحدَّث التحويل بلا تكرار
      await shop.saveCashToday(date: '2026-12-04', cashToday: 450);
      view = await shop.getDay('2026-12-04');
      expect(view.lacisToday, 65);
      expect(view.cashToday, 450);
      expect(await ledger.homeBalance(), 450, reason: 'تحويل واحد فقط لنفس اليوم');

      // إعادة حفظ نفس المبلغ: لا تغيير إطلاقاً (عملية idempotent)
      await shop.saveCashToday(date: '2026-12-04', cashToday: 450);
      view = await shop.getDay('2026-12-04');
      expect(view.lacisToday, 65);
      expect(await ledger.homeBalance(), 450);

      // كاش أكبر من المتوفر في الصندوق يُرفض بلا أي أثر
      await expectLater(
        shop.saveCashToday(date: '2026-12-04', cashToday: 750),
        throwsA(isA<HesabatiException>()),
      );
      view = await shop.getDay('2026-12-04');
      expect(view.lacisToday, 65);
      expect(view.cashToday, 450);

      // تعديل لاكيس اليوم لا يغيّر الكاش ولا يضاعف تحويل البيت
      await shop.saveDay(
        date: '2026-12-04',
        lacisToday: 25,
        worker: view.worker,
        dailyProfit: view.cashToday,
      );
      view = await shop.getDay('2026-12-04');
      expect(view.lacisToday, 25);
      expect(view.cashToday, 450, reason: 'تعديل لاكيس اليوم لا يغيّر كاش اليوم');
      expect(await ledger.homeBalance(), 450);

      // بقية عناصر المعادلة: العامل + المصاريف + السلع
      await shop.saveDay(
        date: '2026-12-04',
        lacisToday: 25,
        worker: 100,
        dailyProfit: view.cashToday,
      );
      await shop.addExpense('2026-12-04', 40, 'كهرباء');
      await shop.addGoods('2026-12-04', 235, 'سلعة يومية');

      view = await shop.getDay('2026-12-04');
      // المعادلة الحرفية بعد خصم الكاش: (25 + 450 + 100 + 40 + 235) - 20 = 830
      expect(view.net, 830);
      expect(
        ProfitCalculator.netProfit(
          lacisToday: 25,
          cashToday: 450,
          worker: 100,
          expensesTotal: 40,
          goodsTotal: 235,
          prevLacis: 20,
        ),
        830,
      );

      // صف تحويل واحد فقط في جدول transfers لهذا التاريخ
      final rawDb = await service.database;
      final transfers = await rawDb.query(
        'transfers',
        where: "kind = 'shop_to_home' AND date = ?",
        whereArgs: ['2026-12-04'],
      );
      expect(transfers.length, 1);
      expect((transfers.first['amount'] as num).toDouble(), 450);

      await service.close();
    },
  );

  testWidgets(
    '6) واجهة المحل: تعديل الكاش ولاكيس بشكل مستقل + التحديث المباشر للربح الصافي + عدم تكرار التحويل عند إعادة فتح الصفحة',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late DatabaseService service;
      late ShopRepository shop;
      late LedgerRepository ledger;
      late String todayIso;

      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('hesabati_shop_reopen_');
        service = DatabaseService('${dir.path}/shop_ui.db');
        shop = ShopRepository(service);
        ledger = LedgerRepository(service);

        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final yesterday = today.subtract(const Duration(days: 1));
        todayIso = isoDate(today);

        await shop.saveDay(date: isoDate(yesterday), lacisToday: 10, worker: 0, dailyProfit: 0);
      // صندوق المحل قبل سحب الكاش = 620 درهم (يُخصم منه 600 لاحقاً فيبقى 20)
      await shop.saveDay(date: todayIso, lacisToday: 620, worker: 100, dailyProfit: 0);
        await shop.addExpense(todayIso, 30, 'أكياس');
        await shop.addGoods(todayIso, 200, 'بضاعة');
      });

      AppLanguage.instance.setLang(AppLang.ar);

      Widget buildApp() => MaterialApp(
            theme: buildHesabatiTheme(),
            builder: (context, child) => Directionality(
              textDirection: TextDirection.rtl,
              child: child ?? const SizedBox.shrink(),
            ),
            home: ShopScreen(
              service: service,
              onDashboard: () {},
            ),
          );

      await tester.pumpWidget(buildApp());
      await _pumpRealAsync(tester, maxSteps: 12);
      var shopState = tester.state<ShopScreenState>(find.byType(ShopScreen));
      await tester.runAsync(() async {
        await shopState.reload();
      });
      await tester.pump();

      // قبل إدخال الكاش: دخل اليوم = (620 + 0 + 100 + 30 + 200) - 10 = 940.00 DH
      expect(find.text(fmtMoney(940)), findsOneWidget);

      // النقر على بطاقة «مجموع كاش اليوم» وإدخال 600 درهم
      await tester.tap(find.text('مجموع كاش اليوم'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final cashField = find.descendant(of: find.byType(Dialog), matching: find.byType(TextField));
      await tester.enterText(cashField, '600');
      await tester.tap(find.text('حفظ'));
      await tester.pump();
      await _pumpRealAsync(tester, maxSteps: 15);
      await tester.runAsync(() async {
        await shopState.reload();
      });
      await tester.pump();

      // بعد إدخال الكاش: لاكيس 20 + كاش 600 = 620 ⇒ الدخل لا يتغيّر (تحويل داخلي)
      // (20 + 600 + 100 + 30 + 200) - 10 = 940.00 DH
      expect(find.text(fmtMoney(940)), findsOneWidget);

      // إغلاق الصفحة وإعادة فتحها عدة مرات للتأكد من عدم تكرار التحويل لصندوق البيت
      for (int i = 0; i < 3; i++) {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(buildApp());
        await _pumpRealAsync(tester, maxSteps: 12);
        shopState = tester.state<ShopScreenState>(find.byType(ShopScreen));
        await tester.runAsync(() async {
          await shopState.reload();
        });
        await tester.pump();
      }

      await tester.runAsync(() async {
        final dayView = await shop.getDay(todayIso);
        expect(dayView.lacisToday, 20);
        expect(dayView.cashToday, 600);
        expect(dayView.net, 940);

        expect(await ledger.homeBalance(), 600);
        final rawDb = await service.database;
        final rows = await rawDb.query(
          'transfers',
          where: "kind = 'shop_to_home' AND date = ?",
          whereArgs: [todayIso],
        );
        expect(rows.length, 1);
      });

      // إلغاء تركيب الواجهة وإنهاء مؤقتات SnackBar وتحذير sqflite_common (10 ثوانٍ)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    },
  );
}
