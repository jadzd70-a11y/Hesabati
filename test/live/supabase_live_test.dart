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
import 'package:hesabati/sync/http_transport.dart';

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
    print('AUTH SETTINGS: email_provider=$emailEnabled '
        'autoconfirm=$autoconfirm signup_disabled=$signupDisabled');

    if (!emailEnabled) {
      fail(
        'مزوّد البريد الإلكتروني معطّل في مشروعك (email_provider_disabled). '
        'الحل: Supabase → Authentication → Sign In / Providers → Email → فعّل المزوّد '
        '(Enable Email Provider) وأوقف "Confirm email" ثم Save.',
      );
    }
    if (!autoconfirm) {
      fail(
        'تأكيد البريد ما زال مفعّلاً (autoconfirm=false ⇒ Confirm email مفعّل). '
        'الحل: Authentication → Sign In / Providers → Email → أوقف "Confirm email" ثم Save.',
      );
    }
    expect(emailEnabled && autoconfirm, isTrue);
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
}
