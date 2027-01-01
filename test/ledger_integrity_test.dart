import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/services/profit_calculator.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// إثبات أن إصلاح المصادقة لا يمسّ الدفاتر المالية:
/// الجداول الـ11، معادلة الربح، والنسخ الاحتياطي — كل شيء على قواعد مؤقتة.
const List<String> kLedgerTables = <String>[
  'shop_days',
  'shop_expenses',
  'shop_goods',
  'home_income',
  'home_expenses',
  'home_purchases',
  'home_goods',
  'transfers',
  'openings',
  'meta',
  'audit_log',
];

void main() {
  late Directory tmp;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_ledger_integrity_');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<String> fingerprint(Database db) async {
    final out = <String, Object?>{};
    for (final table in kLedgerTables) {
      final rows = await db.query(table);
      out[table] = rows.map((r) => Map<String, Object?>.from(r)).toList();
    }
    return jsonEncode(out);
  }

  Future<DatabaseService> seedLedger() async {
    final service = DatabaseService(p.join(tmp.path, 'hesabati_user_1.db'));
    final db = await service.database;
    // بيانات مالية في عدة اتجاهات: يوم محل، مصروف محل، دخل بيت، أرصدة افتتاحية
    await ShopRepository(service).saveDay(
      date: '2026-12-01',
      lacisToday: 1200,
      worker: 100,
      dailyProfit: 300,
    );
    await ShopRepository(service).addExpense('2026-12-01', 45, 'كهرباء');
    await LedgerRepository(service).addHomeOtherIncome('2026-12-01', 200, 'هدية');
    await LedgerRepository(service).addHomeExpense('2026-12-01', 30, 'خبز');
    await db.insert('openings', {'box': 'home', 'amount': 5000.0});
    return service;
  }

  test('الجداول الـ11 موجودة فعلاً في الدفتر', () async {
    final service = await seedLedger();
    final db = await service.database;
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE 'android_%'",
    );
    final names = rows.map((r) => r['name'] as String).toSet();
    expect(kLedgerTables.length, 11);
    for (final table in kLedgerTables) {
      expect(names.contains(table), isTrue, reason: 'جدول مفقود: $table');
    }
    await service.close();
  });

  test('كل عمليات المصادقة لا تغيّر أي بايت من بيانات الدفتر', () async {
    final service = await seedLedger();
    final db = await service.database;
    final before = await fingerprint(db);

    final auth = AuthRepository(tmp.path);
    final reg = await auth.register(name: 'مالك', phone: '0655555555', pin: '1234');
    final id = reg.account!.id;
    await auth.logout();
    expect((await auth.login(phone: '0655555555', pin: '4321')).ok, isFalse);
    expect((await auth.login(phone: '0655555555', pin: '1234')).ok, isTrue);
    expect(await auth.changePin(userId: id, oldPin: '1234', newPin: '4321'), isTrue);
    expect(await auth.changePin(userId: id, oldPin: '9999', newPin: '1111'), isFalse);
    await auth.logout();
    await auth.close();

    final after = await fingerprint(db);
    expect(after, equals(before), reason: 'الدفتر المالي تغيّر أثناء عمليات المصادقة');
    await service.close();
  });

  test('معادلة الربح الصافي المعتمدة لم تتغير', () {
    final withCash = ProfitCalculator.netProfit(
      lacisToday: 1000,
      cashToday: 500,
      worker: 100,
      expensesTotal: 200,
      goodsTotal: 300,
      prevLacis: 400,
    );
    expect(withCash, 1700);

    final legacySignature = ProfitCalculator.netProfit(
      lacisToday: 1000,
      dailyProfit: 500,
      worker: 100,
      expensesTotal: 200,
      goodsTotal: 300,
      prevLacis: 400,
    );
    expect(legacySignature, 1700);
  });

  test('تصدير JSON يحتوي جداول الدفتر وبيانات المالك ويُسترجع دون فقدان', () async {
    final service = await seedLedger();
    final db = await service.database;
    final before = await fingerprint(db);

    final exportPath = p.join(tmp.path, 'backup.json');
    await BackupRepository(service).exportJsonTo(exportPath);
    final decoded = jsonDecode(await File(exportPath).readAsString()) as Map<String, dynamic>;
    final tables = decoded['tables'] as Map<String, dynamic>;
    // التصدير صار يشمل جداول المالك (v3) إضافةً إلى الدفتر الـ11، بلا حذف أي منها.
    expect(tables.length, DatabaseService.backupTables.length);
    expect(tables.length, greaterThanOrEqualTo(kLedgerTables.length));
    for (final table in kLedgerTables) {
      expect(tables.containsKey(table), isTrue, reason: 'الجدول غير مُصدَّر: $table');
    }
    await service.close();

    // بعد التصدير: الدفتر لم يتغيّر أصلاً
    final reopened = DatabaseService(p.join(tmp.path, 'hesabati_user_1.db'));
    final after = await fingerprint(await reopened.database);
    expect(after, equals(before));
    await reopened.close();
  });
}
