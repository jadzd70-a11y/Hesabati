/// اختبار **حقيقي** على مشروع Supabase الفعلي.
///
/// يُشغَّل فقط عندما تكون `SUPABASE_URL` و`SUPABASE_ANON_KEY` موجودتين في البيئة
/// (GitHub Secrets داخل CI). بلا أسرار يُتخطّى بصمت ولا يُسقط بقية الاختبارات.
///
/// لا يطبع أي سرّ: الرسائل تحتوي حالة فقط، والقيم تبقى في الذاكرة.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/identity.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/recovery_link.dart';
import 'package:hesabati/sync/sync_coordinator.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/totp.dart';

SupabaseSession _rawSession(AccountSession s) => SupabaseSession(
      accessToken: s.accessToken,
      refreshToken: '',
      userId: s.userId,
      email: s.email,
    );

String? _env(String key) {
  final value = Platform.environment[key];
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}


/// قراءة JSON من نقطة عامة (بلا أسرار في الرسائل).
Future<Map<String, Object?>> _getJson(String url, String apiKey) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(Uri.parse(url));
    request.headers.set('apikey', apiKey);
    request.headers.set('Accept', 'application/json');
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpTransportException(response.statusCode, body);
    }
    return (jsonDecode(body) as Map).cast<String, Object?>();
  } finally {
    client.close(force: true);
  }
}

void main() {
  final url = _env('SUPABASE_URL');
  final anonKey = _env('SUPABASE_ANON_KEY');
  final missing = (url == null || anonKey == null)
      ? 'SUPABASE_URL / SUPABASE_ANON_KEY غير مضبوطة في البيئة'
      : null;

  final rest = missing == null
      ? SupabaseRestClient(config: SupabaseConfig(url: url!, anonKey: anonKey!))
      : null;

  final stamp =
      '${DateTime.now().millisecondsSinceEpoch}${Random().nextInt(9999)}';
  // نطاق قابل للتهيئة: Supabase يرفض example.com صراحةً (email_address_invalid).
  final domain = _env('LIVE_TEST_EMAIL_DOMAIN') ?? 'hesabati.app';
  final emailA = 'hesabati.a.$stamp@$domain';
  final emailB = 'hesabati.b.$stamp@$domain';
  const password = 'Hesabati-Live-2027!';

  SupabaseSession? sessionA;
  SupabaseSession? sessionB;

  test('0) تشخيص إعدادات المصادقة في المشروع', () async {
    final settings = await _getJson('${url!.replaceAll(RegExp(r'/+$'), '')}/auth/v1/settings', anonKey!);

    final external = (settings['external'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
    final emailEnabled = external['email'] == true;
    final autoconfirm = settings['mailer_autoconfirm'] == true;
    final signupDisabled = settings['disable_signup'] == true;

    // تقرير بلا أي سرّ — حالة فقط.
    // ignore: avoid_print
    final phoneProvider = external['phone'] == true;
    final smsTwilioConfigured =
        settings['sms_twilio_account_sid'] != null &&
            '${settings['sms_twilio_account_sid']}'.isNotEmpty;
    // حالة فقط — لا قيم ولا أسرار.
    final smtpConfigured = settings['smtp_host'] != null &&
        '${settings['smtp_host']}'.isNotEmpty;
    print('AUTH SETTINGS: email_provider=$emailEnabled '
        'autoconfirm=$autoconfirm signup_disabled=$signupDisabled '
        'smtp_configured=$smtpConfigured '
        'phone_provider=$phoneProvider sms_twilio_configured=$smsTwilioConfigured');

    if (!emailEnabled) {
      fail(
        'مزوّد البريد الإلكتروني معطّل في مشروعك (email_provider_disabled). '
        'الحل: Supabase → Authentication → Sign In / Providers → Email → فعّل المزوّد '
        '(Enable Email Provider) وأوقف "Confirm email" ثم Save.',
      );
    }
    // autoconfirm=false يعني «تأكيد البريد مفعّل»: حالة مشروعة (مطلوبة أمنياً)
    // لكنها تحتاج SMTP ليصل البريد. لا نُسقط البوابة، نُعلن الحالة بصراحة.
    if (!autoconfirm) {
      // ignore: avoid_print
      print('AUTH SETTINGS: confirmation required — needs SMTP for delivery; '
          'email signup test will fail until SMTP is configured');
    }
    expect(emailEnabled, isTrue);
  }, skip: missing);

  test('1) صيغة المفتاح: مفتاح عام فقط، وليس مفتاحاً سرياً', () {
    // لا نطبع القيمة إطلاقاً — فقط التصنيف.
    expect(anonKey!.startsWith('sb_secret_'), isFalse,
        reason: 'مفتاح سري لا يجوز وضعه في تطبيق');
    final isPublishable = anonKey.startsWith('sb_publishable_');
    final isLegacyJwt = anonKey.startsWith('eyJ');
    expect(isPublishable || isLegacyJwt, isTrue,
        reason: 'صيغة المفتاح غير معروفة (المتوقع sb_publishable_ أو JWT قديم)');
  }, skip: missing);

  Future<SupabaseSession> signUpOrSignIn(String email) async {
    try {
      return await rest!.signUp(email: email, password: password);
    } on HttpTransportException catch (e) {
      // الحساب قد يكون أُنشئ فعلاً لكن الجلسة لم تُمنح (تأكيد البريد مفعّل).
      try {
        return await rest!.signIn(email: email, password: password);
      } on HttpTransportException catch (inner) {
        fail(
          'تعذر إنشاء جلسة حقيقية. '
          'على الأرجح "Confirm email" مفعّل في مشروعك، فالحساب يُنشأ بلا جلسة. '
          'الحل: Supabase → Authentication → Sign In / Providers → Email → '
          'أوقف "Confirm email" ثم أعد التشغيل. '
          'signup=${e.statusCode}:${e.message} | signin=${inner.statusCode}:${inner.message}',
        );
      }
    }
  }

  test('2) اتصال حقيقي: تسجيل ودخول حسابين', () async {
    sessionA = await signUpOrSignIn(emailA);
    expect(sessionA!.accessToken, isNotEmpty);
    expect(sessionA!.userId, isNotEmpty);

    sessionB = await signUpOrSignIn(emailB);
    expect(sessionB!.accessToken, isNotEmpty);

    expect(sessionA!.userId, isNot(sessionB!.userId));
  }, skip: missing);

  test('3) عزل RLS: المستخدم الثاني لا يرى بيانات الأول', () async {
    final a = sessionA!;
    final b = sessionB!;

    // أ: حزمة مفاتيح + عملية مشفّرة + جهاز
    final keys = Keyring.createAccountKeys(
      password: password,
      recoveryKeyText: Keyring.generateRecoveryKey().$1,
      userId: a.userId,
      iterations: 100,
    );
    await rest!.upsertKeyring(session: a, keyring: keys.keys.toJson());
    await rest.pushOps(session: a, rows: <Map<String, Object?>>[
      <String, Object?>{
        'op_id': 'live-op-$stamp-a',
        'device_id': 'dev-a',
        'hlc': '0000000${stamp.substring(0, 7)}:000000:dev-a',
        'ciphertext': 'ciphertext-placeholder-a',
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
    ]);
    await rest.registerDevice(
      session: a,
      deviceId: 'dev-live-a-$stamp',
      deviceName: 'جهاز الاختبار أ',
      wrappedMasterKey: 'blob-a',
    );

    // ب: لا يرى حزمة مفاتيح أ، ولا عملياته، ولا أجهزته
    expect(await rest.fetchKeyring(b), isNull, reason: 'حزمة مفاتيح مستخدم آخر ظاهرة');

    final bOps = await rest.pullOps(session: b);
    expect(bOps, isEmpty, reason: 'عمليات مستخدم آخر ظاهرة للمستخدم ب');

    final bDevices = await rest.listDevices(b);
    expect(bDevices, isEmpty, reason: 'أجهزة مستخدم آخر ظاهرة');

    // وأ يرى بياناته هو
    final aOps = await rest.pullOps(session: a);
    expect(aOps.map((o) => o['op_id']), contains('live-op-$stamp-a'));
    expect(await rest.fetchKeyring(a), isNotNull);
  }, skip: missing);

  /// طلب REST خام بالتوكن الحقيقي — لإثبات ما يفعله الخادم بالضبط.
  Future<(int, String)> _rawRest({
    required String method,
    required String path,
    required SupabaseSession session,
    Object? body,
  }) async {
    final client = HttpClient();
    try {
      final base = (_env('SUPABASE_URL') ?? '').replaceAll(RegExp(r'/+$'), '');
      final request = await client.openUrl(method, Uri.parse('$base/rest/v1$path'));
      request.headers.set('apikey', anonKey!);
      if (session.accessToken.isNotEmpty) {
        request.headers.set('Authorization', 'Bearer ${session.accessToken}');
      }
      request.headers.set('Content-Type', 'application/json');
      request.headers.set('Prefer', 'return=representation');
      if (body != null) request.write(jsonEncode(body));
      final response = await request.close();
      final text = await response.transform(utf8.decoder).join();
      return (response.statusCode, text);
    } finally {
      client.close(force: true);
    }
  }

  test('3b) عزل التعديل والحذف: B لا يغيّر ولا يحذف صفوف A', () async {
    final a = sessionA!;
    final b = sessionB!;

    final before = await rest!.fetchKeyring(a);
    expect(before, isNotNull);

    final patch = await _rawRest(
      method: 'PATCH',
      path: '/keyrings?user_id=eq.${a.userId}',
      session: b,
      body: <String, Object?>{'iterations': 999},
    );
    expect(patch.$1, anyOf(200, 204, 403),
        reason: 'رد غير متوقع لمحاولة تعديل صف الغير (${patch.$1})');
    if (patch.$1 == 200) {
      expect(patch.$2.trim(), anyOf('[]', ''),
          reason: 'الحساب B عدّل صفوف الحساب A');
    }

    final after = await rest.fetchKeyring(a);
    expect(after!['iterations'], before!['iterations'],
        reason: 'قيمة iterations تغيّرت بعد محاولة B');

    final del = await _rawRest(
      method: 'DELETE',
      path: '/ops?user_id=eq.${a.userId}',
      session: b,
    );
    expect(del.$1, anyOf(401, 403),
        reason: 'حذف صفوف مستخدم آخر يجب أن يُرفض (${del.$1})');

    final stillThere = await rest.pullOps(session: a);
    expect(stillThere, isNotEmpty, reason: 'عمليات A اختفت بعد محاولة حذف من B');
  }, skip: missing);

  test('4) لا يمكن انتحال هوية مستخدم آخر عند الكتابة', () async {
    final a = sessionA!;
    final b = sessionB!;

    // ب يملك توكنه، لكنه يدّعي أنه أ
    final impostor = SupabaseSession(
      accessToken: b.accessToken,
      refreshToken: b.refreshToken,
      userId: a.userId,
      email: a.email,
    );

    await expectLater(
      rest!.pushOps(session: impostor, rows: <Map<String, Object?>>[
        <String, Object?>{
          'op_id': 'live-forged-$stamp',
          'device_id': 'dev-forged',
          'hlc': '0000000${stamp.substring(0, 7)}:000001:dev-forged',
          'ciphertext': 'forged',
          'created_at': DateTime.now().toUtc().toIso8601String(),
        },
      ]),
      throwsA(isA<HttpTransportException>()),
      reason: 'RLS يجب أن يرفض الكتابة باسم مستخدم آخر',
    );

    // ولم تُكتب العملية فعلاً
    final aOps = await rest.pullOps(session: a);
    expect(aOps.map((o) => o['op_id']), isNot(contains('live-forged-$stamp')));
  }, skip: missing);

  test('5) مزامنة E2EE كاملة على السحابة الحقيقية', () async {
    final a = sessionA!;
    final mk = Keyring.newMasterKey();
    final wrapped = <String, Object?>{
      'entity': 'home_income',
      'entity_key': 'uuid-live-$stamp',
      'op_type': 'insert',
      'op_group': null,
      'payload': <String, Object?>{'date': '2026-12-06', 'amount': 480.25, 'note': 'اختبار سحابي'},
    };

    final cipher = Keyring.sealOp(masterKey: mk, userId: a.userId, payload: wrapped);
    await rest!.pushOps(session: a, rows: <Map<String, Object?>>[
      <String, Object?>{
        'op_id': 'live-e2ee-$stamp',
        'device_id': 'dev-live-a-$stamp',
        'hlc': '0000000${stamp.substring(0, 7)}:000002:dev-live-a',
        'ciphertext': cipher,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
    ]);

    final rows = await rest.pullOps(session: a);
    final mine = rows.firstWhere((r) => r['op_id'] == 'live-e2ee-$stamp');

    // الخادم خزّن نصاً مشفّراً فقط
    expect('${mine['ciphertext']}', isNot(contains('480.25')));
    expect('${mine['ciphertext']}', isNot(contains('home_income')));
    expect('$rows', isNot(contains('اختبار سحابي')));

    // والجهاز يفكّه بالمفتاح
    final opened = Keyring.openOp(
      masterKey: mk,
      userId: a.userId,
      sealedBase64: mine['ciphertext'] as String,
    );
    expect((opened['payload'] as Map)['amount'], 480.25);
  }, skip: missing);

  test('5b) زائر بلا تسجيل دخول لا يقرأ أي صف (RLS مفعّل)', () async {
    final anonymous = SupabaseSession(
      accessToken: '',
      refreshToken: '',
      userId: '00000000-0000-0000-0000-000000000000',
      email: '',
    );

    try {
      final rows = await rest!.pullOps(session: anonymous);
      expect(rows, isEmpty, reason: 'قراءة مجهولة أعادت صفوفاً — RLS غير مفعّل');
    } on HttpTransportException catch (e) {
      if (e.statusCode == 404) {
        fail('جدول ops غير موجود. نفّذ supabase/migrations/0001_hesabati_core.sql أولاً.');
      }
      expect(e.statusCode, anyOf(401, 403),
          reason: 'رد غير متوقع للقراءة المجهولة (${e.statusCode}): ${e.message}');
    }
  }, skip: missing);

  test('5c) زائر بلا تسجيل دخول لا يستطيع الكتابة', () async {
    final anonymous = SupabaseSession(
      accessToken: '',
      refreshToken: '',
      userId: '00000000-0000-0000-0000-000000000000',
      email: '',
    );

    var blocked = false;
    try {
      await rest!.pushOps(session: anonymous, rows: <Map<String, Object?>>[
        <String, Object?>{
          'op_id': 'anon-forged-$stamp',
          'device_id': 'anon',
          'hlc': '0000000000001:000000:anon',
          'ciphertext': 'anonymous-write-attempt',
          'created_at': DateTime.now().toUtc().toIso8601String(),
        },
      ]);
    } on HttpTransportException catch (e) {
      if (e.statusCode == 404) {
        fail('جدول ops غير موجود. نفّذ supabase/migrations/0001_hesabati_core.sql أولاً.');
      }
      expect(e.statusCode, anyOf(401, 403),
          reason: 'رد غير متوقع للكتابة المجهولة (${e.statusCode}): ${e.message}');
      blocked = true;
    }

    expect(blocked, isTrue, reason: 'الكتابة المجهولة نجحت — ثغرة خطيرة');
  }, skip: missing);

  test('6) استرجاع حساب على جهاز آخر من السحابة الحقيقية', () async {
    final a = sessionA!;
    final recoveryText = Keyring.generateRecoveryKey().$1;

    // جهاز أول: ينشئ المفاتيح ويرفعها
    final created = Keyring.createAccountKeys(
      password: password,
      recoveryKeyText: recoveryText,
      userId: a.userId,
      iterations: 100,
    );
    await rest!.upsertKeyring(session: a, keyring: created.keys.toJson());

    // جهاز آخر: يسجّل الدخول ويجلب المغلّفات ويفكّها بمفتاح الاسترجاع
    final relogin = await rest.signIn(email: emailA, password: password);
    final fetched = await rest.fetchKeyring(relogin);
    expect(fetched, isNotNull);

    final keys = WrappedKeySet.fromJson(fetched!);
    final recovered = Keyring.openWithRecovery(
      keys: keys,
      recoveryKeyText: recoveryText,
      userId: relogin.userId,
    );
    expect(recovered, created.masterKey);
  }, skip: missing);

  test('7) حذف سجل مالي يُنتج Tombstone ويحفظ التاريخ', () async {
    final a = sessionA!;
    final mk = Keyring.newMasterKey();
    final entityKey = 'uuid-tomb-$stamp';

    final insertOp = Keyring.sealOp(
      masterKey: mk,
      userId: a.userId,
      payload: <String, Object?>{
        'entity': 'home_income',
        'entity_key': entityKey,
        'op_type': 'insert',
        'op_group': null,
        'payload': <String, Object?>{'date': '2026-12-06', 'amount': 250.0, 'note': 'سجل سيُحذف'},
      },
    );
    final deleteOp = Keyring.sealOp(
      masterKey: mk,
      userId: a.userId,
      payload: <String, Object?>{
        'entity': 'home_income',
        'entity_key': entityKey,
        'op_type': 'delete',
        'op_group': null,
        'payload': <String, Object?>{'deleted': true},
      },
    );

    await rest!.pushOps(session: a, rows: <Map<String, Object?>>[
      <String, Object?>{
        'op_id': 'live-tomb-ins-$stamp',
        'device_id': 'dev-tomb-$stamp',
        'hlc': '0000000${stamp.substring(0, 7)}:000003:dev-tomb',
        'ciphertext': insertOp,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
      <String, Object?>{
        'op_id': 'live-tomb-del-$stamp',
        'device_id': 'dev-tomb-$stamp',
        'hlc': '0000000${stamp.substring(0, 7)}:000004:dev-tomb',
        'ciphertext': deleteOp,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
    ]);

    final rows = await rest.pullOps(session: a);
    final ids = rows.map((r) => '${r['op_id']}').toList();
    expect(ids, contains('live-tomb-ins-$stamp'));
    expect(ids, contains('live-tomb-del-$stamp'), reason: 'Tombstone لم يُحفظ');
    expect(ids.indexOf('live-tomb-ins-$stamp'), lessThan(ids.indexOf('live-tomb-del-$stamp')),
        reason: 'ترتيب التاريخ انقلب');

    final sealedDelete = rows.firstWhere((r) => r['op_id'] == 'live-tomb-del-$stamp')['ciphertext'] as String;
    final deleteOpened = Keyring.openOp(masterKey: mk, userId: a.userId, sealedBase64: sealedDelete);
    expect(deleteOpened['op_type'], 'delete');
    expect((deleteOpened['payload'] as Map)['deleted'], isTrue);

    final sealedInsert = rows.firstWhere((r) => r['op_id'] == 'live-tomb-ins-$stamp')['ciphertext'] as String;
    final insertOpened = Keyring.openOp(masterKey: mk, userId: a.userId, sealedBase64: sealedInsert);
    expect((insertOpened['payload'] as Map)['amount'], 250.0,
        reason: 'التاريخ فُقد بعد الحذف');
  }, skip: missing);

  test('8) العمل دون إنترنت ثم المزامنة عند رجوع الاتصال', () async {
    final a = sessionA!;
    final mk = Keyring.newMasterKey();

    // الجهاز يعمل بلا شبكة: ثلاث عمليات في الذاكرة فقط، لا يُرسل شيء.
    final offline = <Map<String, Object?>>[];
    for (var i = 0; i < 3; i++) {
      final sealed = Keyring.sealOp(
        masterKey: mk,
        userId: a.userId,
        payload: <String, Object?>{
          'entity': 'home_expenses',
          'entity_key': 'uuid-off-$stamp-$i',
          'op_type': 'insert',
          'op_group': null,
          'payload': <String, Object?>{'date': '2026-12-06', 'amount': 10.0 + i, 'note': 'بلا شبكة $i'},
        },
      );
      offline.add(<String, Object?>{
        'op_id': 'live-off-$stamp-$i',
        'device_id': 'dev-off-$stamp',
        'hlc': '0000000${stamp.substring(0, 7)}:0001${i}0:dev-off',
        'ciphertext': sealed,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      });
    }
    expect(offline, hasLength(3));
    final beforeOnline = await rest!.pullOps(session: a);
    expect(beforeOnline.map((r) => r['op_id']), isNot(contains('live-off-$stamp-0')),
        reason: 'شیء أُرسل قبل رجوع الاتصال');

    // عاد الاتصال: دفعة واحدة.
    await rest.pushOps(session: a, rows: offline);

    // جهاز ثانٍ يسحب ويفكّ الكل.
    final pulled = await rest.pullOps(session: a);
    final mine = pulled.where((r) => '${r['op_id']}'.startsWith('live-off-$stamp')).toList();
    expect(mine, hasLength(3), reason: 'لم تُزامن كل عمليات ما بعد الانقطاع');
    final amounts = mine
        .map((r) => (Keyring.openOp(masterKey: mk, userId: a.userId, sealedBase64: r['ciphertext'] as String)['payload'] as Map)['amount'])
        .toList();
    expect(amounts, containsAll(<double>[10.0, 11.0, 12.0]));
  }, skip: missing);

  test('9) هاتف جديد: رقم + مفتاح الاسترجاع (بلا بريد) يستعيد نفس المفتاح', () async {
    // جهاز أول: رقم هاتف + PIN فقط، ويولّد مفتاح استرجاع.
    final phone = '+2126${stamp.substring(0, 8)}';
    final recovery = Keyring.generateRecoveryKey().$1;
    final loginEmail = CloudIdentity.loginEmail(phone, recovery);
    final serverPassword = CloudIdentity.loginPasswordFromRecovery(recovery, iterations: 20000);

    expect(loginEmail.contains(CloudIdentity.phoneDigits(phone)), isFalse,
        reason: 'معرّف الدخول لا يحتوي رقم الهاتف');

    SupabaseSession deviceA;
    try {
      deviceA = await rest!.signUp(email: loginEmail, password: serverPassword);
    } on HttpTransportException {
      deviceA = await rest!.signIn(email: loginEmail, password: serverPassword);
    }

    final created = Keyring.createAccountKeys(
      password: '1234',
      recoveryKeyText: recovery,
      userId: deviceA.userId,
      iterations: 100,
    );
    await rest.upsertKeyring(session: deviceA, keyring: created.keys.toJson());

    // جهاز ثانٍ: لا يملك أي شيء محلياً. يعيد حساب المعرّف من الرقم وحده.
    final sameEmail = CloudIdentity.loginEmail(phone, recovery);
    expect(sameEmail, loginEmail, reason: 'المعرّف يجب أن يُشتق بنفس الطريقة على جهاز آخر');

    final passwordOnNewDevice =
        CloudIdentity.loginPasswordFromRecovery(recovery, iterations: 20000);
    final deviceB = await rest.signIn(email: sameEmail, password: passwordOnNewDevice);
    final fetched = await rest.fetchKeyring(deviceB);
    expect(fetched, isNotNull, reason: 'الهاتف الجديد لم يجد حزمة المفاتيح');

    final recovered = Keyring.openWithRecovery(
      keys: WrappedKeySet.fromJson(fetched!),
      recoveryKeyText: recovery,
      userId: deviceB.userId,
    );
    expect(recovered, created.masterKey, reason: 'المفتاح المستعاد ≠ المفتاح الأصلي');
  }, skip: missing);

  test('9b) مفتاح استرجاع خاطئ لا يفتح الحساب ولا يكشف وجوده', () async {
    final phone = '+2127${stamp.substring(0, 8)}';
    final recovery = Keyring.generateRecoveryKey().$1;
    final loginEmail = CloudIdentity.loginEmail(phone, recovery);
    final serverPassword = CloudIdentity.loginPasswordFromRecovery(recovery, iterations: 20000);

    SupabaseSession owner;
    try {
      owner = await rest!.signUp(email: loginEmail, password: serverPassword);
    } on HttpTransportException {
      owner = await rest!.signIn(email: loginEmail, password: serverPassword);
    }
    final created = Keyring.createAccountKeys(
      password: '1234',
      recoveryKeyText: recovery,
      userId: owner.userId,
      iterations: 100,
    );
    await rest.upsertKeyring(session: owner, keyring: created.keys.toJson());

    // مهاجم يعرف الرقم فقط
    final wrong = Keyring.generateRecoveryKey().$1;
    final wrongPassword = CloudIdentity.loginPasswordFromRecovery(wrong, iterations: 20000);
    await expectLater(
      rest.signIn(email: loginEmail, password: wrongPassword),
      throwsA(isA<HttpTransportException>()),
      reason: 'الرقم وحده يجب ألا يفتح الحساب',
    );

    // وحتى لو حصل على الجلسة، لا يستطيع فكّ المفتاح بمفتاح خاطئ
    expect(
      () => Keyring.openWithRecovery(
        keys: WrappedKeySet.fromJson((created.keys).toJson()),
        recoveryKeyText: wrong,
        userId: owner.userId,
      ),
      throwsA(anything),
    );
  }, skip: missing);

  test('10) حساب حقيقي (رقم + كلمة مرور): تسجيل ← رفع كل البيانات ← هاتف جديد ← استرجاع',
      () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final client = rest!;
    SupabaseSession raw(AccountSession s) => SupabaseSession(
          accessToken: s.accessToken,
          refreshToken: '',
          userId: s.userId,
          email: s.email,
        );

    final root = await Directory.systemTemp.createTemp('hesabati_live_acct_');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    final digits = '${DateTime.now().millisecondsSinceEpoch}'.substring(3);
    final phone = '+2126$digits';
    const accountPassword = 'Hesabati-Live-Phone-2027';

    // ---- الجهاز الأول: تسجيل حقيقي على مشروع Supabase الفعلي ----
    final devA = DatabaseService(p.join(root.path, 'device_a.db'));
    final svcA = AccountService(rest: client, db: devA);
    final created = await svcA.registerWithPhonePassword(
      phone: phone,
      password: accountPassword,
      deviceName: 'جهاز اختبار أ',
      iterations: 200,
    );
    expect(created.recoveryKey, isNotEmpty);
    expect(created.session.userId, isNotEmpty);

    final dbA = await devA.database;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final rows = <(String, String, Map<String, Object?>)>[
      (
        'shop_days',
        '2026-12-12',
        <String, Object?>{
          'date': '2026-12-12', 'lacis': 300.0, 'worker': 30.0,
          'daily_profit': 270.0, 'created_at': nowIso, 'updated_at': nowIso,
        }
      ),
      (
        'home_expenses',
        'live-hx-$stamp',
        <String, Object?>{
          'uuid': 'live-hx-$stamp', 'date': '2026-12-12', 'amount': 45.5,
          'note': 'خبز', 'created_at': nowIso,
        }
      ),
      (
        'openings',
        'bank',
        <String, Object?>{'box': 'bank', 'amount': 5000.0}
      ),
      (
        'audit_log',
        'live-au-$stamp',
        <String, Object?>{
          'uuid': 'live-au-$stamp', 'entity': 'home_expenses',
          'action': 'create', 'details': 'إضافة مصروف', 'created_at': nowIso,
        }
      ),
      // بقية الجداول المالية — «كل البيانات» يعني كل الجداول لا عيّنة منها.
      (
        'shop_expenses',
        'live-se-$stamp',
        <String, Object?>{
          'uuid': 'live-se-$stamp', 'date': '2026-12-12', 'amount': 33.0,
          'note': 'منظفات', 'created_at': nowIso,
        }
      ),
      (
        'shop_goods',
        'live-sg-$stamp',
        <String, Object?>{
          'uuid': 'live-sg-$stamp', 'date': '2026-12-12', 'amount': 300.0,
          'note': 'سلع', 'created_at': nowIso,
        }
      ),
      (
        'home_income',
        'live-hi-$stamp',
        <String, Object?>{
          'uuid': 'live-hi-$stamp', 'date': '2026-12-12', 'amount': 150.0,
          'note': 'دخل إضافي', 'created_at': nowIso,
        }
      ),
      (
        'home_purchases',
        'live-hp-$stamp',
        <String, Object?>{
          'uuid': 'live-hp-$stamp', 'date': '2026-12-12', 'amount': 210.0,
          'note': 'مشتريات', 'created_at': nowIso,
        }
      ),
      (
        'home_goods',
        'live-hg-$stamp',
        <String, Object?>{
          'uuid': 'live-hg-$stamp', 'date': '2026-12-12', 'amount': 95.0,
          'note': 'سلع بيت', 'created_at': nowIso,
        }
      ),
      (
        'transfers',
        'live-tr-$stamp',
        <String, Object?>{
          'uuid': 'live-tr-$stamp', 'kind': 'home_to_bank', 'date': '2026-12-12',
          'amount': 250.0, 'note': 'تحويل', 'created_at': nowIso,
        }
      ),
      (
        'openings',
        'savings',
        <String, Object?>{'box': 'savings', 'amount': 600.0}
      ),
    ];
    for (final (entity, key, after) in rows) {
      await dbA.insert(entity, after);
      await OpRecorder().record(
        dbA,
        entity: entity,
        entityKey: key,
        type: OpType.insert,
        after: after,
      );
    }

    final push = SyncCoordinator(service: devA, account: created.session, rest: client);
    await push.syncNow();
    push.dispose();

    expect(await const OpLog().pendingCount(dbA), 0,
        reason: 'بقيت عمليات دون رفع');
    final localIds = (await dbA.query('_ops', columns: <String>['op_id']))
        .map((r) => '${r['op_id']}')
        .toSet();
    expect(localIds, hasLength(rows.length));

    // الخادم الحقيقي استلم نفس العمليات، مشفّرة فقط.
    final serverRows = await client.pullOps(session: raw(created.session));
    final serverIds = serverRows.map((r) => '${r['op_id']}').toSet();
    for (final id in localIds) {
      expect(serverIds, contains(id), reason: 'عملية لم تصل للخادم: $id');
    }
    expect('$serverRows', isNot(contains('270.0')),
        reason: 'قيمة مالية ظاهرة على الخادم');
    expect('$serverRows', isNot(contains('خبز')),
        reason: 'نص عربي ظاهر على الخادم');

    // مغلّفات المفاتيح على الخادم لا تحتوي المفتاح الرئيسي نفسه.
    final keyringRow = await client.fetchKeyring(raw(created.session));
    expect(keyringRow, isNotNull, reason: 'لم تُرفع حزمة المفاتيح');
    expect(jsonEncode(keyringRow), isNot(contains(base64Encode(created.session.masterKey))),
        reason: 'المفتاح الرئيسي مخزّن صريحاً على الخادم');
    await devA.close();

    // ---- «هاتف جديد»: قاعدة بيانات فارغة، لا شيء من الجهاز الأول ----
    final devB = DatabaseService(p.join(root.path, 'device_b.db'));
    final svcB = AccountService(rest: client, db: devB);
    final sessionB = await svcB.loginWithPhonePassword(
      phone: phone,
      password: accountPassword,
      deviceName: 'جهاز اختبار ب',
    );
    expect(sessionB.userId, created.session.userId, reason: 'حساب مختلف');
    expect(sessionB.masterKey, created.session.masterKey,
        reason: 'المفتاح الرئيسي لم يُستعد بعد الدخول');
    expect(sessionB.deviceId, isNot(created.session.deviceId));

    final pull = SyncCoordinator(service: devB, account: sessionB, rest: client);
    await pull.syncNow();
    pull.dispose();

    final dbB = await devB.database;
    expect(await const OpLog().pendingCount(dbB), 0);
    final shop = await dbB.query('shop_days');
    expect(shop, hasLength(1), reason: 'المحل لم يُستعد');
    expect((shop.first['daily_profit'] as num).toDouble(), 270.0);
    expect(await dbB.query('home_expenses'), hasLength(1), reason: 'البيت لم يُستعد');
    final bank = await dbB.query('openings', where: 'box = ?', whereArgs: <Object?>['bank']);
    expect(bank, hasLength(1), reason: 'البنك لم يُستعد');
    expect((bank.first['amount'] as num).toDouble(), 5000.0);
    expect(await dbB.query('audit_log'), hasLength(1), reason: 'سجل التعديلات لم يُستعد');
    for (final table in <String>[
      'shop_expenses',
      'shop_goods',
      'home_income',
      'home_purchases',
      'home_goods',
      'transfers',
    ]) {
      expect(await dbB.query(table), hasLength(1), reason: '$table لم يُستعد');
    }
    final savings = await dbB.query('openings', where: 'box = ?', whereArgs: <Object?>['savings']);
    expect(savings, hasLength(1), reason: 'رصيد المدخرات لم يُستعد');
    expect((savings.first['amount'] as num).toDouble(), 600.0);

    // ---- كلمة مرور خاطئة على جهاز ثالث: لا وصول ولا تغيير ----
    final devC = DatabaseService(p.join(root.path, 'device_c.db'));
    final svcC = AccountService(rest: client, db: devC);
    await expectLater(
      svcC.loginWithPhonePassword(
        phone: phone,
        password: '$accountPassword-x',
        deviceName: 'جهاز مهاجم',
      ),
      throwsA(isA<AccountException>()),
    );
    expect(await svcC.hasLinkedAccount(), isFalse);
    final keyringAfterWrong = await client.fetchKeyring(raw(created.session));
    expect(jsonEncode(keyringAfterWrong), jsonEncode(keyringRow),
        reason: 'محاولة فاشلة عدّلت مغلّفات المفاتيح على الخادم');

    await devB.close();
    await devC.close();
  }, skip: missing);

  test('11) TOTP على المشروع الحقيقي: تفعيل ← رمز خاطئ ← جهاز جديد ← تعطيل', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final root = await Directory.systemTemp.createTemp('hesabati_live_totp_');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    final client = rest!;
    final digits = '${DateTime.now().millisecondsSinceEpoch}'.substring(3);
    final phone = '+2126$digits';
    const pass = 'Hesabati-Live-Phone-2027';

    final devA = DatabaseService(p.join(root.path, 'device_a.db'));
    final svcA = AccountService(rest: client, db: devA);
    final created = await svcA.registerWithPhonePassword(
      phone: phone,
      password: pass,
      deviceName: 'جهاز TOTP أ',
      iterations: 200,
    );

    // 1) التفعيل: QR + مفتاح احتياطي، ولا «حماية» قبل تأكيد الرمز.
    final enrollment = await svcA.enrollTotp(created.session);
    expect(enrollment.secret, isNotEmpty);
    expect(enrollment.uri, startsWith('otpauth://totp/'));
    expect(await svcA.verifiedTotpFactors(_rawSession(created.session)), isEmpty,
        reason: 'اعتُبر محمياً قبل تأكيد الرمز');

    final upgraded = await svcA.confirmTotp(
      created.session,
      factorId: enrollment.factorId,
      code: generateTotp(enrollment.secret),
    );
    expect(await svcA.verifiedTotpFactors(_rawSession(upgraded)), hasLength(1));
    expect(upgraded.masterKey, created.session.masterKey,
        reason: 'التفعيل غيّر مفتاح التشفير');

    // 2) جهاز جديد: بلا رمز ⇒ طلب رمز (بلا بيانات).
    final devB = DatabaseService(p.join(root.path, 'device_b.db'));
    final svcB = AccountService(rest: client, db: devB);
    await expectLater(
      svcB.loginWithPhonePassword(
        phone: phone,
        password: pass,
        deviceName: 'جهاز TOTP ب',
      ),
      throwsA(isA<TotpRequiredException>()),
    );

    // 3) رمز خاطئ ⇒ رفض من الخادم الحقيقي.
    await expectLater(
      svcB.loginWithPhonePassword(
        phone: phone,
        password: pass,
        deviceName: 'جهاز TOTP ب',
        totpCode: '000000',
      ),
      throwsA(isA<AccountException>()),
    );

    // 4) رمز صحيح ⇒ دخول واستعادة نفس المفتاح.
    final sessionB = await svcB.loginWithPhonePassword(
      phone: phone,
      password: pass,
      deviceName: 'جهاز TOTP ب',
      totpCode: generateTotp(enrollment.secret),
    );
    expect(sessionB.userId, created.session.userId);
    expect(sessionB.masterKey, created.session.masterKey);

    // 5) الجهاز صار موثوقاً: لا يُطلب الرمز مرة أخرى.
    final trustedAgain = await svcB.loginWithPhonePassword(
      phone: phone,
      password: pass,
      deviceName: 'جهاز TOTP ب',
    );
    expect(trustedAgain.userId, sessionB.userId);

    // 6) فقدان تطبيق المصادقة: مفتاح الاستعادة يفتح على جهاز رابع،
    //    والمفتاح الخاطئ لا يفتح شيئاً — على الخادم الحقيقي.
    final devD = DatabaseService(p.join(root.path, 'device_d.db'));
    final svcD = AccountService(rest: client, db: devD);
    await expectLater(
      svcD.loginWithPhonePassword(
        phone: phone,
        password: pass,
        deviceName: 'جهاز TOTP د',
        totpRecoveryKey: 'WRONG-RECOVERY-KEY-0000',
      ),
      throwsA(isA<AccountException>()),
    );
    final sessionD = await svcD.loginWithPhonePassword(
      phone: phone,
      password: pass,
      deviceName: 'جهاز TOTP د',
      totpRecoveryKey: created.recoveryKey,
    );
    expect(sessionD.userId, created.session.userId);
    expect(sessionD.masterKey, created.session.masterKey,
        reason: 'مسار مفتاح الاستعادة لم يستعد نفس المفتاح');

    // 7) التعطيل: رمز خاطئ لا يعطّل، وصحيح يعطّل.
    await expectLater(
      svcA.disableTotp(upgraded, code: '000000'),
      throwsA(isA<AccountException>()),
    );
    final afterDisable = await svcA.disableTotp(
      upgraded,
      code: generateTotp(enrollment.secret),
    );
    expect(afterDisable.masterKey, created.session.masterKey);
    expect(
      await svcA.verifiedTotpFactors(_rawSession(afterDisable)),
      isEmpty,
      reason: 'عامل TOTP ما زال على الخادم بعد التعطيل',
    );

    // 8) بعد التعطيل: جهاز جديد يدخل بلا رمز.
    final devC = DatabaseService(p.join(root.path, 'device_c.db'));
    final svcC = AccountService(rest: client, db: devC);
    final sessionC = await svcC.loginWithPhonePassword(
      phone: phone,
      password: pass,
      deviceName: 'جهاز TOTP ج',
    );
    expect(sessionC.userId, created.session.userId);

    await devA.close();
    await devB.close();
    await devC.close();
    await devD.close();
  }, skip: missing);

  test('12) دورة البريد الحقيقية: تسجيل ← جهاز جديد ← تكرار مرفوض ← تغيير الكود بلا فقدان المفتاح', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final root = await Directory.systemTemp.createTemp('hesabati_live_email_');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    final client = rest!;
    final email = 'hesabati.c.$stamp@$domain';
    const pass = 'Hesabati-Live-Email-2027';
    const newPass = 'Hesabati-Live-Email-2028';

    // 1) تسجيل بالبريد (يحتاج autoconfirm — اختبار 0 يتحقق منه).
    final devA = DatabaseService(p.join(root.path, 'email_a.db'));
    final svcA = AccountService(rest: client, db: devA);
    final created = await svcA.registerWithEmailPassword(
      email: email,
      password: pass,
      fullName: 'اختبار البريد',
      deviceName: 'جهاز البريد أ',
      iterations: 200,
    );
    expect(created.session, isNotNull,
        reason: 'لا جلسة بعد التسجيل ⇒ المشروع يطلب تأكيد البريد (SMTP غير مهيّأ)');
    final sessionA = created.session!;
    expect(created.recoveryKey, isNotNull, reason: 'لم يُعرض مفتاح الاسترداد');
    expect(await client.fetchKeyring(_rawSession(sessionA)), isNotNull,
        reason: 'لم تُرفع حزمة المفاتيح إلى الخادم');

    // 2) تكرار البريد مرفوض (على الخادم نفسه لا محلياً فقط).
    final devDup = DatabaseService(p.join(root.path, 'email_dup.db'));
    final svcDup = AccountService(rest: client, db: devDup);
    await expectLater(
      svcDup.registerWithEmailPassword(
        email: email,
        password: 'Another-Live-2027',
        fullName: 'اسم آخر',
        deviceName: 'جهاز مكرر',
        iterations: 200,
      ),
      throwsA(isA<AccountException>().having(
        (e) => e.message,
        'message',
        contains('مسجّل بالفعل'),
      )),
    );
    await devDup.close();

    // 3) جهاز جديد: نفس الحساب ونفس المفتاح الرئيسي، ومفتاح جهاز مختلف.
    final devB = DatabaseService(p.join(root.path, 'email_b.db'));
    final svcB = AccountService(rest: client, db: devB);
    final sessionB = await svcB.loginWithEmailPassword(
      email: email,
      password: pass,
      deviceName: 'جهاز البريد ب',
    );
    expect(sessionB.userId, sessionA.userId);
    expect(sessionB.masterKey, sessionA.masterKey, reason: 'المفتاح لم يُستعد');
    expect(sessionB.deviceId, isNot(sessionA.deviceId));

    // 4) كود خاطئ مرفوض على الخادم.
    final devC = DatabaseService(p.join(root.path, 'email_c.db'));
    final svcC = AccountService(rest: client, db: devC);
    await expectLater(
      svcC.loginWithEmailPassword(
        email: email,
        password: '$pass-x',
        deviceName: 'جهاز البريد ج',
      ),
      throwsA(isA<AccountException>()),
    );

    // 5) تغيير الكود = إعادة لفّ **نفس** المفتاح الرئيسي (مسار الاسترجاع نفسه).
    final keysRaw = await client.fetchKeyring(_rawSession(sessionB));
    final keys = WrappedKeySet.fromJson(keysRaw!);
    final rewrapped = Keyring.rewrapPassword(
      keys: keys,
      masterKey: sessionB.masterKey,
      password: newPass,
      userId: sessionB.userId,
      iterations: keys.iterations,
    );
    expect(rewrapped.wrappedByRecovery, keys.wrappedByRecovery,
        reason: 'تغيير الكود غيّر مغلف مفتاح الاسترداد');
    await client.upsertKeyring(
      session: _rawSession(sessionB),
      keyring: rewrapped.toJson(),
    );
    await client.updatePassword(session: _rawSession(sessionB), password: newPass);

    // القديم لم يعد يعمل، والجديد يفتح نفس المفتاح الرئيسي.
    await expectLater(
      svcC.loginWithEmailPassword(
        email: email,
        password: pass,
        deviceName: 'جهاز البريد ج',
      ),
      throwsA(isA<AccountException>()),
    );
    final sessionC = await svcC.loginWithEmailPassword(
      email: email,
      password: newPass,
      deviceName: 'جهاز البريد ج',
    );
    expect(sessionC.userId, sessionA.userId);
    expect(sessionC.masterKey, sessionA.masterKey,
        reason: 'تغيير الكود أفقد مفتاح التشفير');

    // 6) طلب رمز الاسترجاع: نقيس استجابة الخادم فقط.
    //    **لا** يمكن التحقق من وصول البريد قبل تهيئة SMTP — لا ندّعي غير ذلك.
    try {
      await svcC.requestPasswordResetLink(email);
      // ignore: avoid_print
      print('RECOVERY LINK REQUEST: accepted by /auth/v1/recover');
    } on HttpTransportException catch (e) {
      // ignore: avoid_print
      print('EMAIL OTP REQUEST: server replied ${e.statusCode} (no delivery attempt)');
    }

    await devA.close();
    await devB.close();
    await devC.close();
  }, skip: missing);

  test('13) مسار التطبيق كاملاً بالبريد: تسجيل ← دخول جهاز جديد ← مزامنة ← إعادة فتح ← استرجاع بالرابط (بلا OTP)', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final root = await Directory.systemTemp.createTemp('hesabati_live_app_');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    final client = rest!;
    final email = 'hesabati.app.$stamp@$domain';
    const pass = 'Hesabati-App-2027';
    const newPass = 'Hesabati-App-2028';

    // 1) التسجيل كما يفعل التطبيق تماماً (signUp بكلمة مرور، لا Magic Link).
    final devA = DatabaseService(p.join(root.path, 'app_a.db'));
    final svcA = AccountService(rest: client, db: devA);
    final created = await svcA.registerWithEmailPassword(
      email: email,
      password: pass,
      fullName: 'مسار التطبيق',
      deviceName: 'هاتف أ',
      iterations: 200,
      emailRedirectTo: 'ma.hesabati.preview://auth-callback',
    );
    expect(created.session, isNotNull,
        reason: 'لا جلسة بعد التسجيل ⇒ المشروع يطلب تأكيد البريد (SMTP مطلوب)');
    final sessionA = created.session!;

    // 2) بيانات محلية + مزامنة حقيقية (Push ثم Pull) — ثم «إغلاق التطبيق وفتحه».
    final coordA = SyncCoordinator(service: devA, account: sessionA, rest: client);
    final statusA = await coordA.syncNow();
    coordA.dispose();
    expect(statusA.phase, SyncPhase.done, reason: 'فشل مزامنة أول جهاز: ${statusA.label}');
    await devA.close();

    // 3) إعادة فتح التطبيق على نفس الجهاز: الجلسة تُستعاد من الحالة المحلية
    //    ثم يسحب كل شيء — بلا أي بريد ولا رابط.
    final devA2 = DatabaseService(p.join(root.path, 'app_a.db'));
    final svcA2 = AccountService(rest: client, db: devA2);
    final resumed = await svcA2.loginWithEmailPassword(
      email: email,
      password: pass,
      deviceName: 'هاتف أ',
    );
    expect(resumed.userId, sessionA.userId);
    expect(resumed.masterKey, sessionA.masterKey);
    expect(resumed.freshRecoveryKey, isNull,
        reason: 'طُلب مفتاح استرداد جديد في دخول عادي');
    final coordA2 = SyncCoordinator(service: devA2, account: resumed, rest: client);
    final statusA2 = await coordA2.syncNow();
    coordA2.dispose();
    expect(statusA2.phase, SyncPhase.done, reason: statusA2.label);
    await devA2.close();

    // 4) جهاز ثانٍ (كما يفعل التطبيق: دخول ثم مزامنة).
    final devB = DatabaseService(p.join(root.path, 'app_b.db'));
    final svcB = AccountService(rest: client, db: devB);
    final sessionB = await svcB.loginWithEmailPassword(
      email: email,
      password: pass,
      deviceName: 'هاتف ب',
    );
    expect(sessionB.masterKey, sessionA.masterKey);
    final coordB = SyncCoordinator(service: devB, account: sessionB, rest: client);
    final statusB = await coordB.syncNow();
    coordB.dispose();
    expect(statusB.phase, SyncPhase.done, reason: statusB.label);

    // 5) تغيير الكود: إعادة لفّ نفس المفتاح ثم تغيير الكلمة على الخادم.
    final keysRaw = await client.fetchKeyring(_rawSession(sessionB));
    final keys = WrappedKeySet.fromJson(keysRaw!);
    final rewrapped = Keyring.rewrapPassword(
      keys: keys,
      masterKey: sessionB.masterKey,
      password: newPass,
      userId: sessionB.userId,
      iterations: keys.iterations,
    );
    await client.upsertKeyring(
      session: _rawSession(sessionB),
      keyring: rewrapped.toJson(),
    );
    await client.updatePassword(session: _rawSession(sessionB), password: newPass);

    final devC = DatabaseService(p.join(root.path, 'app_c.db'));
    final svcC = AccountService(rest: client, db: devC);
    final afterChange = await svcC.loginWithEmailPassword(
      email: email,
      password: newPass,
      deviceName: 'هاتف ج',
    );
    expect(afterChange.masterKey, sessionA.masterKey,
        reason: 'تغيير الكود أفقد مفتاح التشفير');
    expect(afterChange.freshRecoveryKey, isNull);

    // 6) مسار الاسترجاع بالرابط (لا OTP): /recover ثم جلسة من Deep Link.
    try {
      await svcC.requestPasswordResetLink(email);
      // ignore: avoid_print
      print('RECOVERY LINK REQUEST: accepted by /auth/v1/recover');
    } on AccountException catch (e) {
      // ignore: avoid_print
      print('RECOVERY LINK REQUEST: server said: ${e.message}');
    }

    // نبني رابط Deep Link كما يبنيه GoTrue (Implicit) من رموز جلسة حقيقية.
    final linkUri = Uri.parse(
      'ma.hesabati.preview://auth-callback#access_token=${afterChange.accessToken}'
      '&refresh_token=${afterChange.accessToken}&type=recovery&expires_in=3600',
    );
    expect(RecoveryLink.isRecovery(linkUri), isTrue);
    final linkSession = RecoveryLink.sessionFrom(linkUri);
    expect(linkSession.userId, afterChange.userId);

    // جهاز آخر لا يملك غلاف جهازك: رفض صريح، **ولا تغيير** في الكود ولا المفاتيح.
    final devD = DatabaseService(p.join(root.path, 'app_d.db'));
    final svcD = AccountService(rest: client, db: devD);
    await expectLater(
      svcD.completeRecoveryWithSession(
        auth: linkSession,
        newPassword: 'Hesabati-App-2029',
        deviceName: 'هاتف د',
      ),
      throwsA(isA<AccountException>()),
    );
    // الكود السابق ما زال يعمل بعد الرفض (لم يُلمس شيء).
    final stillOldPass = await AccountService(rest: client, db: devD)
        .loginWithEmailPassword(
      email: email,
      password: newPass,
      deviceName: 'هاتف د',
    );
    expect(stillOldPass.masterKey, sessionA.masterKey);

    // على الجهاز نفسه (بلا مفتاح استرداد): يفتح بغلاف الجهاز ويعيد لفّ نفس المفتاح.
    const newest = 'Hesabati-App-2029';
    // نفس قاعدة «هاتف أ» (نفس معرّف الجهاز وسرّه) — إعادة فتح فقط.
    final devRec = DatabaseService(p.join(root.path, 'app_a.db'));
    final svcRec = AccountService(rest: client, db: devRec);
    final recovered = await svcRec.completeRecoveryWithSession(
      auth: linkSession,
      newPassword: newest,
      deviceName: 'هاتف أ',
    );
    expect(recovered.userId, sessionA.userId, reason: 'تغيّر user_id');
    expect(recovered.masterKey, sessionA.masterKey,
        reason: 'الاسترجاع بالرابط أفقد مفتاح التشفير');

    // بيانات الجلسة (العمليات) ما زالت مقروءة بنفس المفتاح بعد التغيير.
    final dbA = await devRec.database;
    final opsRows = await dbA.rawQuery('SELECT COUNT(*) AS c FROM _ops');
    final localOps = (opsRows.first['c'] as num).toInt();
    expect(localOps > 0, isTrue, reason: 'فُقدت العمليات المحلية بعد التغيير');

    await expectLater(
      AccountService(rest: client, db: DatabaseService(p.join(root.path, 'app_e.db')))
          .loginWithEmailPassword(
        email: email,
        password: newPass,
        deviceName: 'هاتف هـ',
      ),
      throwsA(isA<AccountException>()),
    );
    final afterRecovery = await AccountService(
      rest: client,
      db: DatabaseService(p.join(root.path, 'app_e.db')),
    ).loginWithEmailPassword(
      email: email,
      password: newest,
      deviceName: 'هاتف هـ',
    );
    expect(afterRecovery.userId, sessionA.userId);
    expect(afterRecovery.masterKey, sessionA.masterKey);
    expect(afterRecovery.freshRecoveryKey, isNull);

    await devD.close();
    await devRec.close();
  }, skip: missing);

  test('12) دورة البريد الحقيقية: تسجيل ← جهاز جديد ← تكرار مرفوض ← تغيير الكود بلا فقدان المفتاح', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final root = await Directory.systemTemp.createTemp('hesabati_live_email_');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    final client = rest!;
    final email = 'hesabati.c.$stamp@$domain';
    const pass = 'Hesabati-Live-Email-2027';
    const newPass = 'Hesabati-Live-Email-2028';

    // 1) تسجيل بالبريد (يحتاج autoconfirm — اختبار 0 يتحقق منه).
    final devA = DatabaseService(p.join(root.path, 'email_a.db'));
    final svcA = AccountService(rest: client, db: devA);
    final created = await svcA.registerWithEmailPassword(
      email: email,
      password: pass,
      fullName: 'اختبار البريد',
      deviceName: 'جهاز البريد أ',
      iterations: 200,
    );
    expect(created.session, isNotNull,
        reason: 'لا جلسة بعد التسجيل ⇒ المشروع يطلب تأكيد البريد (SMTP غير مهيّأ)');
    final sessionA = created.session!;
    expect(created.recoveryKey, isNotNull, reason: 'لم يُعرض مفتاح الاسترداد');
    expect(await client.fetchKeyring(_rawSession(sessionA)), isNotNull,
        reason: 'لم تُرفع حزمة المفاتيح إلى الخادم');

    // 2) تكرار البريد مرفوض (على الخادم نفسه لا محلياً فقط).
    final devDup = DatabaseService(p.join(root.path, 'email_dup.db'));
    final svcDup = AccountService(rest: client, db: devDup);
    await expectLater(
      svcDup.registerWithEmailPassword(
        email: email,
        password: 'Another-Live-2027',
        fullName: 'اسم آخر',
        deviceName: 'جهاز مكرر',
        iterations: 200,
      ),
      throwsA(isA<AccountException>().having(
        (e) => e.message,
        'message',
        contains('مسجّل بالفعل'),
      )),
    );
    await devDup.close();

    // 3) جهاز جديد: نفس الحساب ونفس المفتاح الرئيسي، ومفتاح جهاز مختلف.
    final devB = DatabaseService(p.join(root.path, 'email_b.db'));
    final svcB = AccountService(rest: client, db: devB);
    final sessionB = await svcB.loginWithEmailPassword(
      email: email,
      password: pass,
      deviceName: 'جهاز البريد ب',
    );
    expect(sessionB.userId, sessionA.userId);
    expect(sessionB.masterKey, sessionA.masterKey, reason: 'المفتاح لم يُستعد');
    expect(sessionB.deviceId, isNot(sessionA.deviceId));

    // 4) كود خاطئ مرفوض على الخادم.
    final devC = DatabaseService(p.join(root.path, 'email_c.db'));
    final svcC = AccountService(rest: client, db: devC);
    await expectLater(
      svcC.loginWithEmailPassword(
        email: email,
        password: '$pass-x',
        deviceName: 'جهاز البريد ج',
      ),
      throwsA(isA<AccountException>()),
    );

    // 5) تغيير الكود = إعادة لفّ **نفس** المفتاح الرئيسي (مسار الاسترجاع نفسه).
    final keysRaw = await client.fetchKeyring(_rawSession(sessionB));
    final keys = WrappedKeySet.fromJson(keysRaw!);
    final rewrapped = Keyring.rewrapPassword(
      keys: keys,
      masterKey: sessionB.masterKey,
      password: newPass,
      userId: sessionB.userId,
      iterations: keys.iterations,
    );
    expect(rewrapped.wrappedByRecovery, keys.wrappedByRecovery,
        reason: 'تغيير الكود غيّر مغلف مفتاح الاسترداد');
    await client.upsertKeyring(
      session: _rawSession(sessionB),
      keyring: rewrapped.toJson(),
    );
    await client.updatePassword(session: _rawSession(sessionB), password: newPass);

    // القديم لم يعد يعمل، والجديد يفتح نفس المفتاح الرئيسي.
    await expectLater(
      svcC.loginWithEmailPassword(
        email: email,
        password: pass,
        deviceName: 'جهاز البريد ج',
      ),
      throwsA(isA<AccountException>()),
    );
    final sessionC = await svcC.loginWithEmailPassword(
      email: email,
      password: newPass,
      deviceName: 'جهاز البريد ج',
    );
    expect(sessionC.userId, sessionA.userId);
    expect(sessionC.masterKey, sessionA.masterKey,
        reason: 'تغيير الكود أفقد مفتاح التشفير');

    // 6) طلب رمز الاسترجاع: نقيس استجابة الخادم فقط.
    //    **لا** يمكن التحقق من وصول البريد قبل تهيئة SMTP — لا ندّعي غير ذلك.
    try {
      await svcC.requestPasswordResetLink(email);
      // ignore: avoid_print
      print('RECOVERY LINK REQUEST: accepted by /auth/v1/recover');
    } on HttpTransportException catch (e) {
      // ignore: avoid_print
      print('EMAIL OTP REQUEST: server replied ${e.statusCode} (no delivery attempt)');
    }

    await devA.close();
    await devB.close();
    await devC.close();
  }, skip: missing);

  test('13) مسار التطبيق كاملاً بالبريد: تسجيل ← دخول جهاز جديد ← مزامنة ← إعادة فتح ← استرجاع بالرابط (بلا OTP)', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final root = await Directory.systemTemp.createTemp('hesabati_live_app_');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    final client = rest!;
    final email = 'hesabati.app.$stamp@$domain';
    const pass = 'Hesabati-App-2027';
    const newPass = 'Hesabati-App-2028';

    // 1) التسجيل كما يفعل التطبيق تماماً (signUp بكلمة مرور، لا Magic Link).
    final devA = DatabaseService(p.join(root.path, 'app_a.db'));
    final svcA = AccountService(rest: client, db: devA);
    final created = await svcA.registerWithEmailPassword(
      email: email,
      password: pass,
      fullName: 'مسار التطبيق',
      deviceName: 'هاتف أ',
      iterations: 200,
      emailRedirectTo: 'ma.hesabati.preview://auth-callback',
    );
    expect(created.session, isNotNull,
        reason: 'لا جلسة بعد التسجيل ⇒ المشروع يطلب تأكيد البريد (SMTP مطلوب)');
    final sessionA = created.session!;

    // 2) بيانات محلية + مزامنة حقيقية (Push ثم Pull) — ثم «إغلاق التطبيق وفتحه».
    final coordA = SyncCoordinator(service: devA, account: sessionA, rest: client);
    final statusA = await coordA.syncNow();
    coordA.dispose();
    expect(statusA.phase, SyncPhase.done, reason: 'فشل مزامنة أول جهاز: ${statusA.label}');
    await devA.close();

    // 3) إعادة فتح التطبيق على نفس الجهاز: الجلسة تُستعاد من الحالة المحلية
    //    ثم يسحب كل شيء — بلا أي بريد ولا رابط.
    final devA2 = DatabaseService(p.join(root.path, 'app_a.db'));
    final svcA2 = AccountService(rest: client, db: devA2);
    final resumed = await svcA2.loginWithEmailPassword(
      email: email,
      password: pass,
      deviceName: 'هاتف أ',
    );
    expect(resumed.userId, sessionA.userId);
    expect(resumed.masterKey, sessionA.masterKey);
    expect(resumed.freshRecoveryKey, isNull,
        reason: 'طُلب مفتاح استرداد جديد في دخول عادي');
    final coordA2 = SyncCoordinator(service: devA2, account: resumed, rest: client);
    final statusA2 = await coordA2.syncNow();
    coordA2.dispose();
    expect(statusA2.phase, SyncPhase.done, reason: statusA2.label);
    await devA2.close();

    // 4) جهاز ثانٍ (كما يفعل التطبيق: دخول ثم مزامنة).
    final devB = DatabaseService(p.join(root.path, 'app_b.db'));
    final svcB = AccountService(rest: client, db: devB);
    final sessionB = await svcB.loginWithEmailPassword(
      email: email,
      password: pass,
      deviceName: 'هاتف ب',
    );
    expect(sessionB.masterKey, sessionA.masterKey);
    final coordB = SyncCoordinator(service: devB, account: sessionB, rest: client);
    final statusB = await coordB.syncNow();
    coordB.dispose();
    expect(statusB.phase, SyncPhase.done, reason: statusB.label);

    // 5) تغيير الكود: إعادة لفّ نفس المفتاح ثم تغيير الكلمة على الخادم.
    final keysRaw = await client.fetchKeyring(_rawSession(sessionB));
    final keys = WrappedKeySet.fromJson(keysRaw!);
    final rewrapped = Keyring.rewrapPassword(
      keys: keys,
      masterKey: sessionB.masterKey,
      password: newPass,
      userId: sessionB.userId,
      iterations: keys.iterations,
    );
    await client.upsertKeyring(
      session: _rawSession(sessionB),
      keyring: rewrapped.toJson(),
    );
    await client.updatePassword(session: _rawSession(sessionB), password: newPass);

    final devC = DatabaseService(p.join(root.path, 'app_c.db'));
    final svcC = AccountService(rest: client, db: devC);
    final afterChange = await svcC.loginWithEmailPassword(
      email: email,
      password: newPass,
      deviceName: 'هاتف ج',
    );
    expect(afterChange.masterKey, sessionA.masterKey,
        reason: 'تغيير الكود أفقد مفتاح التشفير');
    expect(afterChange.freshRecoveryKey, isNull);

    // 6) مسار الاسترجاع بالرابط (لا OTP): /recover ثم جلسة من Deep Link.
    try {
      await svcC.requestPasswordResetLink(email);
      // ignore: avoid_print
      print('RECOVERY LINK REQUEST: accepted by /auth/v1/recover');
    } on AccountException catch (e) {
      // ignore: avoid_print
      print('RECOVERY LINK REQUEST: server said: ${e.message}');
    }

    // نبني رابط Deep Link كما يبنيه GoTrue (Implicit) من رموز جلسة حقيقية.
    final linkUri = Uri.parse(
      'ma.hesabati.preview://auth-callback#access_token=${afterChange.accessToken}'
      '&refresh_token=${afterChange.accessToken}&type=recovery&expires_in=3600',
    );
    expect(RecoveryLink.isRecovery(linkUri), isTrue);
    final linkSession = RecoveryLink.sessionFrom(linkUri);
    expect(linkSession.userId, afterChange.userId);

    // جهاز جديد بلا مفتاح استرداد: رفض صريح، **ولا تغيير** في الكود ولا المفاتيح.
    final devD = DatabaseService(p.join(root.path, 'app_d.db'));
    final svcD = AccountService(rest: client, db: devD);
    await expectLater(
      svcD.completeRecoveryWithSession(
        auth: linkSession,
        newPassword: 'Hesabati-App-2029',
        deviceName: 'هاتف د',
      ),
      throwsA(isA<AccountException>().having(
        (e) => e.message,
        'message',
        contains('مفتاح الاسترداد'),
      )),
    );
    // الكود السابق ما زال يعمل بعد الرفض (لم يُلمس شيء).
    final stillOldPass = await AccountService(rest: client, db: devD)
        .loginWithEmailPassword(
      email: email,
      password: newPass,
      deviceName: 'هاتف د',
    );
    expect(stillOldPass.masterKey, sessionA.masterKey);

    // بمفتاح الاسترداد: نفس user_id ونفس masterKey، والكود الجديد يعمل.
    const newest = 'Hesabati-App-2029';
    final recovered = await svcD.completeRecoveryWithSession(
      auth: linkSession,
      newPassword: newest,
      deviceName: 'هاتف د',
      recoveryKey: created.recoveryKey!,
    );
    expect(recovered.userId, sessionA.userId);
    expect(recovered.masterKey, sessionA.masterKey,
        reason: 'الاسترجاع بالرابط أفقد مفتاح التشفير');

    await expectLater(
      AccountService(rest: client, db: DatabaseService(p.join(root.path, 'app_e.db')))
          .loginWithEmailPassword(
        email: email,
        password: newPass,
        deviceName: 'هاتف هـ',
      ),
      throwsA(isA<AccountException>()),
    );
    final afterRecovery = await AccountService(
      rest: client,
      db: DatabaseService(p.join(root.path, 'app_e.db')),
    ).loginWithEmailPassword(
      email: email,
      password: newest,
      deviceName: 'هاتف هـ',
    );
    expect(afterRecovery.userId, sessionA.userId);
    expect(afterRecovery.masterKey, sessionA.masterKey);
    expect(afterRecovery.freshRecoveryKey, isNull);

    await devD.close();
    await devB.close();
    await devC.close();
  }, skip: missing);
}
