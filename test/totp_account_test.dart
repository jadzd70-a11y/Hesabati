import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';
import 'support/totp.dart';

/// التحقق الثنائي TOTP — دورة كاملة مقابل خادم GoTrue محاكى يتحقق من الرموز
/// بخوارزمية RFC 6238 الحقيقية (لا رمز ثابت مكتوب في الاختبار).
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;

  const phone = '+212661554433';
  const password = 'MyDailyPass123';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_totp_');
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

  DatabaseService device(String name) => DatabaseService(p.join(dir.path, name));

  Future<({AccountService service, AccountSession session, String recoveryKey})>
      registeredDevice(String dbName) async {
    final db = device(dbName);
    final service = AccountService(rest: rest(), db: db);
    final created = await service.registerWithPhonePassword(
      phone: phone,
      password: password,
      deviceName: dbName,
      iterations: 200,
    );
    return (
      service: service,
      session: created.session,
      recoveryKey: created.recoveryKey,
    );
  }

  Future<({String factorId, String secret})> enabledTotp(
      AccountService service, AccountSession session) async {
    final enrollment = await service.enrollTotp(session);
    final session2 = await service.confirmTotp(
      session,
      factorId: enrollment.factorId,
      code: generateTotp(enrollment.secret),
    );
    expect(session2.accessToken, isNotEmpty);
    return (factorId: enrollment.factorId, secret: enrollment.secret);
  }

  test('التفعيل: QR + مفتاح احتياطي، ثم أول رمز يؤكد العامل', () async {
    final deviceA = await registeredDevice('a.db');
    final enrollment = await deviceA.service.enrollTotp(deviceA.session);

    expect(enrollment.factorId, isNotEmpty);
    expect(enrollment.uri, startsWith('otpauth://totp/'));
    expect(enrollment.secret.length, greaterThanOrEqualTo(16),
        reason: 'المفتاح الاحتياطي غير صالح');

    // قبل التأكيد: لا عوامل مؤكدة (الحساب ليس محمياً بعد).
    expect(
      await deviceA.service.verifiedTotpFactors(
        SupabaseSession(
          accessToken: deviceA.session.accessToken,
          refreshToken: '',
          userId: deviceA.session.userId,
          email: deviceA.session.email,
        ),
      ),
      isEmpty,
      reason: 'لا يجوز اعتبار الحساب محمياً قبل تأكيد الرمز',
    );

    final upgraded = await deviceA.service.confirmTotp(
      deviceA.session,
      factorId: enrollment.factorId,
      code: generateTotp(enrollment.secret),
    );
    expect(upgraded.masterKey, deviceA.session.masterKey,
        reason: 'التفعيل غيّر المفتاح الرئيسي!');

    final factors = await deviceA.service.verifiedTotpFactors(
      SupabaseSession(
        accessToken: upgraded.accessToken,
        refreshToken: '',
        userId: upgraded.userId,
        email: upgraded.email,
      ),
    );
    expect(factors, hasLength(1));
  });

  test('جهاز جديد: بلا رمز = طلب رمز، رمز خاطئ = رفض، رمز صحيح = دخول', () async {
    final deviceA = await registeredDevice('a.db');
    final enabled = await enabledTotp(deviceA.service, deviceA.session);
    await deviceA.service.db.close();

    // بلا رمز: بوابة صريحة لا خطأ عام.
    final dbB = device('b.db');
    final serviceB = AccountService(rest: rest(), db: dbB);
    await expectLater(
      serviceB.loginWithPhonePassword(
        phone: phone,
        password: password,
        deviceName: 'هاتف ب',
      ),
      throwsA(isA<TotpRequiredException>()),
    );
    expect(await serviceB.hasLinkedAccount(), isFalse,
        reason: 'فُتحت جلسة قبل تجاوز التحقق الثنائي');

    // رمز خاطئ: يرفضه الخادم، ولا جلسة.
    await expectLater(
      serviceB.loginWithPhonePassword(
        phone: phone,
        password: password,
        deviceName: 'هاتف ب',
        totpCode: '000000',
      ),
      throwsA(isA<AccountException>()),
    );
    expect(server.totpRejections, greaterThan(0),
        reason: 'الرفض لم يجرِ على الخادم');
    expect(await serviceB.hasLinkedAccount(), isFalse);

    // رمز صحيح.
    final session = await serviceB.loginWithPhonePassword(
      phone: phone,
      password: password,
      deviceName: 'هاتف ب',
      totpCode: generateTotp(enabled.secret),
    );
    expect(session.userId, deviceA.session.userId);
    expect(session.masterKey, deviceA.session.masterKey);

    // نفس الجهاز لاحقاً: موثوق، لا يُطلب الرمز (ولا عند فتح التطبيق).
    final again = await serviceB.loginWithPhonePassword(
      phone: phone,
      password: password,
      deviceName: 'هاتف ب',
    );
    expect(again.userId, session.userId);
    await dbB.close();
  });

  test('كلمة مرور خاطئة تبقى مرفوضة حتى مع رمز صحيح', () async {
    final deviceA = await registeredDevice('a.db');
    final enabled = await enabledTotp(deviceA.service, deviceA.session);
    await deviceA.service.db.close();

    final dbB = device('b.db');
    final serviceB = AccountService(rest: rest(), db: dbB);
    await expectLater(
      serviceB.loginWithPhonePassword(
        phone: phone,
        password: 'WrongPass123',
        deviceName: 'هاتف ب',
        totpCode: generateTotp(enabled.secret),
      ),
      throwsA(isA<AccountException>()),
    );
    expect(await serviceB.hasLinkedAccount(), isFalse);
    await dbB.close();
  });

  test('فقدان تطبيق المصادقة: مفتاح الاستعادة يفتح، والخطأ لا يفتح شيئاً', () async {
    final deviceA = await registeredDevice('a.db');
    await enabledTotp(deviceA.service, deviceA.session);
    await deviceA.service.db.close();

    // مفتاح استعادة خاطئ: رفض ولا جلسة.
    final dbB = device('b.db');
    final serviceB = AccountService(rest: rest(), db: dbB);
    await expectLater(
      serviceB.loginWithPhonePassword(
        phone: phone,
        password: password,
        deviceName: 'هاتف ب',
        totpRecoveryKey: 'WRONG-RECOVERY-KEY-0000',
      ),
      throwsA(isA<AccountException>()),
    );
    expect(await serviceB.hasLinkedAccount(), isFalse);

    // المفتاح الصحيح: دخول كامل بنفس المفتاح الرئيسي (E2EE لم يُضعف).
    final session = await serviceB.loginWithPhonePassword(
      phone: phone,
      password: password,
      deviceName: 'هاتف ب',
      totpRecoveryKey: deviceA.recoveryKey,
    );
    expect(session.userId, deviceA.session.userId);
    expect(session.masterKey, deviceA.session.masterKey);
    await dbB.close();
  });

  test('التعطيل: رمز خاطئ لا يعطّل، ورمز صحيح يعطّل ثم يزول الطلب', () async {
    final deviceA = await registeredDevice('a.db');
    final enabled = await enabledTotp(deviceA.service, deviceA.session);

    await expectLater(
      deviceA.service.disableTotp(deviceA.session, code: '000000'),
      throwsA(isA<AccountException>()),
    );
    expect(server.totpFactors.values.first, hasLength(1),
        reason: 'عُطّل التحقق برمز خاطئ');

    final afterDisable = await deviceA.service.disableTotp(
      deviceA.session,
      code: generateTotp(enabled.secret),
    );
    expect(afterDisable.masterKey, deviceA.session.masterKey);
    expect(server.totpFactors.values.first, isEmpty);
    await deviceA.service.db.close();

    // جهاز جديد بعد التعطيل: لا يطلب رمزاً.
    final dbB = device('b.db');
    final serviceB = AccountService(rest: rest(), db: dbB);
    final session = await serviceB.loginWithPhonePassword(
      phone: phone,
      password: password,
      deviceName: 'هاتف ب',
    );
    expect(session.userId, deviceA.session.userId);
    await dbB.close();
  });
}
