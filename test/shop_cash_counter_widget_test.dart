import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:hesabati/core/theme.dart';
import 'package:hesabati/ui/shop/cash_counter_sheet.dart';

Future<void> _open(WidgetTester tester, void Function(CashCountResult?) onResult) async {
  await tester.binding.setSurfaceSize(const Size(430, 950));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    theme: buildHesabatiTheme(),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => Center(
          child: ElevatedButton(
            onPressed: () async {
              onResult(await showCashCounterSheet(
                ctx,
                dateLabel: 'الاثنين 05 أكتوبر 2026',
                initialLacis: 0,
                closing: true,
              ));
            },
            child: const Text('فتح'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('فتح'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('آلة حساب النقود: جمع الفئات، اعتماد المجموع، والحفظ', (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    CashCountResult? result;
    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      home: Scaffold(
        body: Builder(
          builder: (ctx) => Center(
            child: ElevatedButton(
              onPressed: () async {
                result = await showCashCounterSheet(
                  ctx,
                  dateLabel: 'الاثنين 05 أكتوبر 2026',
                  initialLacis: 0,
                  closing: true,
                );
              },
              child: const Text('فتح'),
            ),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('فتح'));
    await tester.pumpAndSettle();

    expect(find.text('إغلاق يوم العمل — عدّ النقود'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('cash_count_50')), '2');
    await tester.enterText(find.byKey(const Key('cash_count_10')), '3');
    await tester.pump();

    expect(find.text('130.00 DH'), findsWidgets);

    await tester.tap(find.byKey(const Key('cash_count_adopt')));
    await tester.pumpAndSettle();

    final lacisField = find.descendant(
      of: find.byKey(const Key('cash_lacis_field')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(lacisField.first).controller.text, '130');

    await tester.tap(find.byKey(const Key('cash_counter_save')));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.total, 130);
    expect(result!.lacis, 130);
    expect(result!.counts[50], 2);
    expect(result!.counts[10], 3);
    expect(result!.counts.containsKey(20), isFalse);
  });

  testWidgets('R68: زر تصفير الآلة يمسح الأعداد ولاكيس', (tester) async {
    CashCountResult? result;
    await _open(tester, (r) => result = r);

    await tester.enterText(find.byKey(const Key('cash_count_50')), '2');
    await tester.enterText(find.byKey(const Key('cash_count_0.50')), '4');
    await tester.pump();
    await tester.tap(find.byKey(const Key('cash_count_adopt')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('cash_count_reset')));
    await tester.pumpAndSettle();

    expect(find.text('100.00 DH'), findsNothing);
    final lacisField = find.descendant(
      of: find.byKey(const Key('cash_lacis_field')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(lacisField.first).controller.text, isEmpty);

    await tester.tap(find.byKey(const Key('cash_counter_save')));
    await tester.pumpAndSettle();
    expect(result, isNotNull);
    expect(result!.total, 0);
    expect(result!.counts, isEmpty);
  });

  testWidgets('R68: لا حفظ إذا اختلف المجموع عن لاكيس', (tester) async {
    CashCountResult? result;
    await _open(tester, (r) => result = r);

    await tester.enterText(find.byKey(const Key('cash_count_50')), '2');
    await tester.pump();
    await tester.tap(find.byKey(const Key('cash_count_adopt')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('cash_lacis_field')), '90');
    await tester.pump();
    await tester.tap(find.byKey(const Key('cash_counter_save')));
    await tester.pumpAndSettle();

    expect(result, isNull);
    expect(find.textContaining('لا يطابق لاكيس'), findsOneWidget);
    expect(find.text('إغلاق يوم العمل — عدّ النقود'), findsOneWidget);
  });
}
