import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/formatters.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/ui/design/adaptive.dart';
import 'package:hesabati/ui/design/tokens.dart';

/// نسبة التباين وفق WCAG 2.1
double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  setUpAll(() => AppLanguage.instance.setLang(AppLang.ar));

  group('رموز التصميم 2027', () {
    test('سلّم المسافات والأنصاف ثابت ومحدود', () {
      expect(HC.s4, 4);
      expect(HC.s16, 16);
      expect(HC.rField, 14);
      expect(HC.rCard, 20);
      expect(HC.rHero, 22);
      expect(HC.rSheet, 24);
      expect(HC.tapMin, 48);
    });

    test('تدرّجات الهوية تبقى الزمردية', () {
      expect(HC.brand.colors.first, const Color(0xFF085A43));
      expect(HC.brand.colors.last, const Color(0xFF04392B));
    });
  });

  group('تباين AA (4.5:1) للنصوص الأساسية', () {
    test('الوضع الفاتح', () {
      final pairs = <(String, Color, Color)>[
        ('نص على عاجي', kEmeraldDark, kIvory),
        ('مكتوم على أبيض', kMuted, kWhite),
        ('أبيض على زمردي', kWhite, kEmerald),
        ('زمردي داكن على ذهبي', kEmeraldDark, kGold),
        ('خطأ على أبيض', kBad, kWhite),
      ];
      for (final (name, fg, bg) in pairs) {
        expect(_contrast(fg, bg), greaterThanOrEqualTo(4.5), reason: name);
      }
    });

    test('الوضع الداكن', () {
      final pairs = <(String, Color, Color)>[
        ('نص على خلفية ليلية', kNightText, kNightBg),
        ('نص على سطح', kNightText, kNightSurface),
        ('مكتوم على سطح', kNightMuted, kNightSurface),
        ('ذهبي على سطح', kNightGold, kNightSurface),
      ];
      for (final (name, fg, bg) in pairs) {
        expect(_contrast(fg, bg), greaterThanOrEqualTo(4.5), reason: name);
      }
    });
  });

  group('nightOf يقرأ الثيم النشط فعلاً', () {
    testWidgets('فاتح ⇒ false، داكن ⇒ true', (tester) async {
      bool? lightValue;
      bool? darkValue;

      await tester.pumpWidget(MaterialApp(
        theme: buildHesabatiTheme(),
        home: Builder(builder: (c) {
          lightValue = nightOf(c);
          return const SizedBox.shrink();
        }),
      ));

      await tester.pumpWidget(MaterialApp(
        theme: buildHesabatiTheme(),
        darkTheme: buildHesabatiDarkTheme(),
        themeMode: ThemeMode.dark,
        home: Builder(builder: (c) {
          darkValue = nightOf(c);
          return const SizedBox.shrink();
        }),
      ));
      // MaterialApp ينتقل بين الثيمين عبر AnimatedTheme — ننتظر انتهاء الانتقال
      await tester.pump(const Duration(milliseconds: 400));

      expect(lightValue, isFalse);
      expect(darkValue, isTrue);
    });

    testWidgets('ألوان الأسطح تتبدّل مع الوضع', (tester) async {
      late Color lightBg, lightSurface, lightText;
      late Color darkBg, darkSurface, darkText;

      await tester.pumpWidget(MaterialApp(
        theme: buildHesabatiTheme(),
        home: Builder(builder: (c) {
          lightBg = appBg(c);
          lightSurface = appSurface(c);
          lightText = appText(c);
          return const SizedBox.shrink();
        }),
      ));

      await tester.pumpWidget(MaterialApp(
        theme: buildHesabatiTheme(),
        darkTheme: buildHesabatiDarkTheme(),
        themeMode: ThemeMode.dark,
        home: Builder(builder: (c) {
          darkBg = appBg(c);
          darkSurface = appSurface(c);
          darkText = appText(c);
          return const SizedBox.shrink();
        }),
      ));
      // MaterialApp ينتقل بين الثيمين عبر AnimatedTheme — ننتظر انتهاء الانتقال
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump(const Duration(milliseconds: 200));

      expect(lightBg, kIvory);
      expect(lightSurface, kWhite);
      expect(lightText, kEmeraldDark);
      expect(darkBg, kNightBg);
      expect(darkSurface, kNightSurface);
      expect(darkText, kNightText);
    });
  });

  group('الأرقام والتنسيق النقدي', () {
    test('تنسيق «2 000.00 DH» بأرقام لاتينية فقط', () {
      final s = fmtMoney(2000);
      expect(RegExp(r'[٠-٩]').hasMatch(s), isFalse, reason: 'لا أرقام هندية');
      expect(s.endsWith('DH'), isTrue);
      expect(s.replaceAll(RegExp(r'[^0-9]'), ''), '200000');
    });

    test('التنسيق لا يتغيّر بين العربية والفرنسية في الجزء الرقمي', () {
      final ar = fmtMoney(1234.5).replaceAll(RegExp(r'[^0-9]'), '');
      AppLanguage.instance.setLang(AppLang.fr);
      final fr = fmtMoney(1234.5).replaceAll(RegExp(r'[^0-9]'), '');
      AppLanguage.instance.setLang(AppLang.ar);
      expect(ar, fr);
      expect(ar, '123450');
    });
  });
}
