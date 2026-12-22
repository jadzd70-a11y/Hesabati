import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/cloud_sync_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_coordinator.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// المزامنة على مستوى التطبيق — لا داخل شاشة.
///
/// ما يُثبته:
///  1) جلسة محفوظة تُستأنف بلا كلمة مرور (`boot`) ويبدأ الرفع فوراً.
///  2) العمليات المعلّقة تُرفع فعلاً إلى الخادم من الخدمة، لا من الواجهة.
///  3) بعد `detach` لا جلسة، والبيانات والعمليات باقية.
///  4) تطبيق بلا حساب سحابي يعمل بلا أي استثناء.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;
  late DatabaseService device;

  const email = 'sync@hesabati.test';
  const password = 'SyncPassword123';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_syncsvc_');
    server = FakeSupabase()..strictUsers = true;
    await server.start();
    device = DatabaseService(p.join(dir.path, 'dev.db'));
    await device.database;
  });

  tearDown(() async {
    await device.close();
    await server.stop();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  SupabaseRestClient rest() => SupabaseRestClient(
        config: SupabaseConfig(url: server.url, anonKey: 'anon-key'),
        timeout: const Duration(seconds: 5),
      );

  test('جلسة محفوظة تُستأنف في التطبيق وترفع العمليات بلا فتح شاشة', () async {
    final account = AccountService(rest: rest(), db: device);
    await account.register(
      email: email,
      password: password,
      deviceName: 'هاتف',
      iterations: 200,
    );

    // عملية مالية جديدة معلّقة (يُسجّلها مسار الكتابة الحقيقي).
    final db = await device.database;
    await db.insert('home_income', <String, Object?>{
      'date': '2026-12-10',
      'amount': 77.5,
      'note': 'اختبار مزامنة خلفية',
      'created_at': '2026-12-10T09:00:00Z',
    });
    await OpRecorder().record(
      db,
      entity: 'home_income',
      entityKey: 'income-sync-1',
      type: OpType.insert,
      after: <String, Object?>{
        'uuid': 'income-sync-1',
        'date': '2026-12-10',
        'amount': 77.5,
        'note': 'اختبار مزامنة خلفية',
      },
    );
    expect(await const OpLog().pendingCount(db), 1);

    // خدمة جديدة (كأن التطبيق أُعيد فتحه): تستأنف الجلسة من الجهاز.
    final cloud = CloudSyncService.forTest(service: device, rest: rest());
    addTearDown(cloud.dispose);

    await cloud.boot();
    expect(
      cloud.isLinked,
      isTrue,
      reason: 'الجلسة المحفوظة لم تُستأنف: ${cloud.status.value.message}',
    );

    await cloud.syncNow();

    expect(
      server.ops,
      hasLength(1),
      reason: 'العملية لم تُرفع من الخدمة — الحالة: '
          '${cloud.status.value.phase} / ${cloud.status.value.message}',
    );
    expect(server.ops.first['op_id'], isA<String>());
    expect(await const OpLog().pendingCount(db), 0);
    expect(cloud.status.value.phase, SyncPhase.done,
        reason: 'الحالة: ${cloud.status.value.phase} / ${cloud.status.value.message}');
  });

  test('الرمز المنتهي يُجدَّد قبل الجولة فتبقى المزامنة تعمل بعد ساعة', () async {
    final account = AccountService(rest: rest(), db: device);
    await account.register(
      email: email,
      password: password,
      deviceName: 'هاتف',
      iterations: 200,
    );

    final cloud = CloudSyncService.forTest(service: device, rest: rest());
    addTearDown(cloud.dispose);
    await cloud.boot();
    expect(cloud.isLinked, isTrue);

    // رمز الاختبار ليس JWT ⇒ يُعتبر منتهياً دائماً، فكل جولة تجدّده فعلياً.
    expect(AccountService.isSessionExpired(cloud.session!), isTrue);
    await cloud.syncNow();
    expect(cloud.isLinked, isTrue, reason: 'فشل تجديد الجلسة قبل المزامنة');
    expect(cloud.status.value.phase, isNot(SyncPhase.error),
        reason: '${cloud.status.value.message}');
  });

  test('بلا إنترنت: العمليات تُحفظ محلياً، وتُرفع وحدها عند عودة الشبكة', () async {
    final account = AccountService(rest: rest(), db: device);
    await account.register(
      email: email,
      password: password,
      deviceName: 'هاتف',
      iterations: 200,
    );

    final db = await device.database;
    final cloud = CloudSyncService.forTest(service: device, rest: rest());
    addTearDown(cloud.dispose);

    // انقطاع الشبكة: كل جولة تفشل بهدوء والعمليات تبقى على الجهاز.
    server.offline = true;
    await db.insert('home_income', <String, Object?>{
      'date': '2026-12-11',
      'amount': 12.0,
      'note': 'أُضيفت بلا شبكة',
      'created_at': '2026-12-11T09:00:00Z',
    });
    await OpRecorder().record(
      db,
      entity: 'home_income',
      entityKey: 'offline-income-1',
      type: OpType.insert,
      after: <String, Object?>{
        'uuid': 'offline-income-1',
        'date': '2026-12-11',
        'amount': 12.0,
        'note': 'أُضيفت بلا شبكة',
        'created_at': '2026-12-11T09:00:00Z',
      },
    );

    await cloud.boot();
    await cloud.syncNow();
    expect(await const OpLog().pendingCount(db), 1,
        reason: 'العملية يجب أن تبقى معلّقة بلا إنترنت');
    expect(cloud.status.value.phase, isNot(SyncPhase.done));

    // عودة الشبكة: نفس الخدمة ترفع وحدها، بلا أي إدخال من المستخدم.
    server.offline = false;
    await cloud.syncNow();
    expect(await const OpLog().pendingCount(db), 0,
        reason: 'لم تُرفع بعد عودة الشبكة — ${cloud.status.value.message}');
  });

  test('بلا حساب سحابي: boot لا يرمي ولا يمسّ البيانات', () async {
    final db = await device.database;
    await db.insert('shop_days', <String, Object?>{
      'date': '2026-12-10',
      'lacis': 10.0,
      'worker': 1.0,
      'daily_profit': 9.0,
      'created_at': '2026-12-10T09:00:00Z',
      'updated_at': '2026-12-10T09:00:00Z',
    });

    final cloud = CloudSyncService.forTest(service: device, rest: rest());
    addTearDown(cloud.dispose);

    await cloud.boot();
    expect(cloud.isLinked, isFalse);
    expect(await db.query('shop_days'), hasLength(1));
  });

  test('detach يوقف المزامنة ويُبقي البيانات', () async {
    final account = AccountService(rest: rest(), db: device);
    await account.register(
      email: email,
      password: password,
      deviceName: 'هاتف',
      iterations: 200,
    );
    final db = await device.database;
    await db.insert('shop_days', <String, Object?>{
      'date': '2026-12-10',
      'lacis': 5.0,
      'worker': 0.0,
      'daily_profit': 5.0,
      'created_at': '2026-12-10T09:00:00Z',
      'updated_at': '2026-12-10T09:00:00Z',
    });

    final cloud = CloudSyncService.forTest(service: device, rest: rest());
    addTearDown(cloud.dispose);
    await cloud.boot();
    expect(cloud.isLinked, isTrue, reason: '${cloud.status.value.message}');

    await cloud.detach();
    expect(cloud.isLinked, isFalse);
    expect(await db.query('shop_days'), hasLength(1));
    expect(server.keyrings, isNotEmpty, reason: 'الحزمة على الخادم لم تُمسّ');
  });
}
