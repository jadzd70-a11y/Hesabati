import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/ui/bank/bank_screen.dart';
import 'package:hesabati/ui/home_box/home_box_screen.dart';
import 'package:hesabati/ui/reports/reports_screen.dart';
import 'package:hesabati/ui/shop/shop_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// رسم كل الشاشات الرئيسية على أحجام شاشات حقيقية والتأكد من غياب أي Overflow.
void _report(List<String> problems) {
  try {
    final f = File('smoke_report.txt');
    f.writeAsStringSync('${problems.join('\n')}\n', mode: FileMode.append);
  } catch (_) {}
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  setUpAll(() => AppLanguage.instance.setLang(AppLang.ar));

  const widths = <double>[320, 360, 411];

  for (final width in widths) {
    testWidgets('الشاشات الأربع تُرسم بلا Overflow عند عرض ${width.toInt()}dp',
        (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      late DatabaseService service;
      await tester.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('hs_smoke_${width.toInt()}_');
        service = DatabaseService('${dir.path}/smoke.db');
        await service.database;
      });

      final screens = <String, WidgetBuilder>{
        'المحل': (_) => ShopScreen(service: service, onDashboard: () {}),
        'البيت': (_) => HomeBoxScreen(service: service, onDashboard: () {}),
        'البنك': (_) => BankScreen(service: service, onDashboard: () {}),
        'التقارير': (_) => ReportsScreen(service: service, onDashboard: () {}),
      };

      final problems = <String>[];
      for (final entry in screens.entries) {
        await tester.pumpWidget(MaterialApp(
          theme: buildHesabatiTheme(),
          builder: (context, child) => Directionality(
            textDirection: TextDirection.rtl,
            child: child ?? const SizedBox.shrink(),
          ),
          home: Builder(builder: entry.value),
        ));

        await tester.pump(const Duration(milliseconds: 120));
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 60));
        });
        await tester.pump(const Duration(milliseconds: 320));

        final failure = tester.takeException();
        if (failure != null) {
          final line = 'SMOKE:${width.toInt()}:${entry.key}:${failure.toString().split("\n").first}';
          // ignore: avoid_print
          print(line);
          problems.add(line);
        }
      }
      _report(problems);
      expect(problems, isEmpty, reason: problems.join(' | '));
    });
  }

  testWidgets('الشاشات الأربع تُرسم في الوضع الداكن بلا Overflow', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late DatabaseService service;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hs_smoke_dark_');
      service = DatabaseService('${dir.path}/smoke_dark.db');
      await service.database;
    });

    final screens = <String, Widget>{
      'المحل': ShopScreen(service: service, onDashboard: () {}),
      'البيت': HomeBoxScreen(service: service, onDashboard: () {}),
      'البنك': BankScreen(service: service, onDashboard: () {}),
      'التقارير': ReportsScreen(service: service, onDashboard: () {}),
    };

    final darkProblems = <String>[];
    for (final entry in screens.entries) {
      await tester.pumpWidget(MaterialApp(
        theme: buildHesabatiTheme(),
        darkTheme: buildHesabatiDarkTheme(),
        themeMode: ThemeMode.dark,
        home: entry.value,
      ));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 60));
      });
      await tester.pump(const Duration(milliseconds: 320));
      final failure = tester.takeException();
      if (failure != null) {
        final line = 'SMOKE:dark:${entry.key}:${failure.toString().split("\n").first}';
        // ignore: avoid_print
        print(line);
        darkProblems.add(line);
      }
    }
    _report(darkProblems);
    expect(darkProblems, isEmpty, reason: darkProblems.join(' | '));
  });
}
