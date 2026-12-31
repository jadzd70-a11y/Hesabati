import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/shop_repository.dart';

String isoDateForTest(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

void main() {
  late Directory tmp;
  late DatabaseService service;
  late ShopRepository shop;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_shop_calendar_');
    service = DatabaseService(p.join(tmp.path, 'test.db'));
    await service.database;
    shop = ShopRepository(service);
  });

  tearDown(() async {
    await service.close();
    await tmp.delete(recursive: true);
  });

  Future<int> rows(String table, {String? where, List<Object?>? args}) async {
    final db = await service.database;
    final r = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM $table${where == null ? '' : ' WHERE $where'}',
      args,
    );
    return (r.first['c'] as int?) ?? 0;
  }

  test('R69-1) تأخير تاريخ المحل يومين مرفوض، ويوم واحد فقط يُحفظ ويثبت', () async {
    final real = DateTime(2026, 1, 10); // سبت
    expect(await shop.dateOffsetDays(), 0);
    expect(await shop.operationalToday(realNow: real), DateTime(2026, 1, 10));

    await expectLater(shop.setDateOffsetDays(2), throwsA(isA<HesabatiException>()));
    await expectLater(shop.setDateOffsetDays(-1), throwsA(isA<HesabatiException>()));

    await shop.setDateOffsetDays(1);
    expect(await shop.dateOffsetDays(), 1);
    expect(await shop.operationalToday(realNow: real), DateTime(2026, 1, 9));

    // إعادة فتح القاعدة لا تُفقد الإعداد.
    final again = ShopRepository(service);
    expect(await again.dateOffsetDays(), 1);
  });

  test('R69-2) تسلسل الأيام التشغيلية متتابع بلا تكرار ولا تخطٍّ', () async {
    await shop.setDateOffsetDays(1);
    final realStart = DateTime(2026, 1, 10);
    final seen = <String>{};
    DateTime? previous;
    for (var i = 0; i < 10; i++) {
      final real = realStart.add(Duration(days: i));
      final op = await shop.operationalToday(realNow: real);
      expect(op, real.subtract(const Duration(days: 1)));
      if (previous != null) {
        expect(op.difference(previous).inDays, 1);
      }
      expect(seen.add(op.toIso8601String()), isTrue, reason: 'تاريخ مكرر');
      previous = op;
    }
    expect(seen.length, 10);
  });

  test('R69-3) الأحد عطلة تلقائية محسوبة بلا صف مالي', () async {
    const sunday = '2026-01-04';
    expect(DateTime.parse(sunday).weekday, DateTime.sunday);
    expect(await shop.isStopDay(sunday), isTrue);
    final info = await shop.stopDayInfo(sunday);
    expect(info, isNotNull);
    expect(info!.isWeekly, isTrue);
    expect(info.reason, kShopStopWeekly);
    expect(await rows('shop_stop_days'), 0);
    expect(await rows('shop_days', where: 'date = ?', args: const [sunday]), 0);
  });

  test('R69-4) الأسباب اليدوية الأربعة: عطلة/مرض/ظرف خاص/سبب آخر بتوضيح', () async {
    const monday = '2026-01-05';
    for (final reason in [kShopStopHoliday, kShopStopSick, kShopStopSpecial]) {
      await shop.markStopDay(date: monday, reason: reason);
      final info = await shop.stopDayInfo(monday);
      expect(info!.reason, reason);
      expect(info.note, isNull);
      expect(info.isWeekly, isFalse);
      await shop.clearStopDay(monday);
    }

    await expectLater(
      shop.markStopDay(date: monday, reason: kShopStopOther),
      throwsA(isA<HesabatiException>()),
    );
    await shop.markStopDay(
      date: monday,
      reason: kShopStopOther,
      note: 'صيانة الثلاجة',
    );
    final other = await shop.stopDayInfo(monday);
    expect(other!.reason, kShopStopOther);
    expect(other.note, 'صيانة الثلاجة');

    // لا يمكن جعل الأحد يدوياً (تلقائي أصلاً).
    await expectLater(
      shop.markStopDay(date: '2026-01-04', reason: kShopStopHoliday),
      throwsA(isA<HesabatiException>()),
    );
    // سبب غير معروف مرفوض.
    await expectLater(
      shop.markStopDay(date: '2026-01-06', reason: 'unknown'),
      throwsA(isA<HesabatiException>()),
    );
  });

  test('R69-5) لا حركة مالية في يوم التوقف: كل مسارات الكتابة مرفوضة', () async {
    const sunday = '2026-01-04';
    await expectLater(shop.saveDay(
      date: sunday,
      lacisToday: 100,
      worker: 0,
      dailyProfit: 0,
    ), throwsA(isA<HesabatiException>()));
    await expectLater(
        shop.addExpense(sunday, 20, 'كهرباء'), throwsA(isA<HesabatiException>()));
    await expectLater(
        shop.addGoods(sunday, 30, 'سلعة'), throwsA(isA<HesabatiException>()));
    await expectLater(shop.saveCashToday(date: sunday, cashToday: 50),
        throwsA(isA<HesabatiException>()));
    await expectLater(
        shop.addCashIncome(date: sunday, amount: 25),
        throwsA(isA<HesabatiException>()));
    await expectLater(shop.closeDay(date: sunday, lacisToday: 10),
        throwsA(isA<HesabatiException>()));
    await expectLater(
        shop.deferLacis(sunday), throwsA(isA<HesabatiException>()));

    expect(await rows('shop_days', where: 'date = ?', args: const [sunday]), 0);
    expect(await rows('shop_expenses', where: 'date = ?', args: const [sunday]), 0);
    expect(await rows('shop_goods', where: 'date = ?', args: const [sunday]), 0);
    expect(await rows('transfers', where: 'date = ?', args: const [sunday]), 0);
    expect(await rows('lacis_pending_days'), 0);
  });

  test('R69-6) لاكيس يوم التوقف ليس صفراً: يعود لآخر يوم عمل مسجَّل', () async {
    const friday = '2026-01-02';
    const saturday = '2026-01-03';
    const sunday = '2026-01-04';
    const monday = '2026-01-05';

    await shop.saveDay(
      date: friday,
      lacisToday: 500,
      worker: 0,
      dailyProfit: 0,
    );
    await shop.markStopDay(date: saturday, reason: kShopStopSick);

    expect(await shop.isStopDay(saturday), isTrue);
    expect(await shop.isStopDay(sunday), isTrue);

    final satView = await shop.getDay(saturday);
    expect(satView.exists, isFalse);
    expect(satView.lacisToday, 0); // غياب صف، وليس رصيداً مسجَّلاً
    expect(satView.prevLacis, 500);
    expect(satView.previousRecordedDate, friday);

    final mondayView = await shop.getDay(monday);
    expect(mondayView.prevLacis, 500);
    expect(mondayView.previousRecordedDate, friday);
    expect(await rows('shop_days', where: 'date IN (?, ?)', args: const [saturday, sunday]), 0);

    // الإغلاق المعلّق يتخطى التوقف ولا يقترح إغلاق السبت/الأحد.
    expect(await shop.pendingCloseDate(today: DateTime(2026, 1, 5)), friday);
  });

  test('R69-7) عطل متتالية (مرض + أحد + عطلة) لا تُنشئ صفوفاً ولا تُفقد لاكيس', () async {
    const friday = '2026-01-02';
    const saturday = '2026-01-03';
    const monday = '2026-01-05';
    const tuesday = '2026-01-06';

    await shop.saveDay(date: friday, lacisToday: 480, worker: 0, dailyProfit: 0);
    await shop.markStopDay(date: saturday, reason: kShopStopSick);
    await shop.markStopDay(date: monday, reason: kShopStopHoliday);

    for (final d in [saturday, '2026-01-04', monday]) {
      expect(await shop.isStopDay(d), isTrue);
      expect(await rows('shop_days', where: 'date = ?', args: [d]), 0);
    }
    expect(await rows('transfers'), 0);
    expect(await rows('shop_expenses'), 0);
    expect(await rows('shop_goods'), 0);

    final tue = await shop.getDay(tuesday);
    expect(tue.prevLacis, 480);
    expect(tue.previousRecordedDate, friday);
  });

  test('R69-8) التأجيل التشغيلي والأحد: يوم الأحد التشغيلي متوقف، والاثنين يعمل', () async {
    await shop.setDateOffsetDays(1);
    // الاثنين الحقيقي 2026-01-05 ⇒ الأحد التشغيلي 2026-01-04.
    final opSunday = await shop.operationalToday(realNow: DateTime(2026, 1, 5));
    expect(opSunday, DateTime(2026, 1, 4));
    expect(await shop.isStopDay('2026-01-04'), isTrue);
    await expectLater(
      shop.addExpense('2026-01-04', 15, 'أحد'),
      throwsA(isA<HesabatiException>()),
    );

    final opMonday = await shop.operationalToday(realNow: DateTime(2026, 1, 6));
    expect(opMonday, DateTime(2026, 1, 5));
    expect(await shop.isStopDay('2026-01-05'), isFalse);
    await shop.addExpense('2026-01-05', 15, 'اثنين');
    expect(await rows('shop_expenses', where: 'date = ?', args: const ['2026-01-05']), 1);
  });

  test('R69-9) لا تحويل ولا دخل جديد عند تحديد يوم توقف، والسجلات القديمة محفوظة', () async {
    const legacySunday = '2026-01-04';
    final db = await service.database;
    // محاكاة سجل تاريخي سابق على الأحد قبل تفعيل نظام التوقف.
    await db.insert('shop_days', <String, Object?>{
      'date': legacySunday,
      'lacis': 275.0,
      'worker': 0.0,
      'daily_profit': 0.0,
      'created_at': '2025-12-01T10:00:00.000',
      'updated_at': '2025-12-01T10:00:00.000',
    });
    await db.insert('shop_expenses', <String, Object?>{
      'date': legacySunday,
      'amount': 12.0,
      'note': 'قديم',
      'created_at': '2025-12-01T10:00:00.000',
    });

    expect(await shop.stopDayInfo(legacySunday).then((s) => s?.isWeekly), isTrue);
    final view = await shop.getDay(legacySunday);
    expect(view.exists, isTrue);
    expect(view.lacisToday, 275);
    expect(view.expensesTotal, 12);
    expect(await rows('shop_days', where: 'date = ?', args: const [legacySunday]), 1);
    expect(await rows('shop_expenses', where: 'date = ?', args: const [legacySunday]), 1);

    // لا يمكن تحويله/تعديله عبر مسارات الكتابة الجديدة.
    await expectLater(
      shop.saveDay(date: legacySunday, lacisToday: 300, worker: 0, dailyProfit: 0),
      throwsA(isA<HesabatiException>()),
    );
    await expectLater(
      shop.addExpense(legacySunday, 5, 'جديد'),
      throwsA(isA<HesabatiException>()),
    );
    expect((await shop.getDay(legacySunday)).lacisToday, 275);
  });

  test('R69-10) منع الخلط: لا يُحدد يوم توقف عليه تأجيل لاكيس أو حركة مالية', () async {
    const withExpense = '2026-01-06';
    await shop.addExpense(withExpense, 10, 'حركة');
    await expectLater(
      shop.markStopDay(date: withExpense, reason: kShopStopHoliday),
      throwsA(isA<HesabatiException>()),
    );

    const deferred = '2026-01-07';
    await shop.deferLacis(deferred);
    expect(await shop.isLacisDeferred(deferred), isTrue);
    await expectLater(
      shop.markStopDay(date: deferred, reason: kShopStopSpecial),
      throwsA(isA<HesabatiException>()),
    );

    // يوم التوقف لا يُؤجَّل حسابه، والعكس صحيح.
    const stop = '2026-01-08';
    await shop.markStopDay(date: stop, reason: kShopStopSpecial);
    await expectLater(shop.deferLacis(stop), throwsA(isA<HesabatiException>()));
    expect(await shop.isLacisDeferred(stop), isFalse);
  });

  test('R69-12) تأخير التاريخ منفصل عن تأجيل لاكيس: لا يغيّر السجلات ولا يسمح بتاريخ مستقبلي', () async {
    final realNow = DateTime.now();
    final real = DateTime(realNow.year, realNow.month, realNow.day);
    final realIso = isoDateForTest(real);
    var op = real.subtract(const Duration(days: 1));
    // لا نستخدم الأحد كيوم عمل كي لا يتداخل مع نظام التوقف.
    while (op.weekday == DateTime.sunday) {
      op = op.subtract(const Duration(days: 1));
    }
    final opIso = isoDateForTest(op);

    // سجل مالي قديم يجب ألا يتغيّر عند تفعيل التأخير.
    await shop.saveDay(date: opIso, lacisToday: 333, worker: 0, dailyProfit: 0);
    final before = await shop.getDay(opIso);

    await shop.setDateOffsetDays(1);
    expect(await shop.operationalToday(realNow: real), DateTime(op.year, op.month, op.day));

    final after = await shop.getDay(opIso);
    expect(after.exists, isTrue);
    expect(after.lacisToday, 333);
    expect(after.date, before.date);

    // تأجيل حساب لاكيس مسموح على اليوم التشغيلي، ومرفوض على التاريخ الحقيقي (مستقبلي تشغيلياً).
    await expectLater(shop.deferLacis(realIso), throwsA(isA<HesabatiException>()));
    await shop.deferLacis(opIso);
    expect(await shop.pendingLacisDate(), opIso);
    expect(await shop.isLacisDeferred(opIso), isTrue);

    // إلغاء التأجيل يعيد الحالة بلا أي أثر مالي إضافي.
    await shop.cancelLacisDeferral(opIso);
    expect(await shop.pendingLacisDate(), isNull);
    expect((await shop.getDay(opIso)).lacisToday, 333);
  });

  test('R69-11) إعداد التاريخ وأيام التوقف لا تمسّ صفحات أخرى ولا تنشئ صفوفاً', () async {
    final homeBefore = await rows('home_income');
    final bankBefore = await rows('home_expenses');
    await shop.setDateOffsetDays(1);
    await shop.markStopDay(date: '2026-01-05', reason: kShopStopHoliday);
    await shop.setDateOffsetDays(0);

    expect(await rows('home_income'), homeBefore);
    expect(await rows('home_expenses'), bankBefore);
    expect(await rows('shop_days'), 0);
    expect(await rows('transfers'), 0);
    expect(await rows('shop_stop_days'), 1);
    expect(await rows('shop_date_settings'), 1);
  });
}
