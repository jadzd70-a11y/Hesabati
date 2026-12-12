import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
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

  test('قارئ رمز الاسترجاع: رقم، أو رابط كامل، أو هاش — ورفض أي شيء آخر', () {
    final numeric = parseRecoveryInput(' 246810 ');
    expect(numeric.token, '246810');
    expect(numeric.tokenHash, isNull);

    final link = parseRecoveryInput(
      'https://ivdkenslvyvlzkggvpjq.supabase.co/auth/v1/verify'
      '?token=246810&type=recovery&redirect_to=ma.hesabati.preview%3A%2F%2Fauth-callback',
    );
    expect(link.token, '246810');
    expect(link.tokenHash, isNull);

    final hashLink = parseRecoveryInput(
      'https://x.supabase.co/auth/v1/verify?token=pkce_1234567890abcdefghij&type=recovery',
    );
    expect(hashLink.token, isNull);
    expect(hashLink.tokenHash, 'pkce_1234567890abcdefghij');

    final raw = parseRecoveryInput('abcdef1234567890abcdef1234567890abcdef12');
    expect(raw.tokenHash, isNotNull);

    final bad = parseRecoveryInput('مرحبا');
    expect(bad.token, isNull);
    expect(bad.tokenHash, isNull);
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

  test('استرجاع الكود على جهاز جديد: البريد وحده لا يفتح التشفير بلا مفتاح', () async {
    final a = await signUpOn('a.db');
    await a.db.close();

    final dbB = device('b.db');
    final svcB = AccountService(rest: rest(), db: dbB);

    await svcB.requestPasswordResetCode(email);
    expect(server.emailOtps[email], isNotNull);
    expect(server.usedRecoveryEndpoint, isTrue,
        reason: 'لم تُطلب رسالة الاسترجاع من /recover');
    expect(server.usedMagicLinkEndpoint, isFalse,
        reason: 'استُخدم مسار Magic Link (/otp) — ممنوع');

    // بلا مفتاح استرداد على جهاز لم يستخدمه: رفض صريح (لا حساب فارغ).
    await expectLater(
      svcB.resetPasswordWithEmailCode(
        email: email,
        code: '246810',
        newPassword: 'NewStrongPass1',
        deviceName: 'هاتف ب',
      ),
      throwsA(isA<AccountException>().having(
        (e) => e.message,
        'message',
        contains('مفتاح الاسترداد'),
      )),
    );

    // رمز خاطئ أيضاً مرفوض.
    await svcB.requestPasswordResetCode(email);
    await expectLater(
      svcB.resetPasswordWithEmailCode(
        email: email,
        code: '000000',
        newPassword: 'NewStrongPass1',
        deviceName: 'هاتف ب',
      ),
      throwsA(isA<AccountException>()),
    );

    // بالمفتاح الصحيح: كود جديد + نفس المفتاح الرئيسي + نفس البيانات.
    await svcB.requestPasswordResetCode(email);
    final session = await svcB.resetPasswordWithEmailCode(
      email: email,
      code: '246810',
      newPassword: 'NewStrongPass1',
      deviceName: 'هاتف ب',
      recoveryKey: a.recovery,
    );
    expect(session.userId, a.session.userId);
    expect(session.masterKey, a.session.masterKey,
        reason: 'تغيير الكود أفقد مفتاح التشفير');

    // إعادة استعمال نفس الرمز مرفوضة (الرمز يُستهلك مرة واحدة).
    await expectLater(
      AccountService(rest: rest(), db: device('reuse.db')).resetPasswordWithEmailCode(
        email: email,
        code: '246810',
        newPassword: 'AnotherStrong1',
        deviceName: 'هاتف إعادة',
      ),
      throwsA(isA<AccountException>()),
    );
    await device('reuse.db').close();

    // الكود القديم لم يعد يعمل، والجديد يعمل.
    await expectLater(
      svcB.loginWithEmailPassword(
        email: email,
        password: password,
        deviceName: 'هاتف ب',
      ),
      throwsA(isA<AccountException>()),
    );
    final relogin = await AccountService(rest: rest(), db: device('c.db'))
        .loginWithEmailPassword(
      email: email,
      password: 'NewStrongPass1',
      deviceName: 'هاتف ج',
    );
    expect(relogin.masterKey, a.session.masterKey);
    await dbB.close();
    await device('c.db').close();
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
