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

  test('لصق رابط رسالة Supabase (بلا فتح تلقائي) يفتح جلسة استرجاع حقيقية', () async {
    final a = await signUpOn('a.db');
    final token = server.addRecoveryLinkToken(email);
    final verifyUrl = Uri.parse(
      '${server.url}/auth/v1/verify?token=$token&type=recovery'
      '&redirect_to=ma.hesabati.preview%3A%2F%2Fauth-callback',
    );

    // قراءة الرابط: رابط رسالة (verify) وليس رابط العودة للتطبيق.
    expect(RecoveryLink.isRecovery(verifyUrl), isFalse);
    final parsedToken = RecoveryLink.verifyToken(verifyUrl);
    expect(parsedToken, token);

    // رمز رقمي قصير لا يُقبل كلصق رابط.
    expect(
      RecoveryLink.verifyToken(
        Uri.parse('https://x.supabase.co/auth/v1/verify?token=12345678&type=recovery'),
      ),
      isNull,
    );

    final session = await rest().verifyTokenHash(
      tokenHash: parsedToken!,
      type: 'recovery',
    );
    expect(session.userId, a.session.userId);
    expect(session.email, email);

    // الجلسة المستخرجة من الرابط تكفي لتغيير الكود على نفس الجهاز.
    final recovered = await AccountService(rest: rest(), db: a.db)
        .completeRecoveryWithSession(
      auth: session,
      newPassword: 'PasteLinkPass1',
      deviceName: 'هاتف أ',
    );
    expect(recovered.userId, a.session.userId);
    expect(recovered.masterKey, a.session.masterKey);

    final relogin = await AccountService(rest: rest(), db: device('z.db'))
        .loginWithEmailPassword(
      email: email,
      password: 'PasteLinkPass1',
      deviceName: 'هاتف ز',
    );
    expect(relogin.masterKey, a.session.masterKey);

    // نفس الرمز لا يُستخدم مرتين.
    await expectLater(
      rest().verifyTokenHash(tokenHash: parsedToken, type: 'recovery'),
      throwsA(isA<HttpTransportException>()),
    );

    await device('z.db').close();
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

  test('استرجاع بالرابط بلا مفتاح استرداد: يفتح مفتاح الجهاز، يحفظ كل البيانات، ونفس masterKey', () async {
    final a = await signUpOn('a.db');
    // بيانات حقيقية داخل قاعدة الحساب قبل التغيير (محل + بيت + بنك + تحويل).
    final dbA = await a.db.database;
    await dbA.insert('openings', <String, Object?>{'box': 'cash', 'amount': 1200});
    await dbA.insert('openings', <String, Object?>{'box': 'bank', 'amount': 4000});
    await dbA.insert('transfers', <String, Object?>{
      'kind': 'home_to_bank',
      'date': '2026-12-01',
      'amount': 300,
      'note': 'إيداع',
      'created_at': '2026-12-01T10:00:00Z',
    });
    await dbA.insert('transfers', <String, Object?>{
      'kind': 'bank_to_home',
      'date': '2026-12-02',
      'amount': 50,
      'note': 'سحب',
      'created_at': '2026-12-02T10:00:00Z',
    });
    await dbA.insert('shop_days', <String, Object?>{
      'date': '2026-12-02',
      'lacis': 60.0,
      'worker': 15.0,
      'daily_profit': 240.0,
      'created_at': '2026-12-02T21:00:00Z',
    });
    Future<String> snapshot() async {
      final rows = <String>[];
      for (final t in <String>['openings', 'transfers', 'shop_days']) {
        final r = await dbA.rawQuery('SELECT COUNT(*) AS c FROM $t');
        rows.add('$t=${r.first['c']}');
      }
      final sums = await dbA.rawQuery('SELECT SUM(amount) AS s FROM openings');
      rows.add('openings_sum=${sums.first['s']}');
      return rows.join(',');
    }

    final before = await snapshot();
    expect(before, 'openings=2,transfers=2,shop_days=1,openings_sum=5200.0');

    // 1) طلب الرابط: /recover فقط، بلا /otp ولا /verify.
    await a.svc.requestPasswordResetLink(email);
    expect(server.usedRecoveryEndpoint, isTrue);
    expect(server.usedMagicLinkEndpoint, isFalse);

    // 2) جلسة الرابط (هنا من signIn لأننا لا نقرأ البريد في الاختبار).
    final linkSession = await rest().signIn(email: email, password: password);
    final keyringBefore = await rest().fetchKeyring(linkSession);

    // 3) جهاز آخر لا يملك غلاف الجهاز ⇒ رفض صريح بلا أي تغيير.
    final otherDevice = AccountService(rest: rest(), db: device('other.db'));
    await expectLater(
      otherDevice.completeRecoveryWithSession(
        auth: linkSession,
        newPassword: 'NewStrongPass1',
        deviceName: 'جهاز آخر',
      ),
      throwsA(isA<AccountException>()),
    );
    expect(await rest().fetchKeyring(linkSession), keyringBefore,
        reason: 'تغيّرت حزمة المفاتيح رغم الرفض');
    final stillOld = await rest().signIn(email: email, password: password);
    expect(stillOld.userId, a.session.userId);

    // 4) على نفس الجهاز: بلا مفتاح استرداد إطلاقاً — يفتح بغلاف الجهاز.
    final sameDevice = AccountService(rest: rest(), db: a.db);
    final session = await sameDevice.completeRecoveryWithSession(
      auth: linkSession,
      newPassword: 'NewStrongPass1',
      deviceName: 'هاتف أ',
    );
    expect(session.userId, a.session.userId, reason: 'تغيّر user_id');
    expect(session.masterKey, a.session.masterKey,
        reason: 'تغيير الكود أفقد مفتاح التشفير (masterKey جديد)');

    // 5) البيانات المحلية كما هي بالضبط، والمفتاح نفسه يفتحها.
    expect(await snapshot(), before, reason: 'تغيّرت بيانات الحساب المحلي');
    final rowsQuery = await dbA.rawQuery('SELECT COUNT(*) AS c FROM transfers');
    expect((rowsQuery.first['c'] as num).toInt(), 2);

    // 6) الكود القديم مرفوض، والجديد يعمل ويعطي نفس masterKey.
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
    expect(fresh.userId, a.session.userId);
    expect(fresh.masterKey, a.session.masterKey);

    // 7) لا مسار OTP إطلاقاً.
    expect(
      server.requestLog.where((line) => line.contains('/auth/v1/verify')),
      isEmpty,
    );
    expect(
      server.requestLog.where((line) => line.contains('/auth/v1/otp')),
      isEmpty,
    );

    await device('c.db').close();
    await device('other.db').close();
  });

  test('حزمة مفاتيح غائبة: لا يُنشأ masterKey جديد ولا يتغيّر الكود', () async {
    final a = await signUpOn('a.db');
    // نحذف حزمة المفاتيح من الخادم الوهمي لنجعل الحالة «لا مفاتيح».
    server.keyrings.clear();
    final linkSession = await rest().signIn(email: email, password: password);
    final svc = AccountService(rest: rest(), db: a.db);
    await expectLater(
      svc.completeRecoveryWithSession(
        auth: linkSession,
        newPassword: 'NewStrongPass1',
        deviceName: 'هاتف أ',
      ),
      throwsA(isA<AccountException>()),
    );
    expect(server.keyrings, isEmpty, reason: 'أُنشئت مفاتيح رغم الرفض');
    final mid = await rest().signIn(email: email, password: password);
    expect(mid.userId, a.session.userId);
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
