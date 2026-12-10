import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/money.dart';

/// اختبارات تصنيف المبالغ: تفصل بين ما يمكن تمثيله بالسنتيمات بدقة
/// وما يجب نقله كما هو، وترفض NaN/Infinity قبل أي معالجة.
void main() {
  group('تصنيف المبالغ المخزَّنة', () {
    test('0.29 نظيف والسنتيمات 29', () {
      expect(Money.classify(0.29), MoneyKind.cents);
      expect(Money.exactCents(0.29), 29);
    });

    test('1.005 قديم (legacy) ولا يُقرَّب أبداً', () {
      expect(Money.classify(1.005), MoneyKind.legacy);
      expect(Money.exactCents(1.005), isNull);
    });

    test('0.125 قديم رغم أنه ممثَّل بدقة — لأنه ليس من مضاعفات 0.01', () {
      expect(Money.classify(0.125), MoneyKind.legacy);
      expect(Money.exactCents(0.125), isNull);
    });

    test('القيم السالبة موجودة فعلاً في البيانات وتُصنَّف بالمثل', () {
      expect(Money.classify(-0.29), MoneyKind.cents);
      expect(Money.exactCents(-0.29), -29);
      expect(Money.classify(-1.005), MoneyKind.legacy);
    });

    test('الصفر وناقص الصفر كلاهما نظيف بسنتيمات صفر', () {
      expect(Money.classify(0.0), MoneyKind.cents);
      expect(Money.exactCents(0.0), 0);
      expect(Money.classify(-0.0), MoneyKind.cents);
      expect(Money.exactCents(-0.0), 0);
    });

    test('حدّ النطاق مسموح، وما بعده يُرفض', () {
      expect(Money.classify(kMaxMoneyMagnitude), MoneyKind.cents);
      expect(Money.classify(kMaxMoneyMagnitude * 1.5), MoneyKind.invalid);
      expect(Money.classify(9e13), MoneyKind.invalid);
    });

    test('NaN وInfinity تُرفض ولا تصل إلى round()', () {
      expect(Money.classify(double.nan), MoneyKind.invalid);
      expect(Money.classify(double.infinity), MoneyKind.invalid);
      expect(Money.classify(double.negativeInfinity), MoneyKind.invalid);
      expect(Money.isUsable(double.nan), isFalse);
      expect(Money.isUsable(double.infinity), isFalse);
    });

    test('العتاد العكسي: كل سنتيم من 0 إلى 2000 يعود لنفسه', () {
      for (var cents = 0; cents <= 2000; cents++) {
        final value = Money.fromCents(cents);
        expect(Money.classify(value), MoneyKind.cents, reason: 'cents=$cents');
        expect(Money.exactCents(value), cents, reason: 'cents=$cents');
      }
    });

    test('fromCents يعطي نفس الـdouble القانوني للنص العشري', () {
      expect(Money.fromCents(29), 0.29);
      expect(Money.fromCents(150), 1.5);
      expect(Money.fromCents(-7), -0.07);
    });
  });

  group('تحليل نص المبلغ (للحمولات الواردة فقط)', () {
    test('يقبل الفاصلة العربية والفواصل النقطية والمسافات', () {
      expect(Money.parse('1 234,56'), 1234.56);
      expect(Money.parse('1234.56'), 1234.56);
      expect(Money.parse('+12.5'), 12.5);
      expect(Money.parse('-7'), -7.0);
      expect(Money.parse('1 000 000'), 1000000.0);
    });

    test('يرفض الأسّ والرموز والنصوص الفارغة', () {
      expect(Money.parse('1e5'), isNull);
      expect(Money.parse('1e400'), isNull);
      expect(Money.parse('abc'), isNull);
      expect(Money.parse(''), isNull);
      expect(Money.parse('   '), isNull);
      expect(Money.parse('1.2.3'), isNull);
      expect(Money.parse('12,'), isNull);
      expect(Money.parse('12.5.0'), isNull);
    });

    test('يرفض ما يتجاوز النطاق الآمن', () {
      expect(Money.parse('999999999999999'), isNull);
    });
  });
}
