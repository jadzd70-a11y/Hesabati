import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:hesabati/core/theme.dart';
import 'package:hesabati/ui/shop/cash_counter_sheet.dart';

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
}
