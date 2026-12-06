import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';

/// اختبارات المدخرات — تحويل داخلي بين الصندوق والمدخرات (لا دخل ولا مصروف)
void main() {
  late Directory tmp;
  late DatabaseService service;
  late ShopRepository shop;
  late LedgerRepository ledger;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_savings_');
    service = DatabaseService(p.join(tmp.path, 'test.db'));
    await service.database;
    shop = ShopRepository(service);
    ledger = LedgerRepository(service);
  });

  tearDown(() async {
    await service.close();
    await tmp.delete(recursive: true);
  });

  test('الإيداع في المدخرات يخصم من الصندوق ولا يُحتسب مصروفاً', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4000, worker: 0, dailyProfit: 1000);

    await ledger.savingsDeposit(date: '2026-11-18', amount: 300, note: 'ادخار الشهر');

    expect(await ledger.savingsBalance(), 300);
    expect(await ledger.homeBalance(), 700);

    final view = await ledger.homeDayView('2026-11-18');
    expect(view.expenses, 0); // ليس مصروفاً
    expect(view.totalIncome, 1000); // لا دخل جديد
    expect(view.remaining, 700);
  });

  test('السحب من المدخرات يعيد المبلغ إلى الصندوق', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4000, worker: 0, dailyProfit: 1000);
    await ledger.savingsDeposit(date: '2026-11-18', amount: 400);

    await ledger.savingsWithdraw(date: '2026-11-18', amount: 150);

    expect(await ledger.savingsBalance(), 250);
    expect(await ledger.homeBalance(), 750);
  });

  test('سحب أكثر من رصيد المدخرات مرفوض بدون أي كتابة', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4000, worker: 0, dailyProfit: 500);
    await ledger.savingsDeposit(date: '2026-11-18', amount: 200);

    await expectLater(
      ledger.savingsWithdraw(date: '2026-11-18', amount: 500),
      throwsA(isA<HesabatiException>()),
    );

    expect(await ledger.savingsBalance(), 200);
    expect(await ledger.homeBalance(), 300);
  });

  test('إيداع أكثر من رصيد الصندوق مرفوض بدون أي كتابة', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4000, worker: 0, dailyProfit: 250);

    await expectLater(
      ledger.savingsDeposit(date: '2026-11-18', amount: 300),
      throwsA(isA<HesabatiException>()),
    );

    expect(await ledger.savingsBalance(), 0);
    expect(await ledger.homeBalance(), 250);
  });

  test('الرصيد الافتتاحي للمدخرات يُطبق', () async {
    await ledger.setOpening('savings', 1500);
    expect(await ledger.savingsBalance(), 1500);
  });

  test('النسخة الاحتياطية JSON تحفظ حالة المدخرات وتسترجعها', () async {
    await shop.saveDay(date: '2026-11-18', lacisToday: 4000, worker: 0, dailyProfit: 1000);
    await ledger.savingsDeposit(date: '2026-11-18', amount: 400);

    final backup = BackupRepository(service);
    final jsonPath = p.join(tmp.path, 'backup.json');
    await backup.exportJsonTo(jsonPath);

    await service.wipeAll();
    expect(await ledger.savingsBalance(), 0);
    expect(await ledger.homeBalance(), 0);

    final result = await backup.restoreFromFile(jsonPath, safetyDir: p.join(tmp.path, 'safety'));
    expect(result.source, 'json');
    expect(await ledger.savingsBalance(), 400);
    expect(await ledger.homeBalance(), 600);
  });
}
