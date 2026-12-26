import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/ui/widgets.dart';

void main() {
  setUpAll(() => AppLanguage.instance.setLang(AppLang.ar));

  testWidgets('الشريط السفلي يحوي أربعة أقسام فقط بلا تبويب خامس', (tester) async {
    int? tapped;

    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          bottomNavigationBar: HesabatiBottomBar(
            activeIndex: 0,
            onSelect: (i) => tapped = i,
          ),
        ),
      ),
    ));

    final labels = [S.navShop, S.navHome, S.navBank, S.navReports];
    for (final label in labels) {
      expect(find.text(label), findsOneWidget, reason: label);
    }

    // أربع أيقونات تنقّل فقط (لا تبويب خامس)
    expect(
      find.descendant(of: find.byType(HesabatiBottomBar), matching: find.byType(Icon)),
      findsNWidgets(4),
    );

    await tester.tap(find.text(S.navBank));
    expect(tapped, 2);
    await tester.tap(find.text(S.navReports));
    expect(tapped, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ترتيب التبويبات للماك: المحل، البيت، البنك، السلع، الترقيم، التقارير', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          bottomNavigationBar: HesabatiBottomBar(
            activeIndex: 0,
            onSelect: (_) {},
            ownerMode: true,
          ),
        ),
      ),
    ));

    final labels = <String>[
      S.navShop,
      S.navHome,
      S.navBank,
      S.navGoods,
      S.navPlates,
      S.navReports,
    ];
    final xs = <double>[];
    for (final label in labels) {
      expect(find.text(label), findsOneWidget, reason: label);
      xs.add(tester.getCenter(find.text(label)).dx);
    }
    // RTL: العنصر الأول في أقصى اليمين ثم يتناقص الإحداثي.
    for (var i = 1; i < xs.length; i++) {
      expect(xs[i], lessThan(xs[i - 1]), reason: '${labels[i]} بعد ${labels[i - 1]}');
    }
    // التقارير الأخيرة (أقصى اليسار).
    expect(xs.last, equals(xs.reduce((a, b) => a < b ? a : b)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('لوحة القيادة ليست تبويباً: activeIndex = -1 لا يُضيء أي تبويب', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      home: Scaffold(
        bottomNavigationBar: HesabatiBottomBar(activeIndex: -1, onSelect: (_) {}),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.byType(Icon), findsNWidgets(4));
  });

  testWidgets('الشريط السفلي يعمل في الاتجاهين RTL و LTR', (tester) async {
    for (final dir in [TextDirection.rtl, TextDirection.ltr]) {
      await tester.pumpWidget(MaterialApp(
        theme: buildHesabatiTheme(),
        home: Directionality(
          textDirection: dir,
          child: Scaffold(
            bottomNavigationBar: HesabatiBottomBar(activeIndex: 1, onSelect: (_) {}),
          ),
        ),
      ));
      expect(tester.takeException(), isNull, reason: '$dir');
    }
  });

  testWidgets('التبديل إلى الفرنسية يبقي أربعة تبويبات بلا Overflow', (tester) async {
    addTearDown(() => AppLanguage.instance.setLang(AppLang.ar));
    AppLanguage.instance.setLang(AppLang.fr);

    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      home: Scaffold(
        bottomNavigationBar: HesabatiBottomBar(activeIndex: 0, onSelect: (_) {}),
      ),
    ));

    expect(find.text('Boutique'), findsOneWidget);
    expect(find.text('Rapports'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
