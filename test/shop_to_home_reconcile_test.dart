import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_invariants.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// مراجعة مرآة «محل ← بيت»:
/// - الفحص لا يكتب شيئاً.
/// - لا حذف تلقائي لصفوف متشابهة (التشابه ليس إثباتاً).
/// - الإصلاح الوحيد المسموح: إدراج صف ناقص، مُقيَّد في السجل وقابل للتراجع.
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

  Future<Database> db() => service.database;

  Future<void> addDay(String date, double profit) async {
    final d = await db();
    await d.insert('shop_days', <String, Object?>{
      'date': date,
      'lacis': 0.0,
      'worker': 0.0,
      'daily_profit': profit,
      'created_at': DateTime.now().toIso8601String(),
      'updated_at': DateTime.now().toIso8601String(),
    });
  }

  Future<int> addMirror(String date, double amount, {String? note}) async {
    final d = await db();
    return d.insert('transfers', <String, Object?>{
      'kind': LedgerInvariants.shopToHomeKind,
      'date': date,
      'amount': amount,
      'note': note,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  Future<int> mirrorCount(String date) async {
    final rows = await (await db()).rawQuery(
      "SELECT COUNT(*) AS n FROM transfers WHERE kind = 'shop_to_home' AND date = ?",
      <Object?>[date],
    );
    return (rows.first['n'] as num).toInt();
  }

  Future<int> historyCount() async {
    final rows = await (await db()).rawQuery('SELECT COUNT(*) AS n FROM _history');
    return (rows.first['n'] as num).toInt();
  }

  test('بيانات متسقة: تقرير نظيف، والرصيد كما هو', () async {
    await addDay('2026-12-01', 100.0);
    await addMirror('2026-12-01', 100.0);

    final report = await invariants.auditShopToHome(await db());

    expect(report.isClean, isTrue);
    expect(await LedgerRepository(service).homeBalance(), 100.0);
  });

  test('صفوف متشابهة: تُرصد كاحتمال تكرار ولا يُحذف منها شيء', () async {
    await addDay('2026-12-01', 100.0);
    await addMirror('2026-12-01', 100.0);
    await addMirror('2026-12-01', 100.0);
    await addMirror('2026-12-01', 100.0);

    final d = await db();
    final report = await invariants.auditShopToHome(d);

    final issue = report.issues.single;
    expect(issue.state, ShopToHomeState.suspectedDuplicate);
    expect(issue.mirrorRows, 3);
    expect(issue.deletionProven, isFalse,
        reason: 'تساوي المبلغ لا يثبت أنها نفس العملية الأصلية');
    expect(issue.blockReason, isNotNull);
    expect(issue.balanceBefore, 300.0);
    expect(issue.balanceAfter, 300.0, reason: 'لا مقترح حذف بلا إثبات');

    // حتى مع allowDeletion لا يُحذف شيء ما دام الإثبات غائباً
    final applied = await invariants.applyShopToHome(d, reason: 'مراجعة', allowDeletion: true);
    expect(applied.insertedDates, isEmpty);
    expect(await mirrorCount('2026-12-01'), 3);
    expect(await LedgerRepository(service).homeBalance(), 300.0);
  });

  test('الفحص للقراءة فقط: لا يضيف ولا يحذف ولا يغيّر رصيداً', () async {
    await addDay('2026-12-01', 100.0);
    await addMirror('2026-12-01', 100.0);
    await addDay('2026-12-02', 50.0); // بلا مرآة
    await addMirror('2026-12-03', 30.0); // يتيم

    final d = await db();
    final balanceBefore = await LedgerRepository(service).homeBalance();
    final historyBefore = await historyCount();

    await invariants.auditShopToHome(d);
    await invariants.auditShopToHome(d);

    expect(await LedgerRepository(service).homeBalance(), balanceBefore);
    expect(await mirrorCount('2026-12-01'), 1);
    expect(await mirrorCount('2026-12-02'), 0);
    expect(await mirrorCount('2026-12-03'), 1);
    expect(await historyCount(), historyBefore);
  });

  test('صف ناقص: الإصلاح الصريح يُدرج الصف ويقيّده في السجل', () async {
    await addDay('2026-12-02', 75.5);
    final d = await db();

    final report = await invariants.auditShopToHome(d);
    expect(report.issues.single.state, ShopToHomeState.missing);
    expect(report.issues.single.autoFixable, isTrue);
    expect(report.issues.single.balanceBefore, 0.0);
    expect(report.issues.single.balanceAfter, 75.5);

    final applied = await invariants.applyShopToHome(d, reason: 'يوم بلا تحويل');
    expect(applied.insertedDates, <String>['2026-12-02']);
    expect(applied.journalIds.length, 1);
    expect(await mirrorCount('2026-12-02'), 1);
    expect(await LedgerRepository(service).homeBalance(), 75.5);

    // أثر في السجل + سبب مكتوب في audit_log
    expect(await historyCount(), 1);
    final audit = await d.query('audit_log', where: 'action = ?', whereArgs: <Object?>['reconcile_shop_to_home']);
    expect(audit, hasLength(1));
    expect(audit.first['details'].toString(), contains('يوم بلا تحويل'));
  });

  test('التراجع عن الإصلاح يعيد الحالة السابقة تماماً', () async {
    await addDay('2026-12-02', 75.5);
    final d = await db();

    final applied = await invariants.applyShopToHome(d, reason: 'تجربة');
    expect(await LedgerRepository(service).homeBalance(), 75.5);

    final undone = await invariants.undoReconcile(d, applied.journalIds);
    expect(undone, 1);
    expect(await mirrorCount('2026-12-02'), 0);
    expect(await LedgerRepository(service).homeBalance(), 0.0);

    // الصف المدرَج حُذف، لكن أثر السجل باقٍ (سجل لا يُمحى)
    expect(await historyCount(), 1);
    final row = await d.query('_history');
    expect(row.single['change'], 'reconcile_undone');
  });

  test('مبلغ مخالف: يُبلَّغ عنه ولا يُعدَّل حتى بالتطبيق الصريح', () async {
    await addDay('2026-12-03', 100.0);
    await addMirror('2026-12-03', 90.0);
    final d = await db();

    final report = await invariants.auditShopToHome(d);
    expect(report.issues.single.state, ShopToHomeState.mismatch);
    expect(report.issues.single.balanceBefore, 90.0);
    expect(report.issues.single.balanceAfter, 90.0);

    await invariants.applyShopToHome(d, reason: 'مراجعة');
    expect(await mirrorCount('2026-12-03'), 1);
    expect(await LedgerRepository(service).homeBalance(), 90.0);
  });

  test('صف يتيم: يُبلَّغ عنه ولا يُحذف', () async {
    final id = await addMirror('2026-12-04', 40.0);
    final d = await db();

    final report = await invariants.auditShopToHome(d);
    expect(report.issues.single.state, ShopToHomeState.orphan);
    expect(report.issues.single.sourceProfit, isNull);
    expect(report.issues.single.blockReason, isNotNull);

    await invariants.applyShopToHome(d, reason: 'مراجعة');
    final still = await d.query('transfers', where: 'id = ?', whereArgs: <Object?>[id]);
    expect(still, hasLength(1), reason: 'حُذف سجل مالي بلا قرار');
  });

  test('التطبيق عديم الأثر عند التكرار: التشغيل الثاني لا يُدرج شيئاً', () async {
    await addDay('2026-12-05', 60.0);
    final d = await db();

    final first = await invariants.applyShopToHome(d, reason: 'أول');
    final second = await invariants.applyShopToHome(d, reason: 'ثانٍ');

    expect(first.insertedDates, <String>['2026-12-05']);
    expect(second.insertedDates, isEmpty);
    expect(await mirrorCount('2026-12-05'), 1);
    expect(await LedgerRepository(service).homeBalance(), 60.0);
    expect((await invariants.auditShopToHome(d)).isClean, isTrue);
  });

  test('المبلغ السالب (يوم خاسر) يُنقل كما هو ولا يُرفض', () async {
    await addDay('2026-12-06', -50.0);
    final d = await db();

    final applied = await invariants.applyShopToHome(d, reason: 'يوم خاسر');
    expect(applied.insertedDates, <String>['2026-12-06']);
    expect(await LedgerRepository(service).homeBalance(), -50.0);
    expect((await invariants.auditShopToHome(d)).isClean, isTrue);
  });

  test('dailyProfit = 0 لا يستدعي أي إجراء', () async {
    await addDay('2026-12-07', 0.0);
    final d = await db();

    expect((await invariants.auditShopToHome(d)).isClean, isTrue);
    final applied = await invariants.applyShopToHome(d, reason: 'صفر');
    expect(applied.insertedDates, isEmpty);
    expect(await mirrorCount('2026-12-07'), 0);
  });

  test('القصر على تاريخ واحد لا يمسّ بقية الأيام', () async {
    await addDay('2026-12-08', 10.0);
    await addDay('2026-12-09', 20.0);
    final d = await db();

    final applied = await invariants.applyShopToHome(d, onlyDate: '2026-12-08', reason: 'يوم واحد');
    expect(applied.insertedDates, <String>['2026-12-08']);
    expect(await mirrorCount('2026-12-08'), 1);
    expect(await mirrorCount('2026-12-09'), 0);
  });
}
