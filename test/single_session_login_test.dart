import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/identity.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';
import 'support/totp.dart';

/// إصلاح A: **نداء `POST /auth/v1/token` واحد لكل دخول** — لا جلستان على
/// الخادم لكل عملية دخول.
///
/// قبل الإصلاح كانت شاشة الدخول تُنفّذ نداء تحقق مسبق (`rest.signIn`) ثم
/// يُنفّذ `AccountService` نداءً ثانياً بكلمة المرور نفسها، فتُنشأ جلستان
/// حقيقيتان على الخادم وتُهمل الأولى (لا يُخزَّن رمز تجديدها ⇒ لا يمكن سحبها
/// لاحقاً). على مشروعنا الحقيقي تراكمت 8 جلسات من 4 عمليات دخول/تسجيل.
///
/// هنا نُثبت — بعدّ النداءات كما يراها الخادم — أن المسار الجديد يُعيد استخدام
/// الجلسة المسبقة: واحد `token` فقط، ونفس الحساب، ونفس المفتاح الرئيسي،
/// ودون أي إعادة لفّ للمفاتيح على الخادم.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;
  late SupabaseRestClient rest;

  const rounds = 600; // تسريع KDF داخل الاختبار فقط
  const email = 'owner@hesabati.test';
  const password = 'كلمة-قوية-1';
  const phone = '+212661554433';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_single_session_');
    server = FakeSupabase()
      ..userId = 'user-1'
      ..strictUsers = true;
    await server.start();
    rest = SupabaseRestClient(
      config: SupabaseConfig(url: server.url, anonKey: 'anon'),
      timeout: const Duration(seconds: 5),
    );
  });

  tearDown(() async {
    await server.stop();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  DatabaseService device(String name) =>
      DatabaseService(p.join(dir.path, '$name.db'));

  Future<AccountService> serviceOn(String name) async {
    final db = device(name);
    await db.database;
    return AccountService(rest: rest, db: db);
  }

  /// عدّ نداءات الدخول كما يراها الخادم (وليس كما نتمنّى).
  int tokenCalls() =>
      server.requestLog.where((line) => line == 'POST /auth/v1/token').length;

  int keyringWrites() => server.requestLog
      .where((line) => line == 'POST /rest/v1/keyrings')
      .length;

  test('الدخول بالبريد مع جلسة تحقق مسبقة: نداء token واحد ونفس المفتاح', () async {
    final phoneA = await serviceOn('a');
    final registered = await phoneA.register(
      email: email,
      password: password,
      deviceName: 'هاتف أ',
      iterations: rounds,
    );
    await phoneA.db.close();

    final keyringOnServer = jsonEncode(server.keyrings);
    expect(server.devices, hasLength(1));

    // ما تفعله الشاشة الآن بالضبط: تحقق مسبق واحد، ثم دخول يمرّر الجلسة.
    final phoneB = await serviceOn('b');
    server.requestLog.clear();

    final pre = await rest.signIn(email: email, password: password);
    expect(tokenCalls(), 1, reason: 'التحقق المسبق وحده');

    final session = await phoneB.loginWithEmailPassword(
      email: email,
      password: password,
      deviceName: 'هاتف ب',
      preAuth: pre,
    );

    expect(tokenCalls(), 1,
        reason: 'الدخول نفّذ نداء token ثانياً ⇒ جلستان على الخادم');
    expect(session.userId, registered.session.userId,
        reason: 'تغيّر معرّف الحساب');
    expect(session.masterKey, registered.session.masterKey,
        reason: 'تغيّر المفتاح الرئيسي — E2EE يجب أن يبقى كما هو');
    expect(jsonEncode(server.keyrings), keyringOnServer,
        reason: 'أُعيد لفّ المفاتيح على الخادم');
    expect(keyringWrites(), 0, reason: 'لا يجوز أي كتابة على keyrings');
    expect(server.devices, hasLength(2), reason: 'الجهاز الجديد يُسجّل مرة واحدة');
    expect(
      server.devices.map((d) => d['device_id']).toSet(),
      hasLength(2),
      reason: 'صفّا الجهاز يجب أن يكونا مختلفين',
    );

    await phoneB.db.close();
  });

  test('الدخول بالبريد بلا جلسة مسبقة: نداء token واحد أيضاً', () async {
    final phoneA = await serviceOn('a');
    final registered = await phoneA.register(
      email: email,
      password: password,
      deviceName: 'هاتف أ',
      iterations: rounds,
    );
    await phoneA.db.close();

    final phoneB = await serviceOn('b');
    server.requestLog.clear();

    final session = await phoneB.loginWithEmailPassword(
      email: email,
      password: password,
      deviceName: 'هاتف ب',
    );

    expect(tokenCalls(), 1, reason: 'الدخول بلا جلسة مسبقة: نداء واحد فقط');
    expect(session.masterKey, registered.session.masterKey);
    expect(keyringWrites(), 0);

    await phoneB.db.close();
  });

  test('جلسة مسبقة لهوية أخرى لا تُستخدم (لا دخول بحساب غير صاحبه)', () async {
    final phoneA = await serviceOn('a');
    final registered = await phoneA.register(
      email: email,
      password: password,
      deviceName: 'هاتف أ',
      iterations: rounds,
    );
    await phoneA.db.close();

    final phoneB = await serviceOn('b');
    server.requestLog.clear();

    final intruder = const SupabaseSession(
      accessToken: 'token-of-another-account',
      refreshToken: 'refresh-of-another-account',
      userId: 'other-user',
      email: 'someone-else@hesabati.test',
    );

    final session = await phoneB.loginWithEmailPassword(
      email: email,
      password: password,
      deviceName: 'هاتف ب',
      preAuth: intruder,
    );

    expect(session.userId, registered.session.userId);
    expect(tokenCalls(), 1,
        reason: 'جلسة هوية أخرى تُتجاهل ويُعاد الدخول الحقيقي مرة واحدة');

    await phoneB.db.close();
  });

  test('الاسترجاع بالهاتف مع TOTP: جلسة AAL2 ونداء token واحد', () async {
    final deviceA = await serviceOn('a');
    final created = await deviceA.registerWithPhonePassword(
      phone: phone,
      password: password,
      deviceName: 'هاتف أ',
      iterations: rounds,
    );

    // تفعيل TOTP على الجهاز الأول (نفس مسار الإنتاج).
    final enrollment = await deviceA.enrollTotp(created.session);
    final upgraded = await deviceA.confirmTotp(
      created.session,
      factorId: enrollment.factorId,
      code: generateTotp(enrollment.secret),
    );
    expect(upgraded.accessToken, isNotEmpty);
    await deviceA.db.close();

    final keyringOnServer = jsonEncode(server.keyrings);
    final accountEmail = CloudIdentity.phoneAccountEmail(phone);

    // هاتف جديد: تحقق مسبق (كالشاشة) ثم دخول مع رمز TOTP.
    final deviceB = await serviceOn('b');
    server.requestLog.clear();

    final pre = await rest.signIn(email: accountEmail, password: password);
    expect(tokenCalls(), 1, reason: 'التحقق المسبق وحده');

    final session = await deviceB.loginWithPhonePassword(
      phone: phone,
      password: password,
      deviceName: 'هاتف ب',
      totpCode: generateTotp(enrollment.secret),
      preAuth: pre,
    );

    expect(tokenCalls(), 1,
        reason: 'الدخول بعد TOTP أعاد نداء token ثانياً');
    expect(session.accessToken, 'token-aal2-$accountEmail',
        reason: 'لم تُستخدم جلسة AAL2 العائدة من factors/verify');
    expect(session.userId, created.session.userId);
    expect(session.masterKey, created.session.masterKey,
        reason: 'TOTP غيّر المفتاح الرئيسي');
    expect(jsonEncode(server.keyrings), keyringOnServer,
        reason: 'أُعيد لفّ المفاتيح أثناء التحقق الثنائي');

    await deviceB.db.close();
  });
}
