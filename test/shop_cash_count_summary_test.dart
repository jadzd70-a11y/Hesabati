import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/core/formatters.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/ui/shop/shop_screen.dart';

Future<void> _pumpRealAsync(WidgetTester tester, {int maxSteps = 20}) async {
  for (var i = 0; i < maxSteps; i++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets('ملخص اليوم يعرض «يوم مغلق» وتفاصيل عدّ النقود ومجموعها', (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late DatabaseService service;
    late ShopRepository shop;
    final now = DateTime.now();
    var target = DateTime(now.year, now.month, now.day);
    while (target.weekday == DateTime.sunday) {
      target = target.subtract(const Duration(days: 1));
    }
    final todayIso = isoDate(target);

    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_summary_');
      service = DatabaseService('${dir.path}/summary.db');
      shop = ShopRepository(service);
      await shop.addExpense(todayIso, 25, 'أكياس');
      await shop.closeDay(
        date: todayIso,
        lacisToday: 3318,
        counts: <double, int>{50: 48, 20: 35, 10: 15, 5: 8, 2: 10, 1: 6, 0.5: 4},
      );
    });

    AppLanguage.instance.setLang(AppLang.ar);
    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      builder: (context, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: child ?? const SizedBox.shrink(),
      ),
      home: ShopScreen(service: service, onDashboard: () {}),
    ));
    await _pumpRealAsync(tester);
    final state = tester.state<ShopScreenState>(find.byType(ShopScreen));
    await tester.runAsync(() => state.goToDate(target));
    await tester.pump();

    expect(find.byKey(const Key('cash_count_summary')), findsOneWidget);
    expect(find.text('يوم مغلق'), findsOneWidget);
    expect(find.text('تفاصيل عدّ النقود'), findsOneWidget);
    expect(find.text('مجموع العدّ'), findsOneWidget);
    expect(find.text(fmtMoney(3318)), findsWidgets);
    expect(find.byKey(const Key('pending_close_card')), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
  });
}
