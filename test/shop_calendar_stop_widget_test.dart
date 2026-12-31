import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/core/formatters.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/ui/shop/shop_calendar_sheet.dart';
import 'package:hesabati/ui/shop/shop_screen.dart';

Future<(DatabaseService, ShopRepository, Directory)> _db() async {
  final dir = await Directory.systemTemp.createTemp('hesabati_calendar_ui_');
  final service = DatabaseService(p.join(dir.path, 'test.db'));
  await service.database;
  return (service, ShopRepository(service), dir);
}

Widget _wrap(Widget child) => MaterialApp(
      theme: buildHesabatiTheme(),
      builder: (context, inner) => Directionality(
        textDirection: TextDirection.rtl,
        child: inner ?? const SizedBox.shrink(),
      ),
      home: Scaffold(body: child),
    );

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets('R69: لوحة تقويم المحل تُبدّل تأخير اليوم وتحذف يوم توقف يدوي',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    AppLanguage.instance.setLang(AppLang.ar);

    late DatabaseService service;
    late ShopRepository shop;
    late Directory dir;
    await tester.runAsync(() async {
      (service, shop, dir) = await _db();
      await shop.markStopDay(
          date: '2026-01-05', reason: kShopStopSick, note: 'زكام');
    });

    await tester.pumpWidget(_wrap(ShopCalendarSheet(shop: shop)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 350)));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('shop_calendar_sheet')), findsOneWidget);
    expect(find.text('تقويم المحل وأيام التوقف'), findsOneWidget);
    expect(find.textContaining('الأحد عطلة أسبوعية'), findsWidgets);
    expect(find.textContaining('مرض'), findsOneWidget);

    final before = tester.widget<SwitchListTile>(
        find.byKey(const Key('shop_delay_switch')));
    expect(before.value, isFalse);

    await tester.tap(find.byKey(const Key('shop_delay_switch')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    await tester.pump();
    late int offset;
    await tester.runAsync(() async {
      offset = await shop.dateOffsetDays();
    });
    expect(offset, 1);
    expect(find.textContaining('متأخر يوماً'), findsOneWidget);

    await tester.tap(find.byKey(const Key('remove_stop_2026-01-05')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.byKey(const Key('confirm_remove_stop')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    await tester.pump();
    await tester.runAsync(() async {
      expect(await shop.manualStopDays(), isEmpty);
    });
    expect(find.textContaining('مرض'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
    await tester.runAsync(() async {
      await service.close();
      await dir.delete(recursive: true);
    });
  });

  testWidgets('R69: شاشة المحل في يوم الأحد تُظهر التوقف وتخفي كل الحركات',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    AppLanguage.instance.setLang(AppLang.ar);

    late DatabaseService service;
    late ShopRepository shop;
    late Directory dir;
    await tester.runAsync(() async {
      (service, shop, dir) = await _db();
      await shop.saveDay(
          date: '2026-01-02', lacisToday: 500, worker: 0, dailyProfit: 0);
      await shop.markStopDay(date: '2026-01-03', reason: kShopStopSick);
    });

    await tester.pumpWidget(_wrap(ShopScreen(service: service, onDashboard: () {})));
    final state = tester.state<ShopScreenState>(find.byType(ShopScreen));
    await tester.runAsync(() async {
      await state.goToDate(DateTime(2026, 1, 4)); // أحد تلقائي
    });
    await tester.pump();

    expect(find.byKey(const Key('stop_day_panel')), findsOneWidget);
    expect(find.text('يوم توقف — لا حركة مالية'), findsOneWidget);
    expect(find.byKey(const Key('stop_prev_lacis')), findsOneWidget);
    expect(find.text(fmtMoney(500)), findsWidgets);
    expect(find.byKey(const Key('cash_counter_open')), findsNothing);
    expect(find.byKey(const Key('defer_lacis_button')), findsNothing);
    expect(find.byKey(const Key('close_day_button')), findsNothing);

    late int sundayRows;
    late int transfers;
    await tester.runAsync(() async {
      final db = await service.database;
      sundayRows = ((await db.rawQuery(
                  'SELECT COUNT(*) c FROM shop_days WHERE date = ?',
                  ['2026-01-04']))
              .first['c'] as int?) ??
          0;
      transfers = ((await db.rawQuery('SELECT COUNT(*) c FROM transfers'))
              .first['c'] as int?) ??
          0;
    });
    expect(sundayRows, 0);
    expect(transfers, 0);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
    await tester.runAsync(() async {
      await service.close();
      await dir.delete(recursive: true);
    });
  });

  testWidgets('R69: تأخير تاريخ المحل يبدأ الشاشة على اليوم التشغيلي الأمس',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    AppLanguage.instance.setLang(AppLang.ar);

    late DatabaseService service;
    late ShopRepository shop;
    late Directory dir;
    await tester.runAsync(() async {
      (service, shop, dir) = await _db();
      await shop.setDateOffsetDays(1);
    });
    final now = DateTime.now();
    final opToday = DateTime(now.year, now.month, now.day)
        .subtract(const Duration(days: 1));

    await tester.pumpWidget(_wrap(ShopScreen(service: service, onDashboard: () {})));
    final state = tester.state<ShopScreenState>(find.byType(ShopScreen));
    await tester.runAsync(state.reload);
    await tester.pump();

    expect(find.text(formatDateLong(opToday)), findsOneWidget);
    expect(find.text('تاريخ المحل متأخر بيوم عن التاريخ الحقيقي'), findsOneWidget);
    expect(find.byKey(const Key('shop_calendar_button')), findsOneWidget);

    await tester.tap(find.byKey(const Key('shop_calendar_button')));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('shop_calendar_sheet')), findsOneWidget);

    await tester.tap(find.byKey(const Key('shop_calendar_done')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 12));
    await tester.runAsync(() async {
      await service.close();
      await dir.delete(recursive: true);
    });
  });
}
