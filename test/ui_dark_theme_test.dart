import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/ui/design/adaptive.dart';
import 'package:hesabati/ui/shop/shop_screen.dart';
import 'package:hesabati/ui/widgets.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  setUpAll(() => AppLanguage.instance.setLang(AppLang.ar));

  testWidgets('PremiumCard يتحوّل إلى سطح ليلي في الوضع الداكن', (tester) async {
    Color? cardColor;

    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      darkTheme: buildHesabatiDarkTheme(),
      themeMode: ThemeMode.dark,
      home: Scaffold(
        body: PremiumCard(
          child: Builder(builder: (c) {
            cardColor = appSurface(c);
            return const Text('اختبار');
          }),
        ),
      ),
    ));

    expect(cardColor, kNightSurface);
    final containers = tester.widgetList<Container>(find.byType(Container));
    final decorated = containers.where((c) {
      final d = c.decoration;
      return d is BoxDecoration && d.color == kNightSurface;
    });
    expect(decorated, isNotEmpty, reason: 'بطاقة داكنة فعلية');
    expect(tester.takeException(), isNull);
  });

  testWidgets('شاشة المحل تتبدّل خلفيتها إلى kNightBg في الوضع الداكن',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late DatabaseService service;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hs_dark_shop_');
      service = DatabaseService('${dir.path}/dark.db');
      await service.database;
    });

    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      darkTheme: buildHesabatiDarkTheme(),
      themeMode: ThemeMode.dark,
      home: ShopScreen(service: service, onDashboard: () {}),
    ));
    await tester.pump(const Duration(milliseconds: 150));

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.backgroundColor, kNightBg);
    expect(tester.takeException(), isNull);
  });

  testWidgets('الوضع الفاتح يبقى كما هو (عاجي)', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late DatabaseService service;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hs_light_shop_');
      service = DatabaseService('${dir.path}/light.db');
      await service.database;
    });

    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      home: ShopScreen(service: service, onDashboard: () {}),
    ));
    await tester.pump(const Duration(milliseconds: 150));

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.backgroundColor, kIvory);
    expect(tester.takeException(), isNull);
  });

  testWidgets('اختيار الوضع يُحفظ ويُستعاد (AppThemeMode)', (tester) async {
    expect(AppThemeMode.instance.asString, 'light');
    AppThemeMode.instance.setMode(ThemeMode.dark);
    expect(AppThemeMode.instance.asString, 'dark');
    AppThemeMode.instance.setFromString('system');
    expect(AppThemeMode.instance.asString, 'system');
    AppThemeMode.instance.setFromString('dark');
    expect(AppThemeMode.instance.value, ThemeMode.dark);
    // إعادة الضبط الافتراضي حتى لا تتأثر بقية الاختبارات
    AppThemeMode.instance.setMode(ThemeMode.light);
  });
}
