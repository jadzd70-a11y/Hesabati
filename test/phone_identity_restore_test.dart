import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_coordinator.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// «حساب مثل فيسبوك»: رقم الهاتف هو الهوية، وكلمة المرور تفتح كل شيء.
///
/// السيناريو المُختبَر آلياً = حذف التطبيق ثم تثبيته على هاتف آخر:
///  1) جهاز أول: تسجيل برقم + كلمة مرور، ثم بيانات مالية مرفوعة.
///  2) «جهاز جديد»: مجلد وقاعدة فارغان تماماً (لا شيء من الجهاز القديم).
///  3) دخول بالرقم + كلمة المرور فقط ⇒ نفس المستخدم، نفس المفتاح الرئيسي.
///  4) سحب البيانات ⇒ المحل والبيت والأرصدة تعود.
///  5) كلمة مرور خاطئة ⇒ رفض واضح، وبلا جلسة محفوظة.
///  6) تسجيل نفس الرقم مرة ثانية ⇒ لا يُنشأ حساب ثانٍ.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;

  const phone = '+212661998877';
  const password = 'MyDailyPass123';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_phoneid_');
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

  test('هاتف جديد: رقم + كلمة مرور يستعيد الحساب وكل البيانات بلا مفتاح استرجاع',
      () async {
    // ---- الجهاز الأول ----
    final oldDevice = device('old.db');
    final oldRest = rest();
    final oldAccount = AccountService(rest: oldRest, db: oldDevice);
    final created = await oldAccount.registerWithPhonePassword(
      phone: phone,
      password: password,
      deviceName: 'الهاتف القديم',
      iterations: 200,
    );
    expect(created.recoveryKey, isNotEmpty, reason: 'احتياطي فقط، لا يُطلب للدخول');

    final oldDb = await oldDevice.database;
    await oldDb.insert('shop_days', <String, Object?>{
      'date': '2026-12-10',
      'lacis': 300.0,
      'worker': 30.0,
      'daily_profit': 270.0,
      'created_at': '2026-12-10T08:00:00Z',
      'updated_at': '2026-12-10T08:00:00Z',
    });
    await OpRecorder().record(
      oldDb,
      entity: 'shop_days',
      entityKey: '2026-12-10',
      type: OpType.insert,
      after: <String, Object?>{
        'date': '2026-12-10',
        'lacis': 300.0,
        'worker': 30.0,
        'daily_profit': 270.0,
        'created_at': '2026-12-10T08:00:00Z',
        'updated_at': '2026-12-10T08:00:00Z',
      },
    );
    // بيانات البيت + رصيد البنك + سجل التعديلات: المطلوب أن تعود كلها أيضاً.
    await oldDb.insert('home_expenses', <String, Object?>{
      'uuid': 'hx-1', 'date': '2026-12-11', 'amount': 45.5, 'note': 'خبز',
      'created_at': '2026-12-11T09:00:00Z',
    });
    await OpRecorder().record(
      oldDb,
      entity: 'home_expenses',
      entityKey: 'hx-1',
      type: OpType.insert,
      after: <String, Object?>{
        'uuid': 'hx-1', 'date': '2026-12-11', 'amount': 45.5, 'note': 'خبز',
        'created_at': '2026-12-11T09:00:00Z',
      },
    );
    await oldDb.insert('openings', <String, Object?>{'box': 'bank', 'amount': 5000.0});
    await OpRecorder().record(
      oldDb,
      entity: 'openings',
      entityKey: 'bank',
      type: OpType.insert,
      after: <String, Object?>{'box': 'bank', 'amount': 5000.0},
    );
    await oldDb.insert('audit_log', <String, Object?>{
      'uuid': 'au-1', 'entity': 'home_expenses', 'action': 'create',
      'details': 'إضافة مصروف', 'created_at': '2026-12-11T09:00:01Z',
    });
    await OpRecorder().record(
      oldDb,
      entity: 'audit_log',
      entityKey: 'au-1',
      type: OpType.insert,
      after: <String, Object?>{
        'uuid': 'au-1', 'entity': 'home_expenses', 'action': 'create',
        'details': 'إضافة مصروف', 'created_at': '2026-12-11T09:00:01Z',
      },
    );

    final push = SyncCoordinator(
      service: oldDevice,
      account: created.session,
      rest: oldRest,
    );
    addTearDown(push.dispose);
    await push.syncNow();
    expect(server.ops, hasLength(4),
        reason: 'لم تُرفع كل البيانات من الجهاز الأول');
    await oldDevice.close();

    // ---- «حذف التطبيق» ثم هاتف جديد ----
    final newDir = await Directory.systemTemp.createTemp('hesabati_newphone_');
    addTearDown(() {
      if (newDir.existsSync()) newDir.deleteSync(recursive: true);
    });
    final newAuth = AuthRepository(newDir.path);
    final registered = await newAuth.register(
      name: 'يوسف',
      phone: phone,
      pin: '1234',
    );
    expect(registered.ok, isTrue, reason: 'تعذّر إنشاء الملف المحلي');
    final account = registered.account!;

    final newService = DatabaseService(newAuth.ledgerPathFor(account.id));
    final newRest = rest();
    final cloud = AccountService(rest: newRest, db: newService);

    final session = await cloud.loginWithPhonePassword(
      phone: phone,
      password: password,
      deviceName: 'الهاتف الجديد',
    );

    expect(session.userId, created.session.userId, reason: 'حساب مختلف!');
    expect(session.masterKey, created.session.masterKey,
        reason: 'المفتاح الرئيسي اختلف — البيانات لن تُفكّ');
    expect(session.deviceId, isNot(created.session.deviceId));
    expect(await cloud.hasLinkedAccount(), isTrue);

    final pull = SyncCoordinator(service: newService, account: session, rest: newRest);
    addTearDown(pull.dispose);
    await pull.syncNow();

    final newDb = await newService.database;
    final days = await newDb.query('shop_days');
    expect(days, hasLength(1), reason: 'بيانات المحل لم تصل إلى الهاتف الجديد');
    expect((days.first['daily_profit'] as num).toDouble(), 270.0);

    final home = await newDb.query('home_expenses');
    expect(home, hasLength(1), reason: 'مصروف البيت لم يصل');
    expect((home.first['amount'] as num).toDouble(), 45.5);

    final bank = await newDb.query('openings', where: 'box = ?', whereArgs: ['bank']);
    expect(bank, hasLength(1), reason: 'رصيد البنك لم يصل');
    expect((bank.first['amount'] as num).toDouble(), 5000.0);

    // سجل التعديلات: الحدث المُسجَّل على الجهاز القديم يجب أن يصل بعينه.
    // (قد يُضاف صف إضافي من إعادة بناء المرآة المشتقة — وهو حدث محلي مشروع،
    // لذلك نتحقق من وصول الحدث نفسه لا من العدد الكلي.)
    final audit = await newDb.query('audit_log');
    expect(audit.where((r) => r['uuid'] == 'au-1'), hasLength(1),
        reason: 'سجل التعديلات لم يصل');
    expect(audit, isNotEmpty);

    expect(await const OpLog().pendingCount(newDb), 0);

    await newService.close();
  });

  test('كلمة مرور خاطئة: لا تفتح الحساب، ولا تُغيّر المفتاح ولا مغلّفاته', () async {
    final d = device('a.db');
    final account = AccountService(rest: rest(), db: d);
    final created = await account.registerWithPhonePassword(
      phone: '+212661000111',
      password: 'CorrectPass123',
      deviceName: 'هاتف',
      iterations: 200,
    );
    final keyringBefore = jsonEncode(server.keyrings);
    final masterKeyBefore = created.session.masterKey;
    await d.close();

    final d2 = device('b.db');
    final second = AccountService(rest: rest(), db: d2);
    await expectLater(
      second.loginWithPhonePassword(
        phone: '+212661000111',
        password: 'WrongPass123',
        deviceName: 'هاتف آخر',
      ),
      throwsA(isA<AccountException>()),
    );
    expect(await second.hasLinkedAccount(), isFalse,
        reason: 'لا تُحفظ جلسة بعد فشل الدخول');
    expect(jsonEncode(server.keyrings), keyringBefore,
        reason: 'محاولة فاشلة عدّلت مغلّفات المفاتيح على الخادم');

    // والدخول الصحيح بعده يعيد المفتاح نفسه حرفياً — لا تدوير ولا تغيير.
    final session = await second.loginWithPhonePassword(
      phone: '+212661000111',
      password: 'CorrectPass123',
      deviceName: 'هاتف آخر',
    );
    expect(session.masterKey, masterKeyBefore,
        reason: 'المفتاح تغيّر بعد محاولة فاشلة');
    expect(session.userId, created.session.userId);
    await d2.close();
  });

  test('تسجيل انقطع بعد إنشاء المستخدم على الخادم: الإعادة تُكمل بلا حساب ثانٍ',
      () async {
    const phone = '+212661777999';
    const pass = 'PartialPass123';
    final d = device('p.db');
    final account = AccountService(rest: rest(), db: d);

    // الخادم ينشئ المستخدم ثم ينقطع الرد ⇒ الواجهة ترى فشلاً ولا مفاتيح.
    server.dropAfterPath = '/auth/v1/signup';
    await expectLater(
      account.registerWithPhonePassword(
        phone: phone,
        password: pass,
        deviceName: 'هاتف',
        iterations: 200,
      ),
      throwsA(anything),
    );
    expect(server.usersByEmail, hasLength(1));
    expect(server.keyrings, isEmpty);

    // إعادة المحاولة: 422 «موجود» ⇒ يكمل على نفس المستخدم بدل حساب جديد.
    server.dropAfterPath = null;
    final created = await account.registerWithPhonePassword(
      phone: phone,
      password: pass,
      deviceName: 'هاتف',
      iterations: 200,
    );
    expect(created.recoveryKey, isNotEmpty);
    expect(server.usersByEmail, hasLength(1), reason: 'أُنشئ حساب ثانٍ');
    expect(server.keyrings, hasLength(1), reason: 'لم تُرفع المفاتيح');
    await d.close();

    // وجهاز آخر يدخل ويتأكد أن المفتاح نفسه.
    final d2 = device('p2.db');
    final other = AccountService(rest: rest(), db: d2);
    final session = await other.loginWithPhonePassword(
      phone: phone,
      password: pass,
      deviceName: 'هاتف آخر',
    );
    expect(session.masterKey, created.session.masterKey);
    await d2.close();
  });

  test('لا يُنشأ حساب ثانٍ إذا كان الرقم مرتبطاً بحساب', () async {
    final d = device('c.db');
    final account = AccountService(rest: rest(), db: d);
    await account.registerWithPhonePassword(
      phone: '+212661222333',
      password: 'FirstPass123',
      deviceName: 'هاتف',
      iterations: 200,
    );

    await expectLater(
      account.registerWithPhonePassword(
        phone: '+212661222333',
        password: 'OtherPass123',
        deviceName: 'هاتف ثانٍ',
        iterations: 200,
      ),
      throwsA(
        isA<AccountException>().having(
          (e) => e.message,
          'message',
          contains('مرتبط بحساب'),
        ),
      ),
    );
    // الخادم ما زال يحمل مستخدماً واحداً لهذا الرقم.
    expect(server.usersByEmail.length, 1);
    await d.close();
  });
}
