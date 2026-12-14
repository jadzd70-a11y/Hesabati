/// دورة «إعادة تهيئة تجريبية» كاملة على مشروع Supabase **الفعلي**.
///
/// كل خطوة تطبع سطراً قابل للتحقق: `CYCLE <n> PASS|FAIL|BLOCKED — تفصيل`.
/// لا يُطبع أي سرّ: لا كلمة مرور، لا مفتاح، لا رمز وصول.
///
/// يُتخطّى بصمت إذا لم تكن `SUPABASE_URL`/`SUPABASE_ANON_KEY` في البيئة.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_coordinator.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

String? _env(String key) {
  final value = Platform.environment[key];
  if (value == null) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

SupabaseSession _raw(AccountSession s) => SupabaseSession(
      accessToken: s.accessToken,
      refreshToken: '',
      userId: s.userId,
      email: s.email,
    );

void _say(int step, String verdict, String detail) {
  // ignore: avoid_print
  print('CYCLE $step $verdict — $detail');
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
  final domain = _env('LIVE_TEST_EMAIL_DOMAIN') ?? 'hesabati.app';
  final email = 'clean.reset.$stamp@$domain';
  const pass = 'Clean-Reset-2027!';
  const newPass = 'Clean-Reset-2028!';

  test('CYCLE — تسجيل ← دخول ← بيانات المحل/البيت/البنك ← خروج ودخول ← استعادة ← تغيير الكود ← بقاء البيانات',
      () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final client = rest!;

    final root = await Directory.systemTemp.createTemp('hesabati_cycle_');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    // ── 1) التسجيل بالاسم والبريد وكلمة المرور ─────────────────────────────
    final devA = DatabaseService(p.join(root.path, 'cycle_a.db'));
    final svcA = AccountService(rest: client, db: devA);
    final created = await svcA.registerWithEmailPassword(
      email: email,
      password: pass,
      fullName: 'حساب اختبار نظيف',
      deviceName: 'جهاز الدورة أ',
      iterations: 200,
    );
    expect(created.session, isNotNull,
        reason: 'لا جلسة بعد التسجيل ⇒ المشروع يطلب تأكيد البريد');
    final sessionA = created.session!;
    expect(created.recoveryKey, isNotNull);
    _say(1, 'PASS',
        'تسجيل: user=${sessionA.userId.substring(0, 8)}… مفتاح استرجاع=${(created.recoveryKey ?? '').isEmpty ? "لا" : "نعم"}');

    final keysOnServer = await client.fetchKeyring(_raw(sessionA));
    expect(keysOnServer, isNotNull, reason: 'حزمة المفاتيح لم تُرفع');
    final wrapJson = jsonEncode(keysOnServer);
    expect(wrapJson, isNot(contains(base64Encode(sessionA.masterKey))),
        reason: 'المفتاح الرئيسي مخزّن صريحاً');
    _say(1, 'PASS', 'الخادم يحمل مغلفين مشفّرين فقط (بلا masterKey صريح)');

    // ── 3) بيانات المحل والبيت والبنك على الجهاز الأول ─────────────────────
    final dbA = await devA.database;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final rows = <(String, String, Map<String, Object?>)>[
      (
        'shop_days',
        '2026-12-14',
        <String, Object?>{
          'date': '2026-12-14',
          'lacis': 420.0,
          'worker': 40.0,
          'daily_profit': 380.0,
          'created_at': nowIso,
          'updated_at': nowIso,
        }
      ),
      (
        'shop_expenses',
        'cycle-se-$stamp',
        <String, Object?>{
          'uuid': 'cycle-se-$stamp',
          'date': '2026-12-14',
          'amount': 60.0,
          'note': 'منظفات',
          'created_at': nowIso,
        }
      ),
      (
        'shop_goods',
        'cycle-sg-$stamp',
        <String, Object?>{
          'uuid': 'cycle-sg-$stamp',
          'date': '2026-12-14',
          'amount': 500.0,
          'note': 'سلع المحل',
          'created_at': nowIso,
        }
      ),
      (
        'home_expenses',
        'cycle-hx-$stamp',
        <String, Object?>{
          'uuid': 'cycle-hx-$stamp',
          'date': '2026-12-14',
          'amount': 75.25,
          'note': 'خبز ولبن',
          'created_at': nowIso,
        }
      ),
      (
        'home_income',
        'cycle-hi-$stamp',
        <String, Object?>{
          'uuid': 'cycle-hi-$stamp',
          'date': '2026-12-14',
          'amount': 180.0,
          'note': 'دخل إضافي',
          'created_at': nowIso,
        }
      ),
      (
        'openings',
        'bank',
        <String, Object?>{'box': 'bank', 'amount': 7000.0}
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
    expect(await const OpLog().pendingCount(dbA), rows.length);
    _say(3, 'PASS', 'كُتبت ${rows.length} عمليات محلياً (محل/بيت/بنك)');

    final push = SyncCoordinator(
      service: devA,
      account: sessionA,
      rest: client,
    );
    await push.syncNow();
    push.dispose();
    expect(await const OpLog().pendingCount(dbA), 0,
        reason: 'بقيت عمليات دون رفع');

    final serverRows1 = await client.pullOps(session: _raw(sessionA));
    expect(serverRows1.length, greaterThanOrEqualTo(rows.length));
    expect('$serverRows1', isNot(contains('380.0')),
        reason: 'قيمة مالية ظاهرة على الخادم');
    expect('$serverRows1', isNot(contains('خبز')), reason: 'نص ظاهر على الخادم');
    final opsAfterWrite = serverRows1.length;
    _say(3, 'PASS', 'الخادم استلم $opsAfterWrite عملية مشفّرة (لا أرقام ولا نصوص)');

    final keyringBefore = jsonEncode(await client.fetchKeyring(_raw(sessionA)));
    final mkBefore = base64Encode(sessionA.masterKey);
    await devA.close();

    // ── 2+4) الخروج والدخول مجدداً بجهاز/قاعدة جديدة ───────────────────────
    final devB = DatabaseService(p.join(root.path, 'cycle_b.db'));
    final svcB = AccountService(rest: client, db: devB);
    final sessionB = await svcB.loginWithEmailPassword(
      email: email,
      password: pass,
      deviceName: 'جهاز الدورة ب',
    );
    expect(sessionB.userId, sessionA.userId, reason: 'حساب مختلف');
    expect(await client.fetchKeyring(_raw(sessionB)), isNotNull);
    expect(sessionB.masterKey, sessionA.masterKey,
        reason: 'المفتاح الرئيسي لم يُستعد عند الدخول');
    _say(2, 'PASS', 'دخول ناجح بنفس user_id');
    _say(4, 'PASS',
        'خروج+دخول من جهاز جديد: نفس masterKey (${sessionB.deviceId != sessionA.deviceId ? "جهاز مختلف" : "نفس الجهاز"})');

    final pull = SyncCoordinator(
      service: devB,
      account: sessionB,
      rest: client,
    );
    await pull.syncNow();
    pull.dispose();
    final dbB = await devB.database;
    final shopDay = await dbB.query('shop_days');
    final homeExp = await dbB.query('home_expenses');
    final bank = await dbB
        .query('openings', where: 'box = ?', whereArgs: <Object?>['bank']);
    expect(shopDay, hasLength(1), reason: 'المحل لم يُستعد');
    expect((shopDay.first['daily_profit'] as num).toDouble(), 380.0);
    expect(homeExp, hasLength(1), reason: 'البيت لم يُستعد');
    expect(bank, hasLength(1), reason: 'البنك لم يُستعد');
    expect((bank.first['amount'] as num).toDouble(), 7000.0);
    _say(4, 'PASS', 'البيانات عادت بعد الدخول: محل 380.0 · بيت 75.25 · بنك 7000.0');
    await devB.close();

    // ── 5) طلب استعادة كلمة المرور عبر البريد ──────────────────────────────
    final devC = DatabaseService(p.join(root.path, 'cycle_c.db'));
    final svcC = AccountService(rest: client, db: devC);
    var requestAccepted = false;
    try {
      await svcC.requestPasswordResetLink(email);
      requestAccepted = true;
      _say(5, 'PASS', 'الخادم قبل طلب الاستعادة (202)');
    } on HttpTransportException catch (e) {
      _say(5, 'FAIL', 'الخادم رفض الطلب: HTTP ${e.statusCode}');
    }
    expect(requestAccepted, isTrue, reason: 'طلب الاستعادة لم يُقبل');

    // ── 6) فتح التطبيق من الرابط ───────────────────────────────────────────
    // لا يمكن إثبات «الضغط في Gmail» من CI: يحتاج جهازاً ومستخدمًا.
    _say(6, 'BLOCKED',
        'فتح التطبيق من رابط Gmail لا يُقبل إثباته إلا على الجهاز (أُثبت في الجولة 12)');

    // ── 7) تغيير كلمة المرور = إعادة لفّ نفس المفتاح ────────────────────────
    final keys = WrappedKeySet.fromJson((await client.fetchKeyring(_raw(sessionB)))!);
    final rewrapped = Keyring.rewrapPassword(
      keys: keys,
      masterKey: sessionB.masterKey,
      password: newPass,
      userId: sessionB.userId,
      iterations: keys.iterations,
    );
    expect(rewrapped.wrappedByRecovery, keys.wrappedByRecovery,
        reason: 'تغيير الكود غيّر مغلف مفتاح الاسترجاع');
    expect(rewrapped.keyVersion, keys.keyVersion,
        reason: 'تغيير الكود دوّر الإصدار');
    await client.upsertKeyring(
      session: _raw(sessionB),
      keyring: rewrapped.toJson(),
    );
    await client.updatePassword(session: _raw(sessionB), password: newPass);
    _say(7, 'PASS',
        'الكود تغيّر: keyVersion=${rewrapped.keyVersion} ومغلف الاسترجاع لم يتغيّر');

    // القديم مرفوض، الجديد يفتح.
    final devOld = DatabaseService(p.join(root.path, 'cycle_old.db'));
    final svcOld = AccountService(rest: client, db: devOld);
    await expectLater(
      svcOld.loginWithEmailPassword(
        email: email,
        password: pass,
        deviceName: 'جهاز الكود القديم',
      ),
      throwsA(isA<AccountException>()),
    );
    await devOld.close();
    _say(7, 'PASS', 'الكود القديم مرفوض على الخادم');

    // ── 8) بقاء البيانات بعد تغيير الكود ───────────────────────────────────
    final devD = DatabaseService(p.join(root.path, 'cycle_d.db'));
    final svcD = AccountService(rest: client, db: devD);
    final sessionD = await svcD.loginWithEmailPassword(
      email: email,
      password: newPass,
      deviceName: 'جهاز الدورة د',
    );
    expect(sessionD.userId, sessionA.userId);
    expect(sessionD.masterKey, sessionA.masterKey,
        reason: 'تغيير الكود أفقد المفتاح الرئيسي');
    expect(base64Encode(sessionD.masterKey), mkBefore);
    expect(jsonEncode(await client.fetchKeyring(_raw(sessionD))), isNot(keyringBefore));

    final pull2 = SyncCoordinator(
      service: devD,
      account: sessionD,
      rest: client,
    );
    await pull2.syncNow();
    pull2.dispose();
    final dbD = await devD.database;
    final opsAfterChange = (await client.pullOps(session: _raw(sessionD))).length;
    expect(opsAfterChange, opsAfterWrite, reason: 'عدد العمليات تغيّر بعد تغيير الكود');
    expect(await dbD.query('shop_days'), hasLength(1));
    expect(await dbD.query('home_expenses'), hasLength(1));
    final bankD = await dbD
        .query('openings', where: 'box = ?', whereArgs: <Object?>['bank']);
    expect(bankD, hasLength(1));
    expect((bankD.first['amount'] as num).toDouble(), 7000.0);
    expect(base64Encode(sessionD.masterKey), mkBefore,
        reason: 'المفتاح تغيّر بعد إعادة اللف');
    _say(8, 'PASS',
        'البيانات سليمة بعد تغيير الكود: ops=$opsAfterChange (قبل=$opsAfterWrite) · نفس masterKey · البنك 7000.0');
    await devD.close();

    // ── ملخص قابل للقراءة الآلية ───────────────────────────────────────────
    // ignore: avoid_print
    print('CYCLE SUMMARY user=${sessionA.userId} ops=$opsAfterWrite '
        'keyVersion=${rewrapped.keyVersion} sameKey=true email=$email');
  }, skip: missing, timeout: const Timeout(Duration(minutes: 10)));
}
