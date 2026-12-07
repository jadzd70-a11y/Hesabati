import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_invariants.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// توفيق مرآة «محل ← بيت»: يمنع الاحتساب المزدوج، ويكمل الصف الناقص،
/// ولا يعدّل مبلغاً قائماً ولا يحذف صفاً يتيماً.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const invariants = LedgerInvariants();
  late Directory dir;
  late DatabaseService service;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_inv_');
    service = DatabaseService(p.join(dir.path, 'ledger.db'));
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  });

  Future<void> addDay(String date, double profit) async {
    final db = await service.database;
    await db.insert('shop_days', <String, Object?>{
      'date': date,
      'lacis': 0.0,
      'worker': 0.0,
      'daily_profit': profit,
      'created_at': DateTime.now().toIso8601String(),
      'updated_at': DateTime.now().toIso8601String(),
    });
  }

  Future<void> addMirror(String date, double amount, {String? note}) async {
    final db = await service.database;
    await db.insert('transfers', <String, Object?>{
      'kind': LedgerInvariants.shopToHomeKind,
      'date': date,
      'amount': amount,
      'note': note,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  Future<int> mirrorCount(String date) async {
    final db = await service.database;
    final rows = await db.rawQuery(
      "SELECT COUNT(*) AS n FROM transfers WHERE kind = 'shop_to_home' AND date = ?",
      <Object?>[date],
    );
    return (rows.first['n'] as num).toInt();
  }

  test('بيانات متسقة: لا تغيير، والرصيد كما هو', () async {
    await addDay('2026-12-01', 100.0);
    await addMirror('2026-12-01', 100.0);

    final db = await service.database;
    final report = await invariants.reconcileShopToHome(db);

    expect(report.isClean, isTrue);
    expect(await LedgerRepository(service).homeBalance(), 100.0);
  });

  test('صفوف مكررة: يحذف الزائد ويبقي المطابق ⇒ لا احتساب مزدوج', () async {
    await addDay('2026-12-01', 100.0);
    await addMirror('2026-12-01', 100.0);
    await addMirror('2026-12-01', 100.0);
    await addMirror('2026-12-01', 100.0);

    expect(await LedgerRepository(service).homeBalance(), 300.0);

    final db = await service.database;
    final report = await invariants.reconcileShopToHome(db);

    expect(report.repairedCount, 1);
    expect(report.repaired.single.state, ShopToHomeState.duplicate);
    expect(report.repaired.single.removed, 2);
    expect(await mirrorCount('2026-12-01'), 1);
    expect(await LedgerRepository(service).homeBalance(), 100.0);
  });

  test('صف ناقص: يُنشأ من dailyProfit فيدخل المبلغ رصيد البيت', () async {
    await addDay('2026-12-02', 75.5);

    final db = await service.database;
    final report = await invariants.reconcileShopToHome(db);

    expect(report.repaired.single.state, ShopToHomeState.missing);
    expect(report.repaired.single.inserted, isTrue);
    expect(await mirrorCount('2026-12-02'), 1);
    expect(await LedgerRepository(service).homeBalance(), 75.5);
  });

  test('مبلغ مخالف: يُبلَّغ عنه ولا يُعدَّل (قد يكون تعديلاً يدوياً مشروعاً)', () async {
    await addDay('2026-12-03', 100.0);
    await addMirror('2026-12-03', 90.0);

    final db = await service.database;
    final report = await invariants.reconcileShopToHome(db);

    expect(report.repaired, isEmpty);
    expect(report.hasFlagged, isTrue);
    expect(report.flagged.single.state, ShopToHomeState.mismatch);
    expect(report.flagged.single.profit, 100.0);
    expect(report.flagged.single.found, 90.0);
    expect(await mirrorCount('2026-12-03'), 1);
    expect(await LedgerRepository(service).homeBalance(), 90.0);
  });

  test('صف يتيم بلا shop_days: يُبلَّغ عنه ولا يُحذف (حذفه يُتلف مالاً)', () async {
    await addMirror('2026-12-04', 40.0);

    final db = await service.database;
    final report = await invariants.reconcileShopToHome(db);

    expect(report.repaired, isEmpty);
    expect(report.flagged.single.state, ShopToHomeState.orphan);
    expect(await mirrorCount('2026-12-04'), 1);
  });

  test('العملية عديمة الأثر عند التكرار: التشغيل الثاني نظيف', () async {
    await addDay('2026-12-05', 60.0);
    await addMirror('2026-12-05', 60.0);
    await addMirror('2026-12-05', 60.0);

    final db = await service.database;
    final first = await invariants.reconcileShopToHome(db);
    final second = await invariants.reconcileShopToHome(db);

    expect(first.repairedCount, 1);
    expect(second.isClean, isTrue);
    expect(await LedgerRepository(service).homeBalance(), 60.0);
  });

  test('المبلغ السالب (يوم خاسر): يُنقل كما هو ولا يُرفض', () async {
    await addDay('2026-12-06', -50.0);

    final db = await service.database;
    final report = await invariants.reconcileShopToHome(db);
    expect(report.repaired.single.state, ShopToHomeState.missing);
    expect(await LedgerRepository(service).homeBalance(), -50.0);

    final again = await invariants.reconcileShopToHome(db);
    expect(again.isClean, isTrue);
    expect(await LedgerRepository(service).homeBalance(), -50.0);
  });

  test('dailyProfit = 0 لا يُنشئ صفاً', () async {
    await addDay('2026-12-07', 0.0);

    final db = await service.database;
    final report = await invariants.reconcileShopToHome(db);

    expect(report.isClean, isTrue);
    expect(await mirrorCount('2026-12-07'), 0);
  });

  test('القصر على تاريخ واحد لا يمسّ بقية الأيام', () async {
    await addDay('2026-12-08', 10.0);
    await addDay('2026-12-09', 20.0);

    final db = await service.database;
    final report = await invariants.reconcileShopToHome(db, onlyDate: '2026-12-08');

    expect(report.repairedCount, 1);
    expect(report.repaired.single.date, '2026-12-08');
    expect(await mirrorCount('2026-12-08'), 1);
    expect(await mirrorCount('2026-12-09'), 0);
  });
}
