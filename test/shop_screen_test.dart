import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/formatters.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/ui/shop/shop_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets('ShopScreen renders cream background, reference cards, and recalculates Net Profit live', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late DatabaseService db;

    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_shop_ui_test_');
      db = DatabaseService('${dir.path}/shop_test.db');
      final shop = ShopRepository(db);

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      // الأحد يوم توقف تلقائي: نستخدم آخر يوم عمل كمرجع للاختبار.
      var opToday = today;
      if (today.weekday == DateTime.sunday) {
        await shop.setDateOffsetDays(1);
        opToday = today.subtract(const Duration(days: 1));
      }
      var yesterday = opToday.subtract(const Duration(days: 1));
      while (yesterday.weekday == DateTime.sunday) {
        yesterday = yesterday.subtract(const Duration(days: 1));
      }

      await shop.saveDay(date: isoDate(yesterday), lacisToday: 2850, worker: 0, dailyProfit: 0);
      await shop.addExpense(isoDate(opToday), 420, 'كهرباء ولوازم');
      await shop.addGoods(isoDate(opToday), 1200, 'سلعة');
      await shop.saveDay(date: isoDate(opToday), lacisToday: 3400, worker: 800, dailyProfit: 0);
    });

    AppLanguage.instance.setLang(AppLang.ar);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildHesabatiTheme(),
        builder: (context, child) => Directionality(
          textDirection: TextDirection.rtl,
          child: child ?? const SizedBox.shrink(),
        ),
        home: ShopScreen(
          service: db,
          onDashboard: () {},
        ),
      ),
    );

    final shopState = tester.state<ShopScreenState>(find.byType(ShopScreen));
    await tester.runAsync(() async {
      await shopState.reload();
    });
    await tester.pump();

    // 1) الخلفية العامة كريمية فاتحة وليست خضراء داكنة
    final shopScaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(shopScaffold.backgroundColor, equals(kIvory));

    // 2) جميع بطاقات صفحة المحل المطلوبة ظاهرة فعلاً
    expect(find.text('مجموع لاكيس اليوم'), findsOneWidget);
    expect(find.text('مجموع كاش اليوم'), findsOneWidget);
    expect(find.text('مجموع لاكيس البارحة'), findsOneWidget);
    expect(find.text('أجرة العامل الأسبوعية'), findsAtLeastNWidgets(1));
    expect(find.text('مصاريف المحل'), findsAtLeastNWidgets(1));
    expect(find.text('مشتريات السلع'), findsAtLeastNWidgets(1));
    expect(find.text('دخل اليوم (مبيعات)'), findsOneWidget);

    // دخل اليوم = (3400 + 800 + 420 + 1200 + 0) - 2850 = 2970.00 DH
    expect(find.text(fmtMoney(2970)), findsOneWidget);

    // 3) تعديل «مجموع لاكيس اليوم» وتحديث دخل اليوم حياً
    await tester.tap(find.text('مجموع لاكيس اليوم'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final field = find.byKey(const Key('cash_lacis_field'));
    await tester.enterText(field, '3600');
    await tester.tap(find.text('حفظ لاكيس اليوم'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await shopState.reload();
    });
    await tester.pump();

    // دخل اليوم الجديد = (3600 + 800 + 420 + 1200 + 0) - 2850 = 3170.00 DH
    expect(find.text(fmtMoney(3170)), findsOneWidget);

    // إنهاء مؤقتات SnackBar ومؤقت تحذير sqflite_common (10 ثوانٍ)
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
  });

  testWidgets('R68: بطاقة «حساب لاكيس معلّق» تُكمِل اليوم بتاريخه الأصلي مرة واحدة',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late DatabaseService db;
    late ShopRepository shop;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    var pendingDate = today.subtract(const Duration(days: 1));
    while (pendingDate.weekday == DateTime.sunday) {
      pendingDate = pendingDate.subtract(const Duration(days: 1));
    }
    final yesterday = isoDate(pendingDate);

    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_shop_defer_ui_');
      db = DatabaseService('${dir.path}/shop_defer.db');
      shop = ShopRepository(db);
      await shop.addExpense(yesterday, 40, 'مصروف أمس');
      await shop.deferLacis(yesterday);
    });

    AppLanguage.instance.setLang(AppLang.ar);

    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      builder: (context, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: child ?? const SizedBox.shrink(),
      ),
      home: ShopScreen(service: db, onDashboard: () {}),
    ));

    expect(find.byType(ShopScreen), findsOneWidget);
    final state = tester.state<ShopScreenState>(find.byType(ShopScreen));
    await tester.runAsync(state.reload);
    await tester.pump();

    expect(find.byKey(const Key('pending_lacis_card')), findsOneWidget);
    expect(find.text('حساب لاكيس معلّق'), findsOneWidget);

    expect(find.byKey(const Key('complete_pending_lacis')), findsOneWidget);
    await tester.tap(find.byKey(const Key('complete_pending_lacis')));
    await tester.pump();
    // استعلام اليوم داخل _closeDay يحتاج زمن Async حقيقياً (sqflite ffi).
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byKey(const Key('cash_lacis_field')), findsOneWidget);
    expect(find.byKey(const Key('cash_counter_save')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('cash_lacis_field')), '150');
    await tester.tap(find.byKey(const Key('cash_counter_save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    late bool closed;
    late String? pending;
    await tester.runAsync(() async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        if ((await shop.getDay(yesterday)).isClosed) break;
      }
      await state.reload();
      closed = (await shop.getDay(yesterday)).isClosed;
      pending = await shop.pendingLacisDate();
    });
    await tester.pump();

    if (!closed) {
      final texts = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => t.data ?? t.textSpan?.toPlainText() ?? '')
          .where((t) => t.isNotEmpty)
          .join(' | ');
      fail('لم يُغلق اليوم. pending=$pending\nالنصوص: $texts');
    }
    expect(closed, isTrue);
    expect(pending, isNull);
    expect(find.byKey(const Key('pending_lacis_card')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
  });
}
