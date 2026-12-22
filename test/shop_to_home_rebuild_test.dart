import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/sync/sync_coordinator.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// P4: إعادة بناء البيانات المشتقة (`shop_to_home`) بعد السحب.
///
/// السيناريو: جهاز استرجع `shop_days.daily_profit` من السحابة، لكن صف التحويل
/// المشتق مستثنى بالتصميم من المزامنة ⇒ رصيد البيت ينقص. الإصلاح يعيد بناء
/// الصف الناقص **بإدراج فقط** (بلا حذف وبلا تعديل مبلغ وبلا عملية مزامنة).
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;
  late ShopRepository shop;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_rebuild_');
    service = DatabaseService(p.join(dir.path, 'rebuild.db'));
    await service.database;
    shop = ShopRepository(service);
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('يوم محل بلا صف تحويل: يُدرج الصف الناقص ولا يُسجَّل كعملية', () async {
    final db = await service.database;
    await shop.saveDay(
      date: '2026-12-05',
      lacisToday: 500,
      worker: 0,
      dailyProfit: 80,
    );
    // محاكاة ما بعد السحب: صف اليوم موجود، والمرآة المشتقة غائبة.
    await db.delete('transfers', where: "kind = 'shop_to_home'");
    final opsBefore = (await db.query('_ops')).length;

    await SyncCoordinator.rebuildDerived(db);

    final transfers = await db.query(
      'transfers',
      where: "kind = 'shop_to_home' AND date = ?",
      whereArgs: <Object?>['2026-12-05'],
    );
    expect(transfers, hasLength(1), reason: 'رصيد البيت بقي ناقصاً');
    expect((transfers.single['amount'] as num).toDouble(), 80.0);

    final opsAfter = (await db.query('_ops')).length;
    expect(opsAfter, opsBefore,
        reason: 'الكيان مشتق: إعادة بنائه يجب ألا تُنتج عمليات مزامنة');
  });

  test('لا يمسّ صفاً موجوداً ولا يُضاعفه (idempotent)', () async {
    final db = await service.database;
    await shop.saveDay(
      date: '2026-12-06',
      lacisToday: 300,
      worker: 0,
      dailyProfit: 45,
    );
    final before = await db.query('transfers', where: "kind = 'shop_to_home'");
    expect(before, hasLength(1));

    await SyncCoordinator.rebuildDerived(db);
    await SyncCoordinator.rebuildDerived(db);

    final after = await db.query('transfers', where: "kind = 'shop_to_home'");
    expect(after, hasLength(1), reason: 'تكرار إعادة البناء أضاف صفاً');
    expect((after.single['amount'] as num).toDouble(), 45.0);
  });
}
