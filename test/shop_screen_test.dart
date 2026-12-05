import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/formatters.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/ui/main_shell.dart';
import 'package:hesabati/ui/shop/shop_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets('MainShell boots directly on cream ShopScreen and updates Net Profit live', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late Directory dir;
    late AuthRepository auth;
    late HesabatiAccount account;
    late DatabaseService db;

    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('hesabati_shop_ui_test_');
      auth = AuthRepository(dir.path);
      final reg = await auth.register(
        name: 'تاجر الاختبار',
        phone: '0611223344',
        pin: '1234',
      );
      account = reg.account!;
      db = DatabaseService(auth.ledgerPathFor(account.id));
      final shop = ShopRepository(db);

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final yesterday = today.subtract(const Duration(days: 1));

      await shop.saveDay(date: isoDate(yesterday), lacisToday: 2850, worker: 0, dailyProfit: 0);
      await shop.addExpense(isoDate(today), 420, 'كهرباء ولوازم');
      await shop.addGoods(isoDate(today), 1200, 'سلعة');
      await shop.saveDay(date: isoDate(today), lacisToday: 3400, worker: 800, dailyProfit: 0);
    });

    AppLanguage.instance.setLang(AppLang.ar);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildHesabatiTheme(),
        builder: (context, child) => Directionality(
          textDirection: TextDirection.rtl,
          child: child ?? const SizedBox.shrink(),
        ),
        home: MainShell(
          service: db,
          auth: auth,
          account: account,
          onLoggedOut: () {},
        ),
      ),
    );

    final shopState = tester.state<ShopScreenState>(find.byType(ShopScreen));
    await tester.runAsync(() async {
      await shopState.reload();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();

    // 1) يفتح مباشرة على صفحة المحل وتكون الخلفية كريمية فاتحة وليست خضراء داكنة
    final shopScaffold = tester.widget<Scaffold>(
      find.descendant(of: find.byType(ShopScreen), matching: find.byType(Scaffold)),
    );
    expect(shopScaffold.backgroundColor, equals(const Color(0xFFF5F0E3)));

    // 2) جميع العناصر المطلوبة لصفحة المحل ظاهرة فعلاً
    expect(find.text('مجموع لاكيس اليوم'), findsOneWidget);
    expect(find.text('مجموع كاش اليوم'), findsOneWidget);
    expect(find.text('مجموع لاكيس البارحة'), findsOneWidget);
    expect(find.text('أجرة العامل الأسبوعية'), findsAtLeastNWidgets(1));
    expect(find.text('مصاريف المحل'), findsAtLeastNWidgets(1));
    expect(find.text('مشتريات السلع'), findsAtLeastNWidgets(1));
    expect(find.text('الربح الصافي'), findsOneWidget);

    // صافي الربح = (3400 + 800 + 420 + 1200 + 0) - 2850 = 2970.00 DH
    expect(find.text(fmtMoney(2970)), findsOneWidget);

    // 3) اختبار تعديل «مجموع لاكيس اليوم» وتحديث الربح الصافي حياً في قاعدة البيانات والواجهة
    await tester.tap(find.text('مجموع لاكيس اليوم'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final field = find.descendant(of: find.byType(Dialog), matching: find.byType(TextField));
    await tester.enterText(field, '3600');
    await tester.tap(find.text('حفظ'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await shopState.reload();
    });
    await tester.pump();

    // صافي الربح الجديد = (3600 + 800 + 420 + 1200 + 0) - 2850 = 3170.00 DH
    expect(find.text(fmtMoney(3170)), findsOneWidget);

    // إنهاء مؤقت SnackBar وإلغاء الشجرة قبل إغلاق قاعدة البيانات
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await db.close();
      await auth.close();
    });
  });
}
