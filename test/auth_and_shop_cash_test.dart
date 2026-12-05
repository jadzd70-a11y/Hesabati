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
import 'package:hesabati/ui/auth/register_screen.dart';
import 'package:hesabati/ui/shop/shop_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets(
    '1 & 2) إنشاء الحساب يحفظ في القاعدة وينتقل مباشرةً لصفحة تسجيل الدخول مع رسالة النجاح ثم يسمح بالدخول فوراً',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late AuthRepository auth;
      HesabatiAccount? loggedInAccount;

      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('hesabati_reg_flow_');
        auth = AuthRepository(dir.path);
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

      // فتح صفحة إنشاء حساب جديد من صفحة تسجيل الدخول
      await tester.tap(find.text(S.createAccount));
      await tester.pumpAndSettle();
      expect(find.byType(RegisterScreen), findsOneWidget);

      // إدخال بيانات الحساب الجديد
      final regFields = find.descendant(
        of: find.byType(RegisterScreen),
        matching: find.byType(TextField),
      );
      expect(regFields, findsNWidgets(4));
      await tester.enterText(regFields.at(0), 'أنس التاجر');
      await tester.enterText(regFields.at(1), '0612345678');
      await tester.enterText(regFields.at(2), '2580');
      await tester.enterText(regFields.at(3), '2580');

      // تنفيذ الإنشاء (PBKDF2 + SQLite داخل runAsync)
      await tester.tap(find.text(S.register));
      await tester.pump();
      await tester.runAsync(() async {
        for (int i = 0; i < 60; i++) {
          if (await File(auth.accountsPath).exists()) {
            final checkDb = await databaseFactory.openDatabase(
              auth.accountsPath,
              options: OpenDatabaseOptions(singleInstance: false, readOnly: true),
            );
            final rows = await checkDb.query('accounts', where: 'phone = ?', whereArgs: ['0612345678']);
            await checkDb.close();
            if (rows.isNotEmpty) break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();

      // التحقق 1: لم يبقَ عالقاً في RegisterScreen وعاد مباشرةً إلى LoginScreen
      expect(find.byType(RegisterScreen), findsNothing);
      expect(find.byType(LoginScreen), findsOneWidget);

      // التحقق 2: ظهور رسالة التأكيد الحرفية المطلوبة
      expect(
        find.text('تم إنشاء حسابك بنجاح، يمكنك الآن تسجيل الدخول'),
        findsOneWidget,
      );

      // التحقق 3: الحساب حُفظ فعلياً في القاعدة ولم يُسجَّل دخوله تلقائياً قبل صفحة الدخول
      await tester.runAsync(() async {
        final checkDb = await databaseFactory.openDatabase(
          auth.accountsPath,
          options: OpenDatabaseOptions(singleInstance: false, readOnly: true),
        );
        final rows = await checkDb.query('accounts', where: 'phone = ?', whereArgs: ['0612345678']);
        await checkDb.close();
        expect(rows.length, 1);
        expect(rows.first['name'], equals('أنس التاجر'));
        expect(await auth.currentAccount(), isNull);
      });
      expect(loggedInAccount, isNull);

      // التحقق 4: رقم الهاتف مُعبّأ مسبقاً، وإدخال الرمز السري ينجح في تسجيل الدخول فوراً
      final loginFields = find.descendant(
        of: find.byType(LoginScreen),
        matching: find.byType(TextField),
      );
      final phoneCtrl = tester.widget<TextField>(loginFields.at(0)).controller!;
      expect(phoneCtrl.text, equals('0612345678'));

      await tester.enterText(loginFields.at(1), '2580');
      await tester.tap(find.text(S.login));
      await tester.pump();
      await tester.runAsync(() async {
        for (int i = 0; i < 40; i++) {
          if (loggedInAccount != null) break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      await tester.pump();

      expect(loggedInAccount, isNotNull);
      expect(loggedInAccount!.name, equals('أنس التاجر'));
      expect(loggedInAccount!.phone, equals('0612345678'));

      await tester.runAsync(() async {
        final session = await auth.currentAccount();
        expect(session, isNotNull);
        expect(session!.id, equals(loggedInAccount!.id));
        await auth.close();
      });

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    },
  );

  test(
    '3 & 4 & 5) استقلالية مجموع لاكيس اليوم عن مجموع الكاش اليوم + تحويل وحيد لصندوق البيت + دقة معادلة الربح الصافي',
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

      // اليوم: الصرف المتبقي في الصندوق = 15 درهم فقط (بدايةً بدون كاش)
      await shop.saveDay(
        date: '2026-12-04',
        lacisToday: 15,
        worker: 0,
        dailyProfit: 0,
      );
      var view = await shop.getDay('2026-12-04');
      expect(view.lacisToday, 15);
      expect(view.cashToday, 0);
      expect(view.prevLacis, 20);
      expect(view.net, -5); // (15 + 0 + 0 + 0 + 0) - 20 = -5

      // إدخال «مجموع الكاش اليوم» = 500 درهم (المسحوب من المحل والمحوّل لصندوق البيت)
      await shop.saveCashToday(date: '2026-12-04', cashToday: 500);
      view = await shop.getDay('2026-12-04');
      expect(view.lacisToday, 15, reason: 'إدخال الكاش لا يغيّر مجموع لاكيس اليوم');
      expect(view.cashToday, 500);
      expect(view.net, 495); // (15 + 500) - 20 = 495
      expect(await ledger.homeBalance(), 500);

      // تعديل «مجموع الكاش اليوم» إلى 750 درهم -> تحديث بدون مضاعفة الرصيد في البيت
      await shop.saveCashToday(date: '2026-12-04', cashToday: 750);
      view = await shop.getDay('2026-12-04');
      expect(view.lacisToday, 15);
      expect(view.cashToday, 750);
      expect(await ledger.homeBalance(), 750);

      // تعديل «مجموع لاكيس اليوم» إلى 25 درهم -> لا يغيّر الكاش ولا يضاعف تحويل البيت
      await shop.saveDay(
        date: '2026-12-04',
        lacisToday: 25,
        worker: view.worker,
        dailyProfit: view.cashToday,
      );
      view = await shop.getDay('2026-12-04');
      expect(view.lacisToday, 25);
      expect(view.cashToday, 750, reason: 'تعديل لاكيس اليوم لا يغيّر كاش اليوم');
      expect(await ledger.homeBalance(), 750);

      // إضافة بقية عناصر معادلة الربح الصافي والتحقق من التحديث المباشر
      await shop.saveDay(
        date: '2026-12-04',
        lacisToday: 25,
        worker: 100,
        dailyProfit: view.cashToday,
      );
      await shop.addExpense('2026-12-04', 40, 'كهرباء');
      await shop.addGoods('2026-12-04', 235, 'سلعة يومية');

      view = await shop.getDay('2026-12-04');
      // المعادلة الحرفية: (25 + 750 + 100 + 40 + 235) - 20 = 1130
      expect(view.net, 1130);
      expect(
        ProfitCalculator.netProfit(
          lacisToday: 25,
          cashToday: 750,
          worker: 100,
          expensesTotal: 40,
          goodsTotal: 235,
          prevLacis: 20,
        ),
        1130,
      );

      // التحقق من وجود سجل تحويل واحد فقط في جدول transfers لهذا التاريخ
      final rawDb = await service.database;
      final transfers = await rawDb.query(
        'transfers',
        where: "kind = 'shop_to_home' AND date = ?",
        whereArgs: ['2026-12-04'],
      );
      expect(transfers.length, 1);
      expect((transfers.first['amount'] as num).toDouble(), 750);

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
        await shop.saveDay(date: todayIso, lacisToday: 20, worker: 100, dailyProfit: 0);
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
      var shopState = tester.state<ShopScreenState>(find.byType(ShopScreen));
      await tester.runAsync(() async => shopState.reload());
      await tester.pump();

      // قبل إدخال الكاش: صافي الربح = (20 + 0 + 100 + 30 + 200) - 10 = 340.00 DH
      expect(find.text(fmtMoney(340)), findsOneWidget);

      // النقر على بطاقة «مجموع كاش اليوم» وإدخال 600 درهم
      await tester.tap(find.text('مجموع كاش اليوم'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      final cashField = find.descendant(of: find.byType(Dialog), matching: find.byType(TextField));
      await tester.enterText(cashField, '600');
      await tester.tap(find.text('حفظ'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 300));
        await shopState.reload();
      });
      await tester.pump();

      // صافي الربح يتحدث حياً = (20 + 600 + 100 + 30 + 200) - 10 = 940.00 DH
      expect(find.text(fmtMoney(940)), findsOneWidget);

      // إغلاق الصفحة وإعادة فتحها عدة مرات للتأكد من عدم تكرار التحويل لصندوق البيت
      for (int i = 0; i < 3; i++) {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(buildApp());
        shopState = tester.state<ShopScreenState>(find.byType(ShopScreen));
        await tester.runAsync(() async => shopState.reload());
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
        await service.close();
      });

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 12));
    },
  );
}
