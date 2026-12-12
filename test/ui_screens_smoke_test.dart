import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/ui/design/tokens.dart';
import 'package:hesabati/ui/widgets.dart';

/// فحص أحجام الشاشات على مكوّنات التصميم المشتركة (التي تُبنى منها كل الشاشات)
/// عند 320/360/411dp وفي الوضعين الفاتح والداكن، مع التأكد من غياب أي Overflow.
/// الشاشات الحقيقية مغطّاة بـ shop_screen_test.dart + صور CI الحقيقية (screenshots/ui-2027).
void main() {
  setUpAll(() => AppLanguage.instance.setLang(AppLang.ar));

  const widths = <double>[320, 360, 411];

  Widget harness(Widget child) => MaterialApp(
        theme: buildHesabatiTheme(),
        builder: (context, c) => Directionality(
          textDirection: TextDirection.rtl,
          child: c ?? const SizedBox.shrink(),
        ),
        home: Scaffold(body: SafeArea(child: child)),
      );

  Widget kitchenSink(BuildContext c) => SingleChildScrollView(
        padding: HC.pagePadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            UnifiedPageHeader(
              title: 'المحل',
              subtitle: 'دفتر المحل · 06 دجنبر 2026',
              onSettings: () {},
              onLeading: () {},
            ),
            const SizedBox(height: HC.s12),
            HeroBalanceCard(
              label: 'إجمالي أرصدة الصندوق',
              amount: 12450,
              icon: Icons.account_balance_wallet_rounded,
              subtitle: 'محدّث الآن',
              onTap: () {},
            ),
            const SizedBox(height: HC.s12),
            Row(
              children: [
                Expanded(
                  child: UnifiedMetricCard(
                    title: 'المحل',
                    amount: 4200,
                    icon: Icons.storefront_rounded,
                    onTap: () {},
                  ),
                ),
                const SizedBox(width: HC.s12),
                Expanded(
                  child: UnifiedMetricCard(
                    title: 'البنك',
                    amount: 6400,
                    icon: Icons.account_balance_rounded,
                    onTap: () {},
                  ),
                ),
              ],
            ),
            const SizedBox(height: HC.s12),
            PremiumCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SectionHeader(
                    icon: Icons.receipt_long_rounded,
                    title: 'سجل العمليات',
                    trailing: const Icon(Icons.chevron_left, size: 18),
                  ),
                  const SizedBox(height: HC.s12),
                  for (var i = 0; i < 3; i++) ...[
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'بيع سلع — عملية طويلة نسبياً لاختبار القص عند العرض الصغير $i',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, color: appText(c)),
                          ),
                        ),
                        const SizedBox(width: HC.s8),
                        Text('1 200.00 DH', style: TextStyle(fontSize: 13, color: appText(c))),
                      ],
                    ),
                    if (i < 2) const Divider(height: HC.s20),
                  ],
                ],
              ),
            ),
            const SizedBox(height: HC.s12),
            const PrimaryButton(label: 'إضافة عملية', icon: Icons.add_rounded),
            const SizedBox(height: HC.s12),
            const SecondaryButton(label: 'تعديل', icon: Icons.edit_rounded),
          ],
        ),
      );

  for (final width in widths) {
    testWidgets('المكوّنات المشتركة بلا Overflow عند ${width.toInt()}dp (فاتح)',
        (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(harness(Builder(builder: (c) {
        return kitchenSink(c);
      })));
      await tester.pump(const Duration(milliseconds: 250));

      expect(tester.takeException(), isNull, reason: 'فاتح ${width.toInt()}dp');
    });

    testWidgets('المكوّنات المشتركة بلا Overflow عند ${width.toInt()}dp (داكن)',
        (tester) async {
      await tester.binding.setSurfaceSize(Size(width, 780));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(MaterialApp(
        theme: buildHesabatiTheme(),
        darkTheme: buildHesabatiDarkTheme(),
        themeMode: ThemeMode.dark,
        builder: (context, c) => Directionality(
          textDirection: TextDirection.rtl,
          child: c ?? const SizedBox.shrink(),
        ),
        home: Scaffold(body: SafeArea(child: Builder(builder: (c) {
          return kitchenSink(c);
        }))),
      ));
      await tester.pump(const Duration(milliseconds: 250));

      expect(tester.takeException(), isNull, reason: 'داكن ${width.toInt()}dp');
    });
  }

  testWidgets('الشريط السفلي بلا Overflow عند 320dp', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      home: Scaffold(
        bottomNavigationBar: HesabatiBottomBar(activeIndex: 0, onSelect: (_) {}),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull);
  });
}
