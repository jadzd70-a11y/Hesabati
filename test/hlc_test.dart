import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/hlc.dart';

void main() {
  test('الترميز يتزايد مع الزمن الفعلي ثم العدّاد', () {
    final a = Hlc(1000, 0, 'dev-a');
    final b = Hlc(1000, 1, 'dev-a');
    final c = Hlc(1001, 0, 'dev-a');

    expect(a.compareTo(b), lessThan(0));
    expect(b.compareTo(c), lessThan(0));
    // الترتيب المعجمي للنص مطابق للترتيب المنطقي (شرط الفرز في الخادم)
    expect(a.encode().compareTo(b.encode()), lessThan(0));
    expect(b.encode().compareTo(c.encode()), lessThan(0));
  });

  test('فكّ الترميز يعيد نفس القيمة', () {
    const original = Hlc(1765000000000, 42, 'dev-abc');
    final decoded = Hlc.decode(original.encode());
    expect(decoded, original);
    expect(decoded.encode(), original.encode());
  });

  test('الساعة لا ترجع للخلف: العدّاد يتقدم عند توقف الزمن الفعلي', () {
    final clock = HlcClock(deviceId: 'dev-a');
    final t = DateTime.utc(2026, 12, 6, 10, 0, 0);

    final first = clock.next(wallClock: t);
    final second = clock.next(wallClock: t);
    final third = clock.next(wallClock: t);

    expect(first.compareTo(second), lessThan(0));
    expect(second.compareTo(third), lessThan(0));
    expect(second.counter, first.counter + 1);
    expect(clock.clockSuspect, isFalse);
  });

  test('رجوع ساعة الجهاز يُرصد ولا يكسر التزايد', () {
    final clock = HlcClock(deviceId: 'dev-a');
    final later = DateTime.utc(2026, 12, 6, 12, 0, 0);
    final earlier = DateTime.utc(2026, 12, 6, 9, 0, 0);

    final a = clock.next(wallClock: later);
    final b = clock.next(wallClock: earlier); // ساعة رجعت ساعتين

    expect(b.compareTo(a), greaterThan(0), reason: 'التزايد مضمون رغم رجوع الساعة');
    expect(clock.clockSuspect, isTrue, reason: 'يجب رصد الشذوذ لا إخفاؤه');
  });

  test('استيعاب قيمة من جهاز آخر يجعل التالي أكبر منها', () {
    final clock = HlcClock(deviceId: 'dev-a');
    final remote = Hlc(DateTime.now().millisecondsSinceEpoch + 60000, 5, 'dev-b');

    final observed = clock.observe(remote);
    final next = clock.next();

    expect(observed.compareTo(remote), greaterThan(0));
    expect(next.compareTo(remote), greaterThan(0));
  });

  test('الفواصل داخل هوية الجهاز لا تُفسد الترميز', () {
    const value = Hlc(123, 7, 'dev:with:colons');
    expect(Hlc.decode(value.encode()), value);
  });
}
