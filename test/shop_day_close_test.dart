import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/shop_repository.dart';

String _iso(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

void main() {
  late Directory tmp;
  late DatabaseService service;
  late ShopRepository shop;

  final today = DateTime.now();
  // الأحد يوم توقف تلقائي: تُستخدم أقرب أيام عمل في الاختبارات كي تبقى ثابتة.
  String day(int back) {
    var d = DateTime(today.year, today.month, today.day)
        .subtract(Duration(days: back));
    while (d.weekday == DateTime.sunday) {
      d = d.subtract(const Duration(days: 1));
    }
    return _iso(d);
  }

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_shop_close_');
    service = DatabaseService(p.join(tmp.path, 'test.db'));
    await service.database;
    shop = ShopRepository(service);
  });

  tearDown(() async {
    await service.close();
    await tmp.delete(recursive: true);
  });

  test('1) آلة العدّ: مجموع الفئات السبع صحيح وJSON يُقرأ ويكتب', () {
    final counts = <double, int>{0.50: 2, 1: 3, 2: 4, 5: 1, 10: 2, 20: 1, 50: 1};
    var total = 0.0;
    for (final e in counts.entries) {
      total += e.key * e.value;
    }
    expect(total, 107.0);

    final raw = encodeCashCounts(counts);
    final decoded = decodeCashCounts(raw);
    expect(decoded, counts);
    expect(decodeCashCounts('not-json'), isEmpty);
    expect(decodeCashCounts(null), isEmpty);
    expect(decodeCashCounts('{"999": 4}'), isEmpty); // فئة غير معتمدة تُتجاهل
  });

  test('2) إغلاق يوم أمس صباح اليوم: يُحفظ بتاريخ أمس ولا يُنشأ سجل لليوم', () async {
    final y = day(1);
    await shop.addExpense(y, 40, 'مصروف أمس');
    expect(await shop.pendingCloseDate(), y);

    await shop.closeDay(
      date: y,
      lacisToday: 150,
      counts: <double, int>{50: 3},
    );

    final yView = await shop.getDay(y);
    expect(yView.exists, isTrue);
    expect(yView.lacisToday, 150);
    expect(yView.isClosed, isTrue);
    expect(yView.cashCountTotal, 150);

    final tView = await shop.getDay(day(0));
    expect(tView.exists, isFalse); // لا سجل بتاريخ اليوم
    expect(tView.prevLacis, 150); // لاكيس البارح = آخر يوم عمل مسجَّل
    expect(tView.previousRecordedDate, y);

    expect(await shop.pendingCloseDate(), isNull);

    final db = await service.database;
    final rows = await db.query('shop_days', where: 'date = ?', whereArgs: <Object?>[day(0)]);
    expect(rows, isEmpty);
  });

  test('3) منع إغلاق نفس اليوم مرتين', () async {
    final y = day(1);
    await shop.addExpense(y, 10, null);
    await shop.closeDay(date: y, lacisToday: 20);
    expect(
      () => shop.closeDay(date: y, lacisToday: 30),
      throwsA(predicate((e) => e.toString().contains('مسبقاً'))),
    );
    final view = await shop.getDay(y);
    expect(view.lacisToday, 20); // القيمة لم تتغيّر
  });

  test('4) الكاش اليوم يبقى كما هو عند الإغلاق ولا يُخصم من لاكيس', () async {
    final y = day(1);
    await shop.saveCashToday(date: y, cashToday: 200);
    await shop.closeDay(
      date: y,
      lacisToday: 802,
      counts: <double, int>{50: 10, 20: 5, 10: 5, 5: 10, 1: 100, 0.5: 4},
    );
    final view = await shop.getDay(y);
    expect(view.lacisToday, 802);
    expect(view.dailyProfit, 200);
    expect(view.cashCountTotal, 802);

    final db = await service.database;
    final transfers = await db.query('transfers', where: "kind = 'shop_to_home' AND date = ?", whereArgs: <Object?>[y]);
    expect(transfers.length, 1);
    expect((transfers.first['amount'] as num).toDouble(), 200);
  });

  test('5) عدة أيام دون تسجيل: الإغلاق يعود لآخر يوم عمل فعلي ويحفظ تاريخه', () async {
    final old = day(6);
    await shop.addExpense(old, 25, 'يوم عمل قديم');
    expect(await shop.pendingCloseDate(), old);

    await shop.closeDay(date: old, lacisToday: 90);
    var view = await shop.getDay(old);
    expect(view.exists, isTrue);
    expect(view.lacisToday, 90);
    expect(view.isClosed, isTrue);

    for (var i = 5; i >= 1; i--) {
      final v = await shop.getDay(day(i));
      expect(v.exists, isFalse, reason: 'لا يجب إنشاء سجل في يوم عطلة ${day(i)}');
    }
    view = await shop.getDay(day(0));
    expect(view.prevLacis, 90);
    expect(view.previousRecordedDate, old);
  });

  test('6) تعديل لاكيس بعد الإغلاق لا يُلغي الإغلاق ولا يمس التواريخ', () async {
    final y = day(1);
    await shop.addExpense(y, 5, null);
    await shop.closeDay(date: y, lacisToday: 100, counts: <double, int>{50: 2});
    await shop.saveDay(date: y, lacisToday: 120, worker: 10, dailyProfit: 0);
    final view = await shop.getDay(y);
    expect(view.lacisToday, 120);
    expect(view.isClosed, isTrue);
    expect(view.cashCountTotal, 100); // تفاصيل العدّ الأصلية محفوظة
  });

  test('7) ترتيب الأيام: لا إغلاق ليوم أقدم بعد إغلاق يوم أحدث', () async {
    final newer = day(1);
    final older = day(3);
    await shop.addExpense(newer, 10, null);
    await shop.addExpense(older, 10, null);
    await shop.closeDay(date: newer, lacisToday: 50);
    expect(
      () => shop.closeDay(date: older, lacisToday: 60),
      throwsA(predicate((e) => e.toString().contains('أقدم'))),
    );
    expect((await shop.getDay(older)).isClosed, isFalse);
  });

  test('8) الإغلاق لا يتكرر في سجل التحويل ولا يُضاف دخل جديد', () async {
    final y = day(1);
    // يوم بلا أي حركة ولا مبلغ: الإغلاق مرفوض ولا يُنشأ سجل
    expect(
      () => shop.closeDay(date: day(2), lacisToday: 0),
      throwsA(predicate((e) => e.toString().contains('لا يوجد'))),
    );
    await shop.saveCashToday(date: y, cashToday: 80);
    await shop.closeDay(date: y, lacisToday: 300, counts: <double, int>{50: 6});
    final db = await service.database;
    final transfers = await db.query('transfers', where: "kind = 'shop_to_home'");
    expect(transfers.length, 1);
    expect((transfers.first['amount'] as num).toDouble(), 80);
  });
}
