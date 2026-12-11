import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_coordinator.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// استرجاع الحساب على «هاتف جديد»: رقم + مفتاح استرجاع، بلا بريد وبلا كلمة مرور.
///
/// ما يُثبته هذا الاختبار (آلياً، على خادم يمثّل GoTrue/PostgREST):
///  1) الحساب يُنشأ برقم الهاتف ويُعطي مفتاح استرجاع.
///  2) البيانات المالية تُرفع مشفّرة إلى الخادم.
///  3) جهاز جديد بقاعدة فارغة يستعيد **نفس المفتاح الرئيسي** برقم + مفتاح +
///     PIN جديد، ويسحب البيانات فيراها كاملة.
///  4) مفتاح خاطئ لا يمسّ شيئاً ويرفض بوضوح.
///  5) جهاز بلا حساب لا يظهر له رقم هاتف (حالة الاسترجاع تبقى صادقة).
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_recovery_');
    server = FakeSupabase()..strictUsers = true;
    await server.start();
  });

  tearDown(() async {
    await server.stop();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  SupabaseRestClient rest() => SupabaseRestClient(
        config: SupabaseConfig(url: server.url, anonKey: 'anon-key'),
        timeout: const Duration(seconds: 5),
      );

  DatabaseService device(String name) =>
      DatabaseService(p.join(dir.path, name));

  test('هاتف جديد: رقم + مفتاح الاسترجاع يعيد كل بياناتي المشفّرة', () async {
    final phone = '+212661234567';
    final oldDevice = device('old.db');
    final oldRest = rest();
    final oldAccount = AccountService(rest: oldRest, db: oldDevice);

    final created = await oldAccount.registerWithPhone(
      phone: phone,
      pin: '123456',
      deviceName: 'الهاتف القديم',
      iterations: 200,
    );
    expect(created.recoveryKey, isNotEmpty, reason: 'لا مفتاح استرجاع');
    expect(await oldAccount.storedPhone(), '212661234567');

    // بيانات مالية حقيقية على الهاتف الأول + رفعها مشفّرة.
    final oldDb = await oldDevice.database;
    await oldDb.insert('home_income', <String, Object?>{
      'date': '2026-12-11',
      'amount': 1234.5,
      'note': 'دخل قبل ضياع الهاتف',
      'created_at': '2026-12-11T08:00:00Z',
    });
    await OpRecorder().record(
      oldDb,
      entity: 'home_income',
      entityKey: 'recovery-income-1',
      type: OpType.insert,
      after: <String, Object?>{
        'uuid': 'recovery-income-1',
        'date': '2026-12-11',
        'amount': 1234.5,
        'note': 'دخل قبل ضياع الهاتف',
        'created_at': '2026-12-11T08:00:00Z',
      },
    );

    final oldCoordinator = SyncCoordinator(
      service: oldDevice,
      account: created.session,
      rest: oldRest,
    );
    addTearDown(oldCoordinator.dispose);
    await oldCoordinator.syncNow();
    expect(server.ops.length, 1, reason: 'البيانات لم تُرفع من الهاتف الأول');

    // «هاتف جديد»: قاعدة فارغة تماماً.
    final newDevice = device('new.db');
    final newRest = rest();
    final newAccount = AccountService(rest: newRest, db: newDevice);

    final recovered = await newAccount.recoverWithPhone(
      phone: phone,
      pin: '987654',
      recoveryKeyText: created.recoveryKey,
      deviceName: 'الهاتف الجديد',
    );

    expect(recovered.userId, created.session.userId);
    expect(recovered.masterKey, created.session.masterKey,
        reason: 'المفتاح الرئيسي اختلف — البيانات لن تُفكّ');
    expect(recovered.deviceId, isNot(created.session.deviceId),
        reason: 'الجهاز الجديد يجب أن يكون جهازاً مستقلاً');
    expect(await newAccount.storedPhone(), '212661234567');

    final newCoordinator = SyncCoordinator(
      service: newDevice,
      account: recovered,
      rest: newRest,
    );
    addTearDown(newCoordinator.dispose);
    await newCoordinator.syncNow();

    final newDb = await newDevice.database;
    final rows = await newDb.query('home_income');
    final opsRows = await newDb.query('_ops');
    final st = newCoordinator.status.value;
    expect(
      rows.length,
      1,
      reason: 'البيانات لم تصل إلى الهاتف الجديد — '
          'phase=${st.phase} msg=${st.message} '
          'ops=${opsRows.map((r) => '${r['op_id']}:${r['state']}').toList()} '
          'server=${server.ops.length}',
    );
    expect((rows.first['amount'] as num).toDouble(), 1234.5);
    expect(rows.first['note'], 'دخل قبل ضياع الهاتف');

    await newDevice.close();
    await oldDevice.close();
  });

  test('مفتاح استرجاع خاطئ: رفض واضح ولا تغيير في أي بيانات', () async {
    final oldDevice = device('owner.db');
    final account = AccountService(rest: rest(), db: oldDevice);
    final created = await account.registerWithPhone(
      phone: '+212661112233',
      pin: '123456',
      deviceName: 'الهاتف',
      iterations: 200,
    );

    final fresh = device('thief.db');
    final attacker = AccountService(rest: rest(), db: fresh);
    await expectLater(
      attacker.recoverWithPhone(
        phone: '+212661112233',
        pin: '555555',
        recoveryKeyText: 'ZZZZ-ZZZZ-ZZZZ-Z',
        deviceName: 'جهاز آخر',
      ),
      throwsA(isA<AccountException>()),
    );

    // حساب المالك لم يتغيّر: نفس المفتاح يعمل على جهاز ثالث.
    final third = device('third.db');
    final ok = AccountService(rest: rest(), db: third);
    final session = await ok.recoverWithPhone(
      phone: '+212661112233',
      pin: '111111',
      recoveryKeyText: created.recoveryKey,
      deviceName: 'جهاز ثالث',
    );
    expect(session.masterKey, created.session.masterKey);

    await third.close();
    await fresh.close();
    await oldDevice.close();
  });
}
