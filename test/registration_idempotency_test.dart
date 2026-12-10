import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// ثلاثة أنواع انقطاع مختلفة، وكلها ضد **خادم HTTP حقيقي** على 127.0.0.1
/// (مقابس فعلية، لا كائنات وهمية):
///   A) قبل وصول الطلب       — لا شيء أُنشئ على الخادم.
///   B) بعد وصول الطلب       — الخادم أنشأ الحساب ثم ضاع الرد.
///   C) بعد نجاح الخادم كاملاً (رفع المفاتيح) وقبل استلام الرد.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;
  late DatabaseService device;

  const email = 'test-signup@example.com';
  const password = 'Hesabati2027!';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_idem_');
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

  AccountService service() => AccountService(
        rest: SupabaseRestClient(
          config: SupabaseConfig(url: server.url, anonKey: 'anon-key'),
          timeout: const Duration(seconds: 5),
        ),
        db: device,
      );

  test('A) لا اتصال قبل وصول الطلب: لا حساب، والسجلّ يبقى للمحاولة التالية', () async {
    final svc = service();
    server.offline = true;

    await expectLater(
      svc.registerIdempotent(
          email: email, password: password, deviceName: 'A', iterations: 1000),
      throwsA(isA<AccountException>()),
    );
    expect(server.usersByEmail, isEmpty, reason: 'لم يُنشأ حساب على الخادم');
    final db = await device.database;
    expect(await const OpLog().getState(db, 'registration_id'), isNotNull,
        reason: 'السجلّ محفوظ كي تتحقق المحاولة التالية');

    // عودة الشبكة: تُنشأ محاولة جديدة، لكن الحساب واحد.
    server.offline = false;
    final res = await svc.registerIdempotent(
        email: email, password: password, deviceName: 'A', iterations: 1000);
    expect(res.outcome, RegistrationOutcome.created);
    expect(server.usersByEmail.length, 1);
    expect(await const OpLog().getState(db, 'registration_id'), isNull,
        reason: 'السجلّ يُمسح بعد النجاح فقط');
  });

  test('B) وصل الطلب وأنشأ الخادم الحساب ثم ضاع الرد: استعادة بلا حساب مكرر', () async {
    final svc = service();
    server.dropAfterPath = '/auth/v1/signup';

    await expectLater(
      svc.registerIdempotent(
          email: email, password: password, deviceName: 'A', iterations: 1000),
      throwsA(isA<AccountException>()),
    );
    expect(server.usersByEmail, contains(email), reason: 'الخادم أنشأ الحساب فعلاً');

    server.dropAfterPath = null;
    final res = await svc.registerIdempotent(
        email: email, password: password, deviceName: 'A', iterations: 1000);

    expect(res.outcome, RegistrationOutcome.recoveredAfterRetry);
    expect(server.usersByEmail.length, 1, reason: 'حساب واحد فقط بلا تكرار');
    expect(res.recoveryKeyText, isNotNull,
        reason: 'لا مفاتيح كانت مرفوعة بعد، فأُصدر مفتاح استرجاع جديد لهذا الحساب');
    expect(res.reusedExistingKeys, isFalse);
    // التحقق من الهوية: معرّف الجلسة هو نفسه معرّف الحساب على الخادم.
    expect(res.session.userId, server.usersByEmail[email]);
    // ولا مفاتيح ضاعت: الحزمة رُفعت مرة واحدة.
    expect(server.keyrings.length, 1);
  });

  test('C) نجح الخادم كاملاً (مفاتيح مرفوعة) وضاع الرد: نفس MK يُستعاد', () async {
    final svc = service();
    // المحاولة الأولى تفشل في رفع المفاتيح ثم تنقطع — لكن الأهم: لا مفاتيح مكرّرة.
    server.dropAfterPath = '/rest/v1/keyrings';
    await expectLater(
      svc.registerIdempotent(
          email: email, password: password, deviceName: 'A', iterations: 1000),
      throwsA(anything),
    );
    final uploaded = server.keyrings.values.first;
    final firstUserId = server.usersByEmail[email]!;

    server.dropAfterPath = null;
    final res = await svc.registerIdempotent(
        email: email, password: password, deviceName: 'A', iterations: 1000);

    expect(res.outcome, RegistrationOutcome.recoveredAfterRetry);
    expect(res.reusedExistingKeys, isTrue, reason: 'لم تُولَّد مفاتيح جديدة');
    expect(server.userIdsInKeyrings(), <String>[firstUserId]);

    // نفس MK: يُفتح من الحزمة المرفوعة بكلمة المرور.
    final keys = WrappedKeySet.fromJson(uploaded);
    final mk = Keyring.openWithPassword(
        keys: keys, password: password, userId: firstUserId);
    expect(mk.length, 32);
    expect(res.session.masterKey, equals(mk), reason: 'لا تغيير في المفتاح الرئيسي');
  });

  test('كلمة مرور مختلفة عند الاستعادة: رفض صريح بلا إنشاء حساب', () async {
    final svc = service();
    server.dropAfterPath = '/auth/v1/signup';
    await expectLater(
      svc.registerIdempotent(
          email: email, password: password, deviceName: 'A', iterations: 1000),
      throwsA(isA<AccountException>()),
    );
    server.dropAfterPath = null;

    await expectLater(
      svc.registerIdempotent(
          email: email,
          password: 'AnotherPass2027!',
          deviceName: 'A',
          iterations: 1000),
      throwsA(isA<AccountException>()),
    );
    expect(server.usersByEmail.length, 1, reason: 'لم يُنشأ حساب ثانٍ');
    expect(server.keyrings, isEmpty, reason: 'لم تُرفع مفاتيح لحساب غير مؤكد');
  });

  test('هوية مختلفة (نفس البريد، معرّف مستخدم آخر): لا يُعتمد الحساب', () async {
    final svc = service();
    final db = await device.database;
    // سجلّ محاولة يزعم معرّف مستخدم مختلفاً عمّا سيعيده الخادم.
    await const OpLog().putState(db, 'registration_id', 'reg-1');
    await const OpLog().putState(db, 'registration_email', email);
    await const OpLog().putState(db, 'registration_user_id', 'someone-else');
    server.usersByEmail[email] = 'real-user';

    await expectLater(
      svc.registerIdempotent(
          email: email, password: password, deviceName: 'A', iterations: 1000),
      throwsA(isA<AccountException>()),
    );
    expect(server.keyrings, isEmpty);
  });

  test('التسجيل العادي يظل يعمل بعد كل هذا (لا كسر للمسار القائم)', () async {
    final svc = service();
    final res = await svc.registerIdempotent(
        email: 'plain@example.com', password: password, deviceName: 'A', iterations: 1000);
    expect(res.outcome, RegistrationOutcome.created);
    expect(res.recoveryKeyText, isNotNull);
    expect(Keyring.isValidRecoveryKey(res.recoveryKeyText!), isTrue);
    expect(res.session.email, 'plain@example.com');
  });
}
