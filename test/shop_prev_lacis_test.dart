import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R52 — قاعدة «مجموع لاكيس البارح» = لاكيس **آخر يوم عمل مسجَّل**، لا اليوم−1.
///
/// الأسبوع المرجعي (٢٠٢٦):
///   الجمعة 12-18 · السبت 12-19 · الأحد 12-20 (عطلة) · الاثنين 12-21 · الثلاثاء 12-22
///
/// القواعد المثبتة هنا:
/// - الأحد المغلقة **لا تُنشأ** لها سجل ولا تُحسب كيوم برصيد 0.00.
/// - صباح الاثنين ⇒ لاكيس السبت (آخر مسجَّل)، والثلاثاء ⇒ لاكيس الاثنين.
/// - عدة أيام عطلة ⇒ الرجوع إلى آخر يوم مسجَّل فعلاً.
/// - لا تغيير في أي حساب تاريخي، والمزامنة والاسترجاع يعطيان النتيجة نفسها.
class _MemoryTransport implements SyncTransport {
  bool online = true;
  final Map<String, List<Map<String, Object?>>> store =
      <String, List<Map<String, Object?>>>{};

  @override
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  }) async {
    if (!online) throw StateError('offline');
    final box = store.putIfAbsent(userId, () => <Map<String, Object?>>[]);
    for (final op in ops) {
      if (!box.any((e) => e['op_id'] == op['op_id'])) box.add(op);
    }
    return ops.map((e) => e['op_id']! as String).toSet();
  }

  @override
  Future<PullResult> pull({required String userId, String? sinceHlc}) async {
    if (!online) throw StateError('offline');
    return PullResult(rows: List<Map<String, Object?>>.from(store[userId] ?? const []));
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;
  late ShopRepository shop;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_prevlacis_');
    service = DatabaseService(p.join(dir.path, 'shop.db'));
    await service.database;
    shop = ShopRepository(service);
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<int> dayRows() async {
    final db = await service.database;
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM shop_days');
    return (rows.first['c'] as num).toInt();
  }

  test('1) السبت صباحاً: يظهر لاكيس الجمعة (آخر يوم مسجَّل)', () async {
    await shop.saveDay(date: '2026-12-18', lacisToday: 500, worker: 0, dailyProfit: 0);
    final sat = await shop.getDay('2026-12-19');
    expect(sat.prevLacis, 500);
    expect(sat.previousRecordedDate, '2026-12-18');
    expect(await shop.prevLacisBefore('2026-12-19'), 500);
    expect(await shop.lastRecordedDayBefore('2026-12-19'), '2026-12-18');
  });

  test('2) الأحد عطلة: لا سجل جديد، لا رصيد 0.00، ولاكيس السبت يبقى', () async {
    await shop.saveDay(date: '2026-12-18', lacisToday: 500, worker: 0, dailyProfit: 0);
    await shop.saveDay(date: '2026-12-19', lacisToday: 480, worker: 0, dailyProfit: 0);
    final before = await dayRows();

    final sun = await shop.getDay('2026-12-20');
    expect(sun.exists, isFalse);
    expect(sun.isClosedDay, isTrue);
    expect(sun.lacisToday, 0); // لا يُعرض كرصيد حقيقي
    expect(sun.prevLacis, 480, reason: 'لاكيس آخر يوم عمل مسجَّل (السبت)');
    expect(sun.previousRecordedDate, '2026-12-19');

    expect(await dayRows(), before, reason: 'فتح يوم العطلة لا يُنشئ صفاً');
  });

  test('3) الاثنين صباحاً: يظهر لاكيس السبت (الأحد عطلة بلا سجل)', () async {
    await shop.saveDay(date: '2026-12-18', lacisToday: 500, worker: 0, dailyProfit: 0);
    await shop.saveDay(date: '2026-12-19', lacisToday: 480, worker: 0, dailyProfit: 0);

    final mon = await shop.getDay('2026-12-21');
    expect(mon.exists, isFalse);
    expect(mon.prevLacis, 480);
    expect(mon.previousRecordedDate, '2026-12-19');

    // الثلاثاء: لاكيس الاثنين بعد تسجيله
    await shop.saveDay(date: '2026-12-21', lacisToday: 620, worker: 0, dailyProfit: 0);
    final tue = await shop.getDay('2026-12-22');
    expect(tue.prevLacis, 620);
    expect(tue.previousRecordedDate, '2026-12-21');
  });

  test('4) عدة أيام عطلة: يرجع إلى أبعد يوم عمل مسجَّل', () async {
    await shop.saveDay(date: '2026-12-16', lacisToday: 300, worker: 0, dailyProfit: 0);
    // 12-17 و12-18 عطل بلا سجل
    final sat = await shop.getDay('2026-12-19');
    expect(sat.prevLacis, 300);
    expect(sat.previousRecordedDate, '2026-12-16');
  });

  test('5) لا يُنشأ سجل مالي ليوم عطلة (كل القيم صفر بلا حركة)', () async {
    await shop.saveDay(date: '2026-12-18', lacisToday: 500, worker: 0, dailyProfit: 0);
    final before = await dayRows();

    await expectLater(
      shop.saveDay(date: '2026-12-20', lacisToday: 0, worker: 0, dailyProfit: 0),
      throwsA(isA<HesabatiException>()),
    );
    await expectLater(
      shop.saveCashToday(date: '2026-12-20', cashToday: 0),
      throwsA(isA<HesabatiException>()),
    );
    expect(await dayRows(), before, reason: 'لا صف جديد ليوم العطلة');

    // لكن لو سُجّل مصروف حقيقي في ذلك اليوم، فالتسجيل مسموح (ليس عطلة)
    final db = await service.database;
    await db.insert('shop_expenses', <String, Object?>{
      'date': '2026-12-20',
      'amount': 25.0,
      'note': 'صيانة',
      'created_at': '2026-12-20T10:00:00Z',
    });
    await shop.saveDay(date: '2026-12-20', lacisToday: 0, worker: 0, dailyProfit: 0);
    expect(await dayRows(), before + 1);
  });

  test('6) لا تغيير تاريخي: تسجيل يوم جديد لا يمسّ الأيام السابقة', () async {
    await shop.saveDay(date: '2026-12-18', lacisToday: 500, worker: 10, dailyProfit: 100);
    final db = await service.database;
    final before = await db.query('shop_days', where: 'date = ?', whereArgs: ['2026-12-18']);

    await shop.saveDay(date: '2026-12-21', lacisToday: 620, worker: 0, dailyProfit: 40);

    final after = await db.query('shop_days', where: 'date = ?', whereArgs: ['2026-12-18']);
    expect(after.single['lacis'], before.single['lacis']);
    expect(after.single['worker'], before.single['worker']);
    expect(after.single['daily_profit'], before.single['daily_profit']);
  });

  test('7) المزامنة تحافظ على النتيجة: الجهاز الثاني يرى لاكيس السبت صباح الاثنين', () async {
    await shop.saveDay(date: '2026-12-18', lacisToday: 500, worker: 0, dailyProfit: 0);
    await shop.saveDay(date: '2026-12-19', lacisToday: 480, worker: 0, dailyProfit: 0);

    final transport = _MemoryTransport();
    final push = await SyncEngine(service: service, transport: transport).syncNow(userId: 'u1');
    expect(push.ok, isTrue);
    expect(transport.store['u1'], isNotEmpty);

    final dirB = await Directory.systemTemp.createTemp('hesabati_prevlacis_b_');
    final serviceB = DatabaseService(p.join(dirB.path, 'b.db'));
    addTearDown(() async {
      await serviceB.close();
      if (dirB.existsSync()) dirB.deleteSync(recursive: true);
    });
    final shopB = ShopRepository(serviceB);

    final pull = await SyncEngine(service: serviceB, transport: transport).syncNow(userId: 'u1');
    expect(pull.ok, isTrue);

    final monB = await shopB.getDay('2026-12-21');
    expect(monB.prevLacis, 480, reason: 'نفس القاعدة على الجهاز الثاني');
    expect(monB.previousRecordedDate, '2026-12-19');

    final dbB = await serviceB.database;
    final sunRows = await dbB.query('shop_days', where: 'date = ?', whereArgs: ['2026-12-20']);
    expect(sunRows, isEmpty, reason: 'لا يُجلَب/يُنشأ صف ليوم العطلة');

    // حتى على الجهاز الثاني: محاولة تسجيل يوم العطلة تُرفض
    await expectLater(
      shopB.saveDay(date: '2026-12-20', lacisToday: 0, worker: 0, dailyProfit: 0),
      throwsA(isA<HesabatiException>()),
    );
  });

  test('8) الاسترجاع من نسخة JSON يعطي النتيجة نفسها', () async {
    await shop.saveDay(date: '2026-12-18', lacisToday: 500, worker: 0, dailyProfit: 0);

    final out = p.join(dir.path, 'backup.json');
    await BackupRepository(service).exportJsonTo(out);

    final dirC = await Directory.systemTemp.createTemp('hesabati_prevlacis_c_');
    final serviceC = DatabaseService(p.join(dirC.path, 'c.db'));
    addTearDown(() async {
      await serviceC.close();
      if (dirC.existsSync()) dirC.deleteSync(recursive: true);
    });

    final result = await BackupRepository(serviceC).restoreFromFile(out);
    expect(result.source, 'json');
    expect(result.tableCounts['shop_days'], greaterThan(0));

    final shopC = ShopRepository(serviceC);
    final monC = await shopC.getDay('2026-12-22');
    expect(monC.prevLacis, 500, reason: 'الاسترجاع يحفظ لاكيس آخر يوم مسجَّل');
    expect(monC.previousRecordedDate, '2026-12-18');
  });
}
