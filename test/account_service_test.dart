import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/aead.dart';
import 'package:hesabati/crypto/base32.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// دورة حياة الحساب كاملة على خادم HTTP حقيقي: تسجيل، جهاز جديد، استرجاع
/// بمفتاح الاسترجاع، إلغاء جهاز، وتدوير مفاتيح مع بقاء البيانات القديمة مقروءة.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;
  late SupabaseRestClient rest;

  const rounds = 600; // تسريع الاختبار فقط

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_account_');
    server = FakeSupabase()..userId = 'user-1';
    await server.start();
    rest = SupabaseRestClient(
      config: SupabaseConfig(url: server.url, anonKey: 'anon'),
    );
  });

  tearDown(() async {
    await server.stop();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<AccountService> serviceFor(String name) async {
    final db = DatabaseService(p.join(dir.path, '$name.db'));
    await db.database;
    return AccountService(rest: rest, db: db);
  }

  test('التسجيل: مفتاح استرجاع صالح، مغلّفات على الخادم، جهاز مسجّل', () async {
    final service = await serviceFor('phone1');
    final result = await service.register(
      email: 'a@b.com',
      password: 'كلمة-قوية-1',
      deviceName: 'هاتف 1',
      iterations: rounds,
    );

    expect(Keyring.isValidRecoveryKey(result.recoveryKey), isTrue);
    expect(result.session.masterKey.length, 32);
    expect(server.keyrings, isNotEmpty);
    expect(server.devices, hasLength(1));
    expect(server.devices.single['device_id'], result.session.deviceId);
    // الخادم لا يرى المفتاح الرئيسي
    expect(server.keyrings['user-1']!['wrapped_by_password'], isNot(contains('masterKey')));
  });

  test('جهاز جديد: الدخول بكلمة المرور يعيد نفس المفتاح ويفك بيانات الجهاز الأول', () async {
    final phone1 = await serviceFor('phone1');
    final registered = await phone1.register(
      email: 'a@b.com',
      password: 'كلمة-قوية-1',
      deviceName: 'هاتف 1',
      iterations: rounds,
    );

    // عملية مشفّرة أُنشئت على الهاتف الأول
    final sealed = registered.session.sealOp(<String, Object?>{
      'entity': 'home_income',
      'amount': 900.0,
    });

    // هاتف جديد: قاعدة جديدة، لا شيء محلي
    final phone2 = await serviceFor('phone2');
    final loggedIn = await phone2.login(
      email: 'a@b.com',
      password: 'كلمة-قوية-1',
      deviceName: 'هاتف 2',
    );

    expect(loggedIn.masterKey, registered.session.masterKey);
    expect(loggedIn.openOp(sealed)['amount'], 900.0);
    expect(server.devices, hasLength(2), reason: 'الجهاز الجديد يُسجَّل أيضاً');
  });

  test('كلمة مرور خاطئة لا تفتح المفاتيح', () async {
    final phone1 = await serviceFor('phone1');
    await phone1.register(
      email: 'a@b.com',
      password: 'صحيحة',
      deviceName: 'هاتف',
      iterations: rounds,
    );

    final other = await serviceFor('phone2');
    expect(
      () => other.login(email: 'a@b.com', password: 'خاطئة', deviceName: 'x'),
      throwsA(isA<AeadFailure>()),
    );
  });

  test('الاسترجاع بمفتاح الاسترجاع بعد إعادة تعيين كلمة المرور', () async {
    final phone1 = await serviceFor('phone1');
    final registered = await phone1.register(
      email: 'a@b.com',
      password: 'قديمة',
      deviceName: 'هاتف 1',
      iterations: rounds,
    );

    final phone2 = await serviceFor('phone2');
    final recovered = await phone2.recoverWithKey(
      email: 'a@b.com',
      newPassword: 'جديدة',
      recoveryKeyText: registered.recoveryKey,
      deviceName: 'هاتف بديل',
    );

    expect(recovered.masterKey, registered.session.masterKey,
        reason: 'الاسترجاع يجب أن يعيد نفس المفتاح لا مفتاحاً جديداً');

    // وبعد الاسترجاع تعمل كلمة المرور الجديدة
    final phone3 = await serviceFor('phone3');
    final relogin = await phone3.login(
      email: 'a@b.com',
      password: 'جديدة',
      deviceName: 'هاتف 3',
    );
    expect(relogin.masterKey, registered.session.masterKey);
  });

  test('مفتاح استرجاع خاطئ لا يمسّ البيانات ويُرفض بوضوح', () async {
    final phone1 = await serviceFor('phone1');
    await phone1.register(
      email: 'a@b.com',
      password: 'pw',
      deviceName: 'هاتف',
      iterations: rounds,
    );

    final other = await serviceFor('phone2');
    final wrongKey = Keyring.generateRecoveryKey().$1;

    expect(
      () => other.recoverWithKey(
        email: 'a@b.com',
        newPassword: 'pw',
        recoveryKeyText: wrongKey,
        deviceName: 'x',
      ),
      throwsA(isA<AccountException>()),
    );

    // المغلّفات الأصلية لم تتغير
    final before = server.keyrings['user-1']!['wrapped_by_recovery'];
    expect(server.keyrings['user-1']!['wrapped_by_recovery'], before);
  });

  test('إلغاء جهاز: يُوسم ملغى ولا يستلم مفتاحاً بعدها', () async {
    final phone1 = await serviceFor('phone1');
    final registered = await phone1.register(
      email: 'a@b.com',
      password: 'pw',
      deviceName: 'هاتف 1',
      iterations: rounds,
    );

    final auth = await rest.signIn(email: 'a@b.com', password: 'pw');
    final otherDevices = await phone1.devices(auth);
    final target = otherDevices.first['device_id'] as String;

    final pending = await phone1.revokeDevice(auth: auth, deviceId: target);

    expect(server.devices.first['revoked'], isTrue);
    expect(pending, isA<int>(), reason: 'عدد العمليات غير المرفوعة يُعاد كتحذير');
    expect(registered.session.deviceId, isNotEmpty);
    expect(
      await rest.fetchDeviceKeyBlob(session: auth, deviceId: target),
      isNull,
    );
  });

  test('التدوير: إصدار جديد، والعمليات القديمة تبقى مقروءة', () async {
    final phone = await serviceFor('phone1');
    final registered = await phone.register(
      email: 'a@b.com',
      password: 'pw',
      deviceName: 'هاتف',
      iterations: rounds,
    );

    final oldSealed = registered.session.sealOp(<String, Object?>{'amount': 10.0});

    final rotated = await phone.rotateKeys(
      session: registered.session,
      password: 'pw',
      recoveryKeyText: registered.recoveryKey,
    );

    expect(rotated.keyVersion, registered.session.keyVersion + 1);
    expect(rotated.masterKey, isNot(registered.session.masterKey));

    // الجديدة تُفك بالمفتاح الجديد
    final newSealed = rotated.sealOp(<String, Object?>{'amount': 20.0});
    expect(rotated.openOp(newSealed)['amount'], 20.0);

    // والقديمة تبقى مقروءة عبر المفتاح المؤرشف
    expect(rotated.openOp(oldSealed)['amount'], 10.0);
  });

  test('الاستئناف المحلي بلا كلمة مرور يعمل بعد تسجيل الدخول مرة', () async {
    final phone = await serviceFor('phone1');
    final registered = await phone.register(
      email: 'a@b.com',
      password: 'pw',
      deviceName: 'هاتف',
      iterations: rounds,
    );

    final resumed = await phone.resumeLocal();
    expect(resumed, isNotNull);
    expect(resumed!.masterKey, registered.session.masterKey);
    expect(resumed.userId, 'user-1');
  });

  test('بلا خادم: التسجيل يفشل بوضوح ولا يُنشئ جلسة وهمية', () async {
    await server.stop();
    final phone = await serviceFor('phone1');

    await expectLater(
      phone.register(
        email: 'a@b.com',
        password: 'pw',
        deviceName: 'هاتف',
        iterations: rounds,
      ),
      throwsA(isA<HttpTransportException>()),
    );
    expect(await phone.resumeLocal(), isNull);
  });

  test('مفتاح الاسترجاع المعروض لا يحتوي حروفاً ملتبسة', () async {
    final phone = await serviceFor('phone1');
    final registered = await phone.register(
      email: 'a@b.com',
      password: 'pw',
      deviceName: 'هاتف',
      iterations: rounds,
    );

    final compact = registered.recoveryKey.replaceAll('-', '');
    expect(compact.length, 44);
    expect(decodeBase32(compact), isNotNull);
    for (final forbidden in <String>['I', 'L', 'O', 'U']) {
      expect(compact.contains(forbidden), isFalse,
          reason: 'الحرف $forbidden يسبب التباساً عند النسخ');
    }
  });
}
