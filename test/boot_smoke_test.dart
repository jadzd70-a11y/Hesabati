import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/main.dart';
import 'package:hesabati/ui/widgets.dart';

/// اختبار إقلاع: التطبيق يفتح ويعرض لوحة القيادة والأقسام الأربعة بشريط سفلي
void main() {
  late Directory tmp;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_ui_');
    AppLanguage.instance.setLang(AppLang.ar);
  });

  tearDown(() async {
    AppLanguage.instance.setLang(AppLang.ar);
    await tmp.delete(recursive: true);
  });

  testWidgets('الإقلاع يعرض ملخص الأموال والأقسام الأربعة', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final auth = AuthRepository(tmp.path);
    await auth.register(name: 'أحمد الإدريسي', phone: '0612345678', pin: '1234');

    await tester.pumpWidget(HesabatiApp(auth: auth));
    // لا pumpAndSettle — مؤشر التحميل لانهائي؛ نضخ دفعات محددة
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    // الترويسة واللوحة
    expect(find.text('Hesabati'), findsOneWidget);
    expect(find.text('إجمالي أرصدتك'), findsOneWidget);
    expect(find.text('ملخص اليوم'), findsOneWidget);
    expect(find.text('آخر العمليات'), findsOneWidget);
    // أقسام الشريط السفلي
    expect(find.text('المحل'), findsWidgets);
    expect(find.text('البيت'), findsWidgets);
    expect(find.text('البنك'), findsWidgets);
    expect(find.text('التقارير'), findsWidgets);
    // بطاقات الأرصدة
    expect(find.text('المدخرات'), findsWidgets);
    expect(find.text('TPE المنتظر'), findsOneWidget);
    // أزرار النسخ والإعدادات في الترويسة
    expect(find.byTooltip('نسخ احتياطي'), findsOneWidget);
    expect(find.byTooltip('الإعدادات'), findsOneWidget);

    await auth.close();
  });

  testWidgets('التبديل إلى الفرنسية يعرض الواجهة بالفرنسية', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final auth = AuthRepository(tmp.path);
    await auth.register(name: 'Ahmed', phone: '0698765432', pin: '1234');
    await auth.setLang('fr');
    AppLanguage.instance.setLang(AppLang.fr);

    await tester.pumpWidget(HesabatiApp(auth: auth));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('Hesabati'), findsOneWidget);
    expect(find.text('Total de vos soldes'), findsOneWidget);
    expect(find.text('Résumé du jour'), findsOneWidget);
    expect(find.text('Dernières opérations'), findsOneWidget);
    expect(find.text('Boutique'), findsWidgets);
    expect(find.text('Maison'), findsWidgets);
    expect(find.text('Banque'), findsWidgets);
    expect(find.text('Rapports'), findsWidgets);
    expect(find.byTooltip('Sauvegarde'), findsOneWidget);
    expect(find.byTooltip('Réglages'), findsOneWidget);

    await auth.close();
  });

  testWidgets('الشريط السفلي ينتقل بين الأقسام الأربعة ويعود إلى لوحة القيادة', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final auth = AuthRepository(tmp.path);
    await auth.register(name: 'فاطمة الزهراء', phone: '0611223344', pin: '1234');

    await tester.pumpWidget(HesabatiApp(auth: auth));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    Finder navText(String label) =>
        find.descendant(of: find.byType(HesabatiBottomBar), matching: find.text(label));

    // المحل → دفتر المحل
    await tester.tap(navText('المحل'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('المحل — الدفتر اليومي'), findsOneWidget);

    // البيت → صندوق البيت مع لوحة المدخرات
    await tester.tap(navText('البيت'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('البيت — صندوق البيت'), findsOneWidget);
    expect(find.text('المدخرات'), findsWidgets);

    // البنك → البنك مع لوحة TPE
    await tester.tap(navText('البنك'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('البنك'), findsWidgets);
    expect(find.text('المبالغ المنتظرة (TPE / محفظة)'), findsOneWidget);

    // التقارير → نظرة الفترة
    await tester.tap(navText('التقارير'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('التقارير'), findsWidgets);
    expect(find.text('السنة'), findsOneWidget);

    // زر الترويسة يعود إلى لوحة القيادة
    await tester.tap(find.byTooltip('ملخص أموالك').first);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('إجمالي أرصدتك'), findsOneWidget);

    await auth.close();
  });
}
