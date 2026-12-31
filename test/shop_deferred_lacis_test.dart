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
  // تجنّب الأحد (يوم توقف تلقائي) مع الحفاظ على ترتيب الأيام.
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
    tmp = await Directory.systemTemp.createTemp('hesabati_shop_defer_');
    service = DatabaseService(p.join(tmp.path, 'test.db'));
    await service.database;
    shop = ShopRepository(service);
  });

  tearDown(() async {
    await service.close();
    await tmp.delete(recursive: true);
  });

  Future<int> rows(String table) async {
    final db = await service.database;
    final r = await db.rawQuery('SELECT COUNT(*) AS c FROM $table');
    return (r.first['c'] as int?) ?? 0;
  }

  test('R68-1) تأجيل حساب لاكيس: علامة فقط بتاريخ اليوم الأصلي وبلا أي سجل مالي',
      () async {
    final y = day(1);
    await shop.addExpense(y, 40, 'مصروف أمس');

    expect(await shop.isLacisDeferred(y), isFalse);
    await shop.deferLacis(y);

    expect(await shop.pendingLacisDate(), y);
    expect(await shop.isLacisDeferred(y), isTrue);
    expect((await shop.getDay(y)).exists, isFalse); // لا يوم عمل جديد
    expect((await shop.getDay(day(0))).exists, isFalse);
    expect(await rows('shop_expenses'), 1); // المصروف الأصلي فقط
    expect(await rows('transfers'), 0); // لا تحويل ولا دخل جديد
    expect(await rows('shop_days'), 0);
  });

  test('R68-2) تكرار التأجيل لا يغيّر التاريخ الأصلي ولا يُنشئ صفوفاً مكررة',
      () async {
    final y = day(1);
    await shop.deferLacis(y);
    final db = await service.database;
    final first = (await db.query('lacis_pending_days')).single;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await shop.deferLacis(y);
    final again = await db.query('lacis_pending_days');
    expect(again.length, 1);
    expect(again.single['date'], y);
    expect(again.single['created_at'], first['created_at']);
    expect(await shop.pendingLacisDate(), y);
  });

  test('R68-3) لا تأجيل ليوم مغلق ولا ليوم مستقبلي', () async {
    final y = day(2);
    await shop.addExpense(y, 10, 'مصروف');
    await shop.closeDay(
      date: y,
      lacisToday: 300,
      counts: <double, int>{50: 6},
    );
    expect(await shop.isLacisDeferred(y), isFalse);
    await expectLater(shop.deferLacis(y), throwsA(isA<HesabatiException>()));

    final tomorrow = DateTime(today.year, today.month, today.day)
        .add(const Duration(days: 1));
    await expectLater(
        shop.deferLacis(_iso(tomorrow)), throwsA(isA<HesabatiException>()));
    expect(await shop.pendingLacisDate(), isNull);
  });

  test('R68-4) إكمال الحساب صباح الغد: تاريخ أصلي واحد، حفظ مرة واحدة، لا تكرار',
      () async {
    final y = day(1);
    await shop.addExpense(y, 40, 'مصروف أمس');
    await shop.deferLacis(y);

    // صباح اليوم التالي: لا يُنشأ سجل بتاريخ اليوم.
    expect(await shop.pendingLacisDate(), y);
    expect((await shop.getDay(day(0))).exists, isFalse);

    await shop.closeDay(
      date: y,
      lacisToday: 802,
      counts: <double, int>{0.50: 2, 1: 3, 2: 4, 5: 2, 10: 2, 20: 3, 50: 14},
    );

    final v = await shop.getDay(y);
    expect(v.exists, isTrue);
    expect(v.isClosed, isTrue);
    expect(v.lacisToday, 802);
    expect(v.cashCountTotal, 802); // مجموع الآلة = لاكيس المحفوظ
    expect(await shop.pendingLacisDate(), isNull);
    expect(await shop.isLacisDeferred(y), isFalse);
    expect(await rows('lacis_pending_days'), 0);
    expect(await rows('shop_days'), 1);
    expect((await shop.getDay(day(0))).exists, isFalse);

    // الحفظ مرة واحدة فقط: الإغلاق الثاني يُرفض ولا يكرر أي صف.
    final daysBefore = await rows('shop_days');
    final expensesBefore = await rows('shop_expenses');
    final transfersBefore = await rows('transfers');
    await expectLater(
      shop.closeDay(
        date: y,
        lacisToday: 999,
        counts: <double, int>{50: 20},
      ),
      throwsA(isA<HesabatiException>()),
    );
    expect(await rows('shop_days'), daysBefore);
    expect(await rows('shop_expenses'), expensesBefore);
    expect(await rows('transfers'), transfersBefore);
    expect((await shop.getDay(y)).lacisToday, 802);
  });

  test('R68-5) اختلاف مجموع الآلة عن لاكيس يُرفض ولا يُغلق اليوم', () async {
    final y = day(1);
    await shop.addExpense(y, 25, 'مصروف');
    await shop.deferLacis(y);

    await expectLater(
      shop.closeDay(
        date: y,
        lacisToday: 700,
        counts: <double, int>{50: 3}, // 150 ≠ 700
      ),
      throwsA(isA<HesabatiException>()),
    );
    expect((await shop.getDay(y)).isClosed, isFalse);
    expect(await shop.pendingLacisDate(), y); // العلامة باقية للإكمال لاحقاً
    expect(await rows('shop_days'), 0);
  });

  test('R68-6) مجموع الفئات السبع دقيق (بما فيها 0.50) وهو المسجَّل في لاكيس',
      () async {
    final counts = <double, int>{0.50: 3, 1: 2, 2: 4, 5: 1, 10: 2, 20: 1, 50: 1};
    var total = 0.0;
    for (final e in counts.entries) {
      total += e.key * e.value;
    }
    expect(total, closeTo(106.5, 1e-9));

    final y = day(1);
    await shop.addExpense(y, 6.5, 'مصروف');
    await shop.deferLacis(y);
    await shop.closeDay(
      date: y,
      lacisToday: total,
      counts: counts,
    );
    final v = await shop.getDay(y);
    expect(v.lacisToday, total);
    expect(v.cashCountTotal, total);
    expect(v.cashCounts, counts);
  });

  test('R68-7) إلغاء التأجيل لا يمسّ أي مبلغ', () async {
    final y = day(1);
    await shop.addExpense(y, 12, 'مصروف');
    await shop.deferLacis(y);
    await shop.cancelLacisDeferral(y);
    expect(await shop.pendingLacisDate(), isNull);
    expect(await rows('shop_expenses'), 1);
    expect(await rows('shop_days'), 0);
  });
}
