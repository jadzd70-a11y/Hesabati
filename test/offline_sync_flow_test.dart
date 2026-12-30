import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/sync_engine.dart';

import 'support/fake_supabase.dart';

/// نقل في الذاكرة يحاكي الخادم: يتوقف (offline) ويستقبل (online) بنفس المعرّفات.
class _MemoryTransport implements SyncTransport {
  bool online = false;
  int pushCalls = 0;
  final Map<String, Map<String, Object?>> server = <String, Map<String, Object?>>{};
  final List<String> pushedIds = <String>[];

  @override
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  }) async {
    if (!online) throw StateError('offline');
    pushCalls++;
    final accepted = <String>{};
    for (final op in ops) {
      final id = '${op['op_id']}';
      pushedIds.add(id);
      // الخادم يخزّن مرة واحدة فقط لكل op_id (منع التكرار).
      server.putIfAbsent(id, () => Map<String, Object?>.from(op));
      accepted.add(id);
    }
    return accepted;
  }

  @override
  Future<PullResult> pull({required String userId, String? sinceHlc}) async {
    if (!online) throw StateError('offline');
    return PullResult(rows: server.values.map(Map<String, Object?>.from).toList());
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late String dbPath;
  late DatabaseService service;
  late LedgerRepository ledger;
  late _MemoryTransport transport;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_offline_');
    dbPath = p.join(dir.path, 'device.db');
    service = DatabaseService(dbPath);
    await service.database;
    ledger = LedgerRepository(service);
    transport = _MemoryTransport();
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('1) بلا إنترنت: العمليات تُحفظ محلياً وتُسجَّل في طابور المزامنة', () async {
    await ledger.addHomeOtherIncome('2026-12-01', 300, 'دخل بلا شبكة');
    await ledger.addHomeExpense('2026-12-01', 90, 'مصروف بلا شبكة');

    final db = await service.database;
    final pending = await const OpLog().pending(db);
    expect(pending.length, 2);
    expect(await ledger.homeBalanceOn('2026-12-01'), 210);

    final engine = SyncEngine(service: service, transport: transport);
    final report = await engine.syncNow(userId: 'u1');
    expect(report.offline, isTrue);
    expect(await const OpLog().pendingCount(db), 2);
    expect(transport.server, isEmpty);
  });

  test('2) إغلاق التطبيق/الهاتف: الطابور والبيانات يبقيان بعد إعادة الفتح', () async {
    await ledger.addHomeOtherIncome('2026-12-02', 125, 'قبل الإغلاق');
    final db = await service.database;
    final before = await const OpLog().pending(db);
    final ids = before.map((e) => e.opId).toList();

    await service.close();
    service = DatabaseService(dbPath);
    final db2 = await service.database;
    final after = await const OpLog().pending(db2);
    expect(after.length, 1);
    expect(after.single.opId, ids.single);
    expect((await LedgerRepository(service).homeBalanceOn('2026-12-02')), 125);
  });

  test('3) عودة الإنترنت: رفع تلقائي بنفس UUID ثم منع التكرار عند الجولة التالية', () async {
    await ledger.addHomeOtherIncome('2026-12-03', 70, 'أ');
    await ledger.addHomeExpense('2026-12-03', 20, 'ب');
    final db = await service.database;
    final before = await const OpLog().pending(db);
    final originalIds = before.map((e) => e.opId).toSet();

    transport.online = true;
    final engine = SyncEngine(service: service, transport: transport);
    final first = await engine.syncNow(userId: 'u1');
    expect(first.ok, isTrue);
    expect(first.pushed, 2);
    expect(transport.pushedIds.toSet(), originalIds);
    expect(transport.server.keys.toSet(), originalIds);
    expect(await const OpLog().pendingCount(db), 0);

    final second = await engine.syncNow(userId: 'u1');
    expect(second.pushed, 0);
    expect(transport.server.length, 2);
    expect(transport.pushCalls, 1, reason: 'لا رفع جديد حين لا توجد عمليات');
  });

  test('4) عملية رُفعت سابقاً لا تُطبَّق مرة ثانية عند إعادة الاستقبال', () async {
    await ledger.addHomeOtherIncome('2026-12-04', 55, 'مرة واحدة');
    transport.online = true;
    final engine = SyncEngine(service: service, transport: transport);
    await engine.syncNow(userId: 'u1');

    // إعادة تشغيل المحرّك وتصفير المؤشّر (كأن جهازاً آخر أعاد الجلب من البداية).
    final db = await service.database;
    await const OpLog().putState(db, OpLog.lastPulledKey, null);
    final balanceBefore = await ledger.homeBalanceOn('2026-12-04');
    final again = await engine.syncNow(userId: 'u1');
    expect(again.ok, isTrue);
    expect(again.applied, 0);
    expect(await ledger.homeBalanceOn('2026-12-04'), balanceBefore);
  });

  test('5) استئناف الحساب دون إنترنت بعد أول دخول ناجح (نفس المفتاح)', () async {
    final server = FakeSupabase()..userId = 'offline-user';
    await server.start();
    final rest = SupabaseRestClient(
      config: SupabaseConfig(url: server.url, anonKey: 'anon'),
    );
    final account = AccountService(rest: rest, db: service);
    final registered = await account.register(
      email: 'offline@example.com',
      password: 'كلمة-قوية-1',
      deviceName: 'هاتف',
      iterations: 600,
    );

    await server.stop(); // قطع الإنترنت

    final resumedOffline = await account.resumeLocal();
    expect(resumedOffline, isNotNull);
    expect(resumedOffline!.userId, registered.session.userId);
    expect(resumedOffline.masterKey, registered.session.masterKey);
    expect(resumedOffline.accessToken, isEmpty, reason: 'لا ندّعي اتصالاً غير مؤكد');

    // إعادة تشغيل التطبيق (خدمة جديدة على نفس الملف) وما زال بلا إنترنت.
    await service.close();
    service = DatabaseService(dbPath);
    await service.database;
    final account2 = AccountService(rest: rest, db: service);
    final afterRestart = await account2.resumeLocal();
    expect(afterRestart, isNotNull);
    expect(afterRestart!.masterKey, registered.session.masterKey);
  });

  test('6) جهاز جديد بلا دخول سابق لا يستأنف جلسة (لا تجاوز أمني)', () async {
    final server = FakeSupabase()..userId = 'other-user';
    await server.start();
    final rest = SupabaseRestClient(
      config: SupabaseConfig(url: server.url, anonKey: 'anon'),
    );
    final freshDir = await Directory.systemTemp.createTemp('hesabati_fresh_');
    addTearDown(() => freshDir.deleteSync(recursive: true));
    final fresh = DatabaseService(p.join(freshDir.path, 'fresh.db'));
    await fresh.database;
    await server.stop();
    final account = AccountService(rest: rest, db: fresh);
    expect(await account.resumeLocal(), isNull);
    await fresh.close();
  });

  test('7) فتح الحساب السحابي المرتبط فقط بعد إعادة التشغيل (بلا رمز)', () async {
    final authDir = await Directory.systemTemp.createTemp('hesabati_auth_');
    addTearDown(() => authDir.deleteSync(recursive: true));
    final auth = AuthRepository(authDir.path);
    final created = await auth.register(
      name: 'تاجر',
      phone: '0612345678',
      pin: '1234',
    );
    final id = created.account!.id;
    // حساب محلي بلا ربط سحابي: لا يُفتح تلقائياً.
    await auth.logout();
    final reopened = AuthRepository(authDir.path);
    expect(await reopened.openOfflineCloudAccount(), isNull);

    // بعد ربط سحابي على نفس الجهاز: يُفتح محلياً.
    await auth.bindCloudLink(
      accountId: id,
      cloudUserId: 'cloud-1',
      cloudLoginEmail: 'a@b.com',
    );
    final relogin = await auth.login(phone: '0612345678', pin: '1234');
    expect(relogin.ok, isTrue);
    final reopened2 = AuthRepository(authDir.path);
    final offline = await reopened2.openOfflineCloudAccount();
    expect(offline, isNotNull);
    expect(offline!.id, id);
  });

  test('8) الحساب السحابي لا يخزّن مفتاحاً إن لم يسجّل دخولاً على هذا الجهاز', () async {
    final db = await service.database;
    expect(await const OpLog().getState(db, AccountService.kMasterKeyCache), isNull);
    expect((Uint8List(0)).isEmpty, isTrue);
  });
}
