import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/financial_scope.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_coordinator.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R51 — عزل بيانات الحساب: الحساب الجديد لا يعرض/يرفع بيانات حساب سابق.
///
/// السيناريو الحقيقي المُثبت هنا:
/// 1) على الجهاز بيانات مالية من حساب قديم (منها رصيد بيت = -1.00).
/// 2) أُنشئ حساب سحابي جديد (السحابة فارغة) على نفس التثبيت.
/// 3) يجب: كشف المصدر بدقة، منع المزامنة، ثم تصفير المالي فقط ⇒ 0.00،
///    مع الحفاظ على الحساب/الجلسة/المفاتيح/الجهاز/اللغة/المظهر.
class RaisingTransport implements SyncTransport {
  int pushes = 0;
  final Map<String, List<Map<String, Object?>>> store =
      <String, List<Map<String, Object?>>>{};

  @override
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  }) async {
    pushes++;
    final box = store.putIfAbsent(userId, () => <Map<String, Object?>>[]);
    for (final op in ops) {
      box.add(op);
    }
    return ops.map((e) => e['op_id']! as String).toSet();
  }

  @override
  Future<PullResult> pull({required String userId, String? sinceHlc}) async =>
      PullResult(rows: List<Map<String, Object?>>.from(store[userId] ?? const []));
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;
  late LedgerRepository ledger;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_scope_');
    service = DatabaseService(p.join(dir.path, 'scope.db'));
    await service.database;
    ledger = LedgerRepository(service);
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  /// يزرع الحالة الحقيقية: رصيد بيت -1.00 + حركة قديمة + طابور رفع قديم.
  Future<void> seedOldAccountData() async {
    final db = await service.database;
    await db.insert('openings', <String, Object?>{'box': 'home', 'amount': -1.0});
    await db.insert('openings', <String, Object?>{'box': 'shop', 'amount': 250.0});
    await db.insert('home_expenses', <String, Object?>{
      'date': '2026-12-01',
      'amount': 40.0,
      'note': 'قديم',
      'created_at': '2026-12-01T10:00:00Z',
      'uuid': 'old-home-exp-1',
    });
    // دخل مقابل كي يبقى صافي البيت = الرصيد الافتتاحي وحده (-1.00)،
    // مطابقاً للحالة المعروضة على الهاتف: كل الخانات 0.00 إلا صندوق البيت.
    await db.insert('home_income', <String, Object?>{
      'date': '2026-12-01',
      'amount': 40.0,
      'note': 'قديم',
      'created_at': '2026-12-01T10:00:00Z',
      'uuid': 'old-home-inc-1',
    });
    await db.insert('shop_days', <String, Object?>{
      'date': '2026-12-01',
      'lacis': 10.0,
      'worker': 2.0,
      'daily_profit': 8.0,
      'created_at': '2026-12-01T10:00:00Z',
      'updated_at': '2026-12-01T10:00:00Z',
    });
    await db.insert('_ops', <String, Object?>{
      'op_id': 'old-op-1',
      'device_id': 'dev-old',
      'hlc': '1797000000000:000001:olddevice',
      'entity': 'home_expenses',
      'entity_key': 'old-home-exp-1',
      'op_type': 'insert',
      'state': 'pending',
      'created_at': '2026-12-01T10:00:00Z',
    });
    await db.insert('_history', <String, Object?>{
      'entity': 'home_expenses',
      'entity_key': 'old-home-exp-1',
      'change': 'insert',
      'created_at': '2026-12-01T10:00:00Z',
    });
    await db.insert('meta', <String, Object?>{'key': 'opening_start_date', 'value': '2026-01-01'});
    await db.insert('meta', <String, Object?>{'key': 'lang', 'value': 'ar'});
    await db.insert('meta', <String, Object?>{'key': 'theme_mode', 'value': 'dark'});
    // معرّف الجهاز الحالي (يجب أن يبقى بعد التصفير)
    await DeviceIdentity.ensure(db);
  }

  test('1) التقرير يحدّد مصدر -1.00 بدقة (الرصيد الافتتاحي للبيت)', () async {
    await seedOldAccountData();
    final db = await service.database;
    final audit = await FinancialScope.audit(db);

    expect(audit.hasFinancialData, isTrue);
    final homeOpening = audit.openings.firstWhere((e) => e.key == 'home');
    expect(homeOpening.value, -1.0);

    final lines = FinancialScope.reportLines(audit, arabic: true);
    expect(lines.any((l) => l.contains('-1.00')), isTrue);
    expect(lines.any((l) => l.contains('البيت')), isTrue);
    // حركة قديمة واحدة + يوم محل واحد
    expect(audit.tables.firstWhere((t) => t.table == 'home_expenses').rows, 1);
    expect(audit.tables.firstWhere((t) => t.table == 'shop_days').rows, 1);
    expect(audit.pendingOps, 1);
  });

  test('2) needsReset: صحيح لحساب مختلف، وخطأ بعد التصفير', () async {
    await seedOldAccountData();
    final db = await service.database;

    expect(await FinancialScope.needsReset(db, 'new-user-1'), isTrue);

    await FinancialScope.reset(db, userId: 'new-user-1');
    expect(await FinancialScope.needsReset(db, 'new-user-1'), isFalse);
    expect(await FinancialScope.owner(db), 'new-user-1');
    // حساب آخر لاحقاً على نفس الجهاز ⇒ يحتاج حسم النطاق من جديد
    await db.insert('home_income', <String, Object?>{
      'date': '2026-12-20',
      'amount': 5.0,
      'note': 'جديد',
      'created_at': '2026-12-20T10:00:00Z',
      'uuid': 'new-1',
    });
    expect(await FinancialScope.needsReset(db, 'other-user'), isTrue);
  });

  test('3) التصفير يُرجع كل الأرصدة إلى 0.00 ويُفرّغ الطابور', () async {
    await seedOldAccountData();
    final db = await service.database;
    expect(await ledger.homeBalance(), -1.0);

    await FinancialScope.reset(db, userId: 'new-user-1');

    for (final t in FinancialScope.wipeTables) {
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $t');
      expect((rows.first['c'] as num).toInt(), 0, reason: 'جدول غير مُفرّغ: $t');
    }
    expect(await ledger.homeBalance(), 0.0);
    expect(await ledger.bankBalance(), 0.0);
    expect(await ledger.savingsBalance(), 0.0);
    final openings = await db.query('openings');
    expect(openings, isEmpty);

    final audit = await FinancialScope.audit(db);
    expect(audit.hasFinancialData, isFalse);
    expect(audit.pendingOps, 0);
  });

  test('4) التصفير يحفظ: معرّف الجهاز، اللغة، المظهر — ويحذف تاريخ البداية', () async {
    await seedOldAccountData();
    final db = await service.database;
    final deviceBefore = await DeviceIdentity.ensure(db);

    await FinancialScope.reset(db, userId: 'new-user-1');

    expect(await DeviceIdentity.ensure(db), deviceBefore);
    final lang = await db.query('meta', where: "key = 'lang'");
    final theme = await db.query('meta', where: "key = 'theme_mode'");
    final start = await db.query('meta', where: "key = 'opening_start_date'");
    expect(lang, hasLength(1));
    expect(theme, hasLength(1));
    expect(start, isEmpty);
  });

  test('5) بعد التصفير: لا يُرفع أي شيء قديم، والعملية الجديدة تُرفع وحدها', () async {
    await seedOldAccountData();
    final db = await service.database;
    await FinancialScope.reset(db, userId: 'new-user-1');

    final transport = RaisingTransport();
    final engine = SyncEngine(service: service, transport: transport);
    final first = await engine.syncNow(userId: 'new-user-1');
    expect(first.ok, isTrue);
    final uploaded = transport.store['new-user-1'] ?? const <Map<String, Object?>>[];
    expect(uploaded, isEmpty, reason: 'لا يجب رفع أي شيء بعد التصفير');

    // عملية جديدة واحدة بلا مبالغ قديمة
    await db.insert('home_income', <String, Object?>{
      'date': '2026-12-22',
      'amount': 12.0,
      'note': 'جديد',
      'created_at': '2026-12-22T10:00:00Z',
      'uuid': 'fresh-1',
    });
    await OpRecorder().record(
      db,
      entity: 'home_income',
      entityKey: 'fresh-1',
      type: OpType.insert,
      after: <String, Object?>{
        'uuid': 'fresh-1',
        'date': '2026-12-22',
        'amount': 12.0,
        'note': 'جديد',
        'created_at': '2026-12-22T10:00:00Z',
      },
    );
    final second = await engine.syncNow(userId: 'new-user-1');
    expect(second.ok, isTrue);
    final after = transport.store['new-user-1'] ?? const <Map<String, Object?>>[];
    expect(after, hasLength(1));
    expect(await ledger.homeBalance(), 12.0);
  });

  test('6) المنسّق لا يبدأ المزامنة إن كانت البيانات لحساب سابق', () async {
    await seedOldAccountData();
    final session = AccountSession(
      userId: 'new-user-1',
      email: 'new@example.com',
      accessToken: 't',
      deviceId: 'dev-x',
      deviceName: 'هاتف',
      keyVersion: 1,
      masterKey: Uint8List(32),
    );
    final coordinator = SyncCoordinator(
      service: service,
      account: session,
      rest: _NoopRest(),
    );
    await coordinator.start();
    expect(coordinator.scopeBlocked, isTrue);
    expect(coordinator.status.value.phase, SyncPhase.error);
    coordinator.dispose();
  });
}

/// عميل لا يُستدعى إطلاقاً في اختبار الحجب (المزامنة لم تبدأ).
class _NoopRest implements SupabaseRestClient {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('no request expected');
}
