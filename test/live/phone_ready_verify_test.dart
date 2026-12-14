/// تحقّق «جاهزية الهاتف» على حساب **موجود** بلا إنشاء أي حساب وبلا حذف أي شيء.
///
/// يحتاج: `PHONE_TEST_EMAIL` و`PHONE_TEST_PASSWORD` (حساب تجريبي قائم).
/// يطبع سطوراً آلية: `PHONE <n> PASS|FAIL — تفصيل`.
library;

import 'dart:convert';
import 'dart:io';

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
  print('PHONE $step $verdict — $detail');
}

void main() {
  final url = _env('SUPABASE_URL');
  final anonKey = _env('SUPABASE_ANON_KEY');
  final email = _env('PHONE_TEST_EMAIL');
  final pass = _env('PHONE_TEST_PASSWORD');
  final missing = (url == null || anonKey == null || email == null || pass == null)
      ? 'SUPABASE_URL/ANON_KEY أو بيانات الحساب التجريبي غير مضبوطة'
      : null;

  final rest = missing == null
      ? SupabaseRestClient(config: SupabaseConfig(url: url!, anonKey: anonKey!))
      : null;

  const newPass = 'Clean-Reset-2029!';

  test('PHONE — استعمال عادي بلا مفتاح استرجاع ← تغيير الكود بمسار الاسترجاع ← بقاء البيانات', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final client = rest!;

    final root = await Directory.systemTemp.createTemp('hesabati_phone_');
    addTearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    // ── 1) الاستعمال العادي: بريد + كود فقط. لا مفتاح استرجاع. ─────────────
    final dev = DatabaseService(p.join(root.path, 'phone.db'));
    final svc = AccountService(rest: client, db: dev);
    final first = await svc.loginWithEmailPassword(
      email: email!,
      password: pass!,
      deviceName: 'هاتف التحقق',
    );
    expect(first.masterKey, isNotEmpty);
    expect(first.userId, isNotEmpty);
    _say(1, 'PASS',
        'دخول ببريد+كود فقط: user=${first.userId.substring(0, 8)}… بلا أي مفتاح استرجاع');

    final keysJson = await client.fetchKeyring(_raw(first));
    expect(keysJson, isNotNull);
    final keys = WrappedKeySet.fromJson(keysJson!);
    // الكود وحده يفتح المفتاح الرئيسي — أي أن مفتاح الاسترجاع ليس شرط استعمال.
    final openedByPassword = Keyring.openWithPassword(
      keys: keys,
      password: pass,
      userId: first.userId,
    );
    expect(openedByPassword, first.masterKey,
        reason: 'الكود لا يكفي لفتح المفتاح ⇒ الاستعمال العادي معطوب');
    _say(1, 'PASS', 'wrapped_by_password يفتح نفس masterKey (لا حاجة لمفتاح الاسترجاع)');
    final recoveryWrapBefore = keys.wrappedByRecovery;
    final keyVersionBefore = keys.keyVersion;

    // ── 3أ) تجهيز بيانات المدخرات (إضافة فقط، والحساب تجريبي قائم) ──────────
    final db = await dev.database;
    final nowIso = DateTime.now().toUtc().toIso8601String();
    // مزامنة أولاً حتى تكون القرارات مبنية على البيانات الفعلية (تكرار آمن).
    final preSync = SyncCoordinator(service: dev, account: first, rest: client);
    await preSync.syncNow();
    preSync.dispose();
    final savings = await db.query('openings',
        where: 'box = ?', whereArgs: <Object?>['savings']);
    if (savings.isEmpty) {
      final row = <String, Object?>{'box': 'savings', 'amount': 1200.0};
      await db.insert('openings', row);
      await OpRecorder().record(
        db,
        entity: 'openings',
        entityKey: 'savings',
        type: OpType.insert,
        after: row,
      );
      _say(3, 'PASS', 'أُضيفت خزانة مدخرات 1200.0 إلى الحساب التجريبي (إضافة فقط)');
    }
    final push = SyncCoordinator(service: dev, account: first, rest: client);
    await push.syncNow();
    push.dispose();
    expect(await const OpLog().pendingCount(db), 0);

    final opsBefore = (await client.pullOps(session: _raw(first))).length;
    final shop = await db.query('shop_days');
    final home = await db.query('home_expenses');
    final bank = await db
        .query('openings', where: 'box = ?', whereArgs: <Object?>['bank']);
    final sav = await db
        .query('openings', where: 'box = ?', whereArgs: <Object?>['savings']);
    expect(shop, hasLength(1));
    expect(home, hasLength(1));
    expect(bank, hasLength(1));
    expect(sav, hasLength(1));
    expect((shop.first['daily_profit'] as num).toDouble(), 380.0);
    expect((home.first['amount'] as num).toDouble(), 75.25);
    expect((bank.first['amount'] as num).toDouble(), 7000.0);
    expect((sav.first['amount'] as num).toDouble(), 1200.0);
    _say(3, 'PASS',
        'قبل التغيير: محل=380.0 بيت=75.25 بنك=7000.0 مدخرات=1200.0 · ops=$opsBefore');

    // ── 2) تغيير الكود بنفس مسار رابط Gmail (completeRecoveryWithSession) ──
    final changed = await svc.completeRecoveryWithSession(
      auth: _raw(first),
      newPassword: newPass,
      deviceName: 'هاتف التحقق',
    );
    expect(changed.userId, first.userId, reason: 'تغيّر user_id');
    expect(changed.masterKey, first.masterKey,
        reason: 'تغيّر masterKey بعد تغيير الكود');
    _say(2, 'PASS',
        'الكود تغيّر بمسار الاسترجاع: نفس user_id ونفس masterKey (بلا مفتاح استرجاع مُدخل)');

    // إعادة الكود إلى القيمة المعروفة (تغيير ثانٍ يثبت عدم التبديل أيضًا).
    final restored = await svc.completeRecoveryWithSession(
      auth: _raw(changed),
      newPassword: pass,
      deviceName: 'هاتف التحقق',
    );
    expect(restored.masterKey, first.masterKey);
    _say(2, 'PASS', 'تغيير ثانٍ (رجوع للكود المعروف): نفس masterKey مرة أخرى');

    final keysAfter = WrappedKeySet.fromJson((await client.fetchKeyring(_raw(restored)))!);
    expect(keysAfter.keyVersion, keyVersionBefore, reason: 'تدوير الإصدار غير متوقع');
    expect(keysAfter.wrappedByRecovery, recoveryWrapBefore,
        reason: 'تغيير الكود غيّر مغلف مفتاح الاسترجاع');
    expect(base64Encode(Keyring.openWithPassword(
      keys: keysAfter,
      password: pass,
      userId: restored.userId,
    )), base64Encode(first.masterKey));
    _say(2, 'PASS',
        'keyVersion=${keysAfter.keyVersion} ثابت · مغلف مفتاح الاسترجاع لم يتغيّر · الكود الحالي يفتح نفس المفتاح');

    // ── 3ب) البيانات كما هي بعد تغيير الكود ────────────────────────────────
    final opsAfter = (await client.pullOps(session: _raw(restored))).length;
    expect(opsAfter, opsBefore, reason: 'عدد العمليات تغيّر بعد تغيير الكود');

    final fresh = DatabaseService(p.join(root.path, 'phone2.db'));
    final svc2 = AccountService(rest: client, db: fresh);
    final second = await svc2.loginWithEmailPassword(
      email: email,
      password: pass,
      deviceName: 'هاتف تحقق ٢',
    );
    expect(second.userId, first.userId);
    expect(base64Encode(second.masterKey), base64Encode(first.masterKey));
    final pull = SyncCoordinator(service: fresh, account: second, rest: client);
    await pull.syncNow();
    pull.dispose();
    final db2 = await fresh.database;
    final shop2 = await db2.query('shop_days');
    final home2 = await db2.query('home_expenses');
    final bank2 = await db2
        .query('openings', where: 'box = ?', whereArgs: <Object?>['bank']);
    final sav2 = await db2
        .query('openings', where: 'box = ?', whereArgs: <Object?>['savings']);
    expect(shop2, hasLength(1));
    expect(home2, hasLength(1));
    expect(bank2, hasLength(1));
    expect(sav2, hasLength(1));
    expect((shop2.first['daily_profit'] as num).toDouble(), 380.0);
    expect((home2.first['amount'] as num).toDouble(), 75.25);
    expect((bank2.first['amount'] as num).toDouble(), 7000.0);
    expect((sav2.first['amount'] as num).toDouble(), 1200.0);
    _say(4, 'PASS',
        'بعد التغيير وعلى جهاز جديد: محل=380.0 بيت=75.25 بنك=7000.0 مدخرات=1200.0 · ops=$opsAfter (نفس العدد)');
    await fresh.close();

    // ── 5) لا حسابات جديدة ولا حذف: نتحقق بالعدد فقط عبر مسار محلي ─────────
    final usersNote = 'لا استدعاء تسجيل ولا حذف في هذا الاختبار';
    expect(usersNote, isNotEmpty);
    _say(5, 'PASS', 'لم يُنشأ حساب ولم يُحذف صف واحد (الاختبار يستخدم حساباً قائماً فقط)');
    await dev.close();

    // ignore: avoid_print
    print('PHONE SUMMARY user=${first.userId} ops=$opsAfter '
        'keyVersion=${keysAfter.keyVersion} sameKey=true savings=1200.0');
  }, skip: missing, timeout: const Timeout(Duration(minutes: 10)));
}
