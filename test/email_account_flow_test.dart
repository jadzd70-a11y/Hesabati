import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/recovery_link.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// الواجهة البسيطة: بريد + كود سري، واسترجاع الكود برمز بريد.
///
/// يتحقق من: التسجيل، منع تكرار البريد، الدخول، الكود الخاطئ، تذكّر الجلسة،
/// تطلب تأكيد البريد، واسترجاع الكود على جهاز جديد (بمفتاح الاسترداد) مع
/// الحفاظ على نفس مفتاح التشفير.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;

  const email = 'youssef@example.com';
  const password = 'StrongPass123';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_email_');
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

  Future<({AccountService svc, DatabaseService db, AccountSession session, String? recovery})>
      signUpOn(String dbName) async {
    final db = device(dbName);
    final svc = AccountService(rest: rest(), db: db);
    final created = await svc.registerWithEmailPassword(
      email: email,
      password: password,
      fullName: 'يوسف الإدريسي',
      deviceName: dbName,
      iterations: 200,
    );
    return (
      svc: svc,
      db: db,
      session: created.session!,
      recovery: created.recoveryKey,
    );
  }

  /// يبني رابط Deep Link حقيقياً كما يعيده Supabase (Implicit).
  String recoveryLink({String type = 'recovery', String errorCode = ''}) {
    final header = base64Url.encode(utf8.encode('{"alg":"none"}')).replaceAll('=', '');
    final payload = base64Url
        .encode(utf8.encode(jsonEncode(<String, Object?>{
          'sub': 'user-1',
          'email': email,
          'aud': 'authenticated',
        })))
        .replaceAll('=', '');
    final jwt = '$header.$payload.sig';
    final params = errorCode.isEmpty
        ? 'access_token=$jwt&refresh_token=refresh-1&type=$type&expires_in=3600'
        : 'error=$errorCode&error_description=Invalid+or+has+expired&type=$type';
    return 'ma.hesabati.preview://auth-callback#$params';
  }

  test('رابط الاسترجاع: يُقرأ ويُبنى منه الجلسة، ويُرفض غير الاسترجاع والمنتهي', () {
    final uri = Uri.parse(recoveryLink());
    expect(RecoveryLink.isRecovery(uri), isTrue);
    final session = RecoveryLink.sessionFrom(uri);
    expect(session.userId, 'user-1');
    expect(session.email, email);
    expect(session.refreshToken, 'refresh-1');
    expect(session.accessToken, isNotEmpty);

    // رابط تأكيد التسجيل ليس استرجاعاً.
    expect(RecoveryLink.isRecovery(Uri.parse(recoveryLink(type: 'signup'))), isFalse);

    // رابط منتهي: رسالة صريحة بلا رموز.
    final expired = Uri.parse(recoveryLink(errorCode: 'otp_expired'));
    expect(RecoveryLink.isRecovery(expired), isTrue);
    expect(
      () => RecoveryLink.sessionFrom(expired),
      throwsA(isA<AccountException>().having(
        (e) => e.message,
        'message',
        contains('انتهت صلاحية'),
      )),
    );

    // رابط بلا رموز.
    expect(
      () => RecoveryLink.sessionFrom(Uri.parse('ma.hesabati.preview://auth-callback')),
      throwsA(isA<AccountException>()),
    );
  });

  test('تسجيل بالبريد: جلسة + رفع المفاتيح + منع تكرار البريد', () async {
    final a = await signUpOn('a.db');
    expect(a.session.userId, isNotEmpty);
    expect(a.recovery, isNotNull);
    expect(server.keyrings, hasLength(1), reason: 'لم تُرفع حزمة المفاتيح');
    expect(server.userMetadata[email]?['full_name'], 'يوسف الإدريسي');

    final db2 = device('dup.db');
    final svc2 = AccountService(rest: rest(), db: db2);
    await expectLater(
      svc2.registerWithEmailPassword(
        email: email,
        password: 'AnotherPass123',
        fullName: 'اسم آخر',
        deviceName: 'هاتف آخر',
        iterations: 200,
      ),
      throwsA(isA<AccountException>().having(
        (e) => e.message,
        'message',
        contains('مسجّل بالفعل'),
      )),
    );
    expect(server.usersByEmail, hasLength(1), reason: 'أُنشئ حساب ثانٍ بنفس البريد');
    await a.db.close();
    await db2.close();
  });

  test('دخول من جهاز جديد: نفس الحساب ونفس المفتاح، والكود الخاطئ مرفوض', () async {
    final a = await signUpOn('a.db');
    await a.db.close();

    final dbB = device('b.db');
    final svcB = AccountService(rest: rest(), db: dbB);
    await expectLater(
      svcB.loginWithEmailPassword(
        email: email,
        password: 'WrongPass123',
        deviceName: 'هاتف ب',
      ),
      throwsA(isA<AccountException>()),
    );
    expect(await svcB.hasLinkedAccount(), isFalse);

    final session = await svcB.loginWithEmailPassword(
      email: email,
      password: password,
      deviceName: 'هاتف ب',
    );
    expect(session.userId, a.session.userId);
    expect(session.masterKey, a.session.masterKey, reason: 'المفتاح لم يُستعد');
    expect(session.deviceId, isNot(a.session.deviceId));

    // الجهاز صار موثوقاً: الدخول التالي يفتح بلا أي شيء إضافي.
    final again = await svcB.loginWithEmailPassword(
      email: email,
      password: password,
      deviceName: 'هاتف ب',
    );
    expect(again.userId, session.userId);
    await dbB.close();
  });

  test('الاسترجاع بالرابط: بلا مفتاح استرداد لا يُلمس شيء، وبالمفتاح يبقى نفس masterKey', () async {
    final a = await signUpOn('a.db');
    await a.db.close();

    // 1) طلب الرابط: /recover فقط — لا /otp ولا رمز رقمي.
    final svcB = AccountService(rest: rest(), db: device('b.db'));
    await svcB.requestPasswordResetLink(email);
    expect(server.usedRecoveryEndpoint, isTrue);
    expect(server.usedMagicLinkEndpoint, isFalse);

    // 2) جلسة الرابط (هنا من signIn لأننا لا نقرأ البريد في الاختبار).
    final linkSession = await rest().signIn(email: email, password: password);
    final before = await rest().fetchKeyring(linkSession);

    // بلا مفتاح استرداد على جهاز جديد: رفض صريح ولا تغيير في أي شيء.
    await expectLater(
      svcB.completeRecoveryWithSession(
        auth: linkSession,
        newPassword: 'NewStrongPass1',
        deviceName: 'هاتف ب',
      ),
      throwsA(isA<AccountException>().having(
        (e) => e.message,
        'message',
        contains('مفتاح الاسترداد'),
      )),
    );
    final afterRefusal = await rest().fetchKeyring(linkSession);
    expect(afterRefusal, before, reason: 'تغيّرت حزمة المفاتيح رغم الرفض');
    // الكود القديم ما زال يعمل بعد الرفض.
    final stillOld = await rest().signIn(email: email, password: password);
    expect(stillOld.userId, a.session.userId);

    // مفتاح استرداد خاطئ: رفض أيضاً بلا أي تغيير.
    await expectLater(
      svcB.completeRecoveryWithSession(
        auth: linkSession,
        newPassword: 'NewStrongPass1',
        deviceName: 'هاتف ب',
        recoveryKey: 'AAAA-BBBB-CCCC-DDDD-EEEE-FFFF-GG',
      ),
      throwsA(isA<AccountException>()),
    );
    expect(await rest().fetchKeyring(linkSession), before);

    // 3) بالمفتاح الصحيح: نفس user_id ونفس masterKey، والكود الجديد يعمل.
    final session = await svcB.completeRecoveryWithSession(
      auth: linkSession,
      newPassword: 'NewStrongPass1',
      deviceName: 'هاتف ب',
      recoveryKey: a.recovery,
    );
    expect(session.userId, a.session.userId);
    expect(session.masterKey, a.session.masterKey,
        reason: 'تغيير الكود أفقد مفتاح التشفير');

    // الكود القديم رُفض، والجديد يعمل ويحمل نفس المفتاح.
    await expectLater(
      rest().signIn(email: email, password: password),
      throwsA(isA<HttpTransportException>()),
    );
    final fresh = await AccountService(rest: rest(), db: device('c.db'))
        .loginWithEmailPassword(
      email: email,
      password: 'NewStrongPass1',
      deviceName: 'هاتف ج',
    );
    expect(fresh.masterKey, a.session.masterKey);
    expect(fresh.freshRecoveryKey, isNull);

    // لا يُستدعى /verify في مسار الرابط إطلاقاً.
    expect(
      server.requestLog.where((line) => line.contains('/auth/v1/verify')),
      isEmpty,
      reason: 'استُخدم مسار OTP/verify رغم أن المسار رابط فقط',
    );

    await device('c.db').close();
    await device('b.db').close();
  });

  test('مشروع يطلب تأكيد البريد: لا مفتاح قبل التأكيد، وأول دخول بعد التأكيد ينشئ المفاتيح', () async {
    server.requireEmailConfirmation = true;
    final db = device('a.db');
    final svc = AccountService(rest: rest(), db: db);
    final result = await svc.registerWithEmailPassword(
      email: email,
      password: password,
      fullName: 'يوسف',
      deviceName: 'هاتف',
      iterations: 200,
    );
    expect(result.needsEmailConfirmation, isTrue);
    expect(result.session, isNull);
    expect(server.keyrings, isEmpty, reason: 'أُنشئ مفتاح قبل تأكيد البريد');

    // قبل التأكيد: الدخول مرفوض برمز GoTrue الصريح (email_not_confirmed).
    await expectLater(
      svc.loginWithEmailPassword(
        email: email,
        password: password,
        deviceName: 'هاتف',
      ),
      throwsA(isA<AccountException>().having(
        (e) => e.message,
        'message',
        allOf(contains('لم يُؤكَّد'), contains('email_not_confirmed')),
      )),
    );
    expect(server.keyrings, isEmpty, reason: 'أُنشئ مفتاح رغم أن البريد غير مؤكد');

    // بعد ضغط رابط التأكيد: أول دخول ينشئ المفاتيح ويعرض مفتاح الاسترداد مرة واحدة.
    server.confirmEmail(email);
    final first = await svc.loginWithEmailPassword(
      email: email,
      password: password,
      deviceName: 'هاتف',
    );
    expect(first.userId, isNotEmpty);
    expect(first.freshRecoveryKey, isNotNull, reason: 'لم يُعرض مفتاح الاسترداد');
    expect(server.keyrings, hasLength(1), reason: 'لم تُرفع حزمة المفاتيح بعد التأكيد');

    // الدخول الثاني: لا مفتاح جديد، ونفس المفتاح الرئيسي.
    final second = await AccountService(rest: rest(), db: device('b.db'))
        .loginWithEmailPassword(
      email: email,
      password: password,
      deviceName: 'هاتف ب',
    );
    expect(second.freshRecoveryKey, isNull);
    expect(second.masterKey, first.masterKey);
    await device('b.db').close();
    await db.close();
  });
}
