import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/core/formatters.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/ui/home_box/home_box_screen.dart';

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

  testWidgets('صفحة البيت: كشف تاريخي كامل وتغيير التاريخ لا يغيّر الرصيد الحالي',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late DatabaseService service;
    late LedgerRepository ledger;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_home_ui_');
      service = DatabaseService(p.join(dir.path, 'home.db'));
      ledger = LedgerRepository(service);
      await ledger.saveOpeningBalances(
        shop: 0,
        home: 1000,
        bank: 0,
        startDate: '2026-12-01',
      );
      await ledger.addHomeOtherIncome('2026-12-01', 200, 'دخل');
      await ledger.addHomeExpense('2026-12-02', 50, 'مصروف');
    });

    AppLanguage.instance.setLang(AppLang.ar);
    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      builder: (context, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: child ?? const SizedBox.shrink(),
      ),
      home: HomeBoxScreen(service: service, onDashboard: () {}),
    ));
    await _pumpRealAsync(tester);
    final state = tester.state<HomeBoxScreenState>(find.byType(HomeBoxScreen));
    await tester.runAsync(state.reload);
    await tester.pump();

    expect(find.byKey(const Key('home_statement')), findsOneWidget);
    expect(find.text('رصيد بداية اليوم'), findsOneWidget);
    expect(find.text('التحويلات الداخلة'), findsOneWidget);
    expect(find.text('التحويلات الخارجة'), findsOneWidget);
    expect(find.byKey(const Key('home_statement_end')), findsOneWidget);

    // الانتقال إلى 1 ديسمبر: رصيد النهاية 1200.
    await tester.runAsync(() => state.goToDate(DateTime(2026, 12, 1)));
    await tester.pump();
    expect(find.text(fmtMoney(1200)), findsWidgets);

    // الانتقال إلى 2 ديسمبر: 1150، ثم الرصيد الحالي يبقى 1150.
    await tester.runAsync(() => state.goToDate(DateTime(2026, 12, 2)));
    await tester.pump();
    expect(find.text(fmtMoney(1150)), findsWidgets);
    final current = await tester.runAsync(ledger.homeBalance);
    expect(current, 1150);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
  });
}
