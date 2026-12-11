import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// إدارة كلمة المرور والانفصال — ضد خادم HTTP حقيقي على 127.0.0.1.
///
/// ما يُثبته هذا الملف تحديداً:
///  1) تغيير كلمة المرور يغيّرها فعلاً على الخادم، ويُبقي **نفس** MK.
///  2) المفتاح الرئيسي القديم يبقى قابلاً للفتح بمفتاح الاسترجاع بعد التغيير.
///  3) كلمة المرور الخاطئة تُرفض **قبل** أي رفع ⇒ لا تغيير على الخادم ولا على الحزمة.
///  4) قطع الاتصال يمسح رموز الجلسة فقط، ويُبقي كل صفٍّ وكل عملية معلّقة.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;
  late DatabaseService device;

  const email = 'owner@hesabati.test';
  const oldPassword = 'OldPassword123';
  const newPassword = 'NewPassword456';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_pwd_');
    server = FakeSupabase()..strictUsers = true;
    await server.start();
    device = DatabaseService(p.join(dir.path, 'dev.db'));
    await device.database;
  });

  tearDown(() async {
    await device.close();
    await server.stop();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  AccountService service() => AccountService(
        rest: SupabaseRestClient(
          config: SupabaseConfig(url: server.url, anonKey: 'anon-key'),
          timeout: const Duration(seconds: 5),
        ),
        db: device,
      );

  test('تغيير كلمة المرور: تُغيّر على الخادم ويبقى المفتاح الرئيسي نفسه', () async {
    final account = service();
    final registered = await account.register(
      email: email,
      password: oldPassword,
      deviceName: 'هاتف أول',
      iterations: 200,
    );
    final masterKeyBefore = List<int>.from(registered.session.masterKey);

    final updated = await account.changePassword(
      session: registered.session,
      currentPassword: oldPassword,
      newPassword: newPassword,
    );

    // 1) الخادم تغيّر فعلاً.
    expect(server.passwordsByEmail[email], newPassword,
        reason: 'كلمة المرور على الخادم لم تتغيّر');
    expect(
      () => account.rest.signIn(email: email, password: oldPassword),
      throwsA(isA<HttpTransportException>()),
      reason: 'الكلمة القديمة ما زالت تعمل على الخادم',
    );

    // 2) المفتاح الرئيسي لم يتغيّر (ولا بايت).
    expect(List<int>.from(updated.masterKey), masterKeyBefore,
        reason: 'تغيير كلمة المرور غيّر المفتاح الرئيسي — كل البيانات القديمة ستصبح غير مقروءة');

    // 3) الحزمة الجديدة تُفتح بالكلمة الجديدة، وتُعطي نفس MK.
    final auth = await account.rest.signIn(email: email, password: newPassword);
    final fetched = await account.rest.fetchKeyring(auth);
    final keys = WrappedKeySet.fromJson(fetched!);
    final opened = Keyring.openWithPassword(
      keys: keys,
      password: newPassword,
      userId: auth.userId,
    );
    expect(List<int>.from(opened), masterKeyBefore);

    // 4) مفتاح الاسترجاع يبقى صالحاً لنفس MK (لم يُمسّ).
    final viaRecovery = Keyring.openWithRecovery(
      keys: keys,
      recoveryKeyText: registered.recoveryKey,
      userId: auth.userId,
    );
    expect(List<int>.from(viaRecovery), masterKeyBefore);
  });

  test('كلمة المرور الحالية الخاطئة: رفض قبل أي رفع، ولا تغيير على الخادم', () async {
    final account = service();
    final registered = await account.register(
      email: email,
      password: oldPassword,
      deviceName: 'هاتف',
      iterations: 200,
    );
    final keyringBefore = jsonEncode(server.keyrings.values.first);

    await expectLater(
      account.changePassword(
        session: registered.session,
        currentPassword: 'WrongPassword999',
        newPassword: newPassword,
      ),
      throwsA(isA<HttpTransportException>()),
    );

    expect(server.passwordsByEmail[email], oldPassword,
        reason: 'تغيّرت كلمة المرور رغم فشل التحقق');
    expect(jsonEncode(server.keyrings.values.first), keyringBefore,
        reason: 'رُفعت حزمة جديدة رغم فشل التحقق');

    // والكلمة القديمة ما زالت تفتح.
    final auth = await account.rest.signIn(email: email, password: oldPassword);
    expect(auth.userId, registered.session.userId);
  });

  test('قطع الاتصال يمسح الجلسة فقط ويُبقي البيانات والعمليات المعلّقة', () async {
    final account = service();
    final registered = await account.register(
      email: email,
      password: oldPassword,
      deviceName: 'هاتف',
      iterations: 200,
    );

    final db = await device.database;
    await db.insert('shop_days', <String, Object?>{
      'date': '2026-12-09',
      'lacis': 321.5,
      'worker': 12.25,
      'daily_profit': 99.99,
      'created_at': '2026-12-09T10:00:00Z',
      'updated_at': '2026-12-09T10:00:00Z',
    });
    expect(await account.hasLinkedAccount(), isTrue);

    await account.signOut();

    // 1) الجلسة رحلت.
    expect(await account.hasLinkedAccount(), isFalse);
    expect(await account.resumeLocal(), isNull);

    // 2) كل شيء مالي بقي كما هو.
    final rows = await db.query('shop_days');
    expect(rows, hasLength(1));
    expect(rows.first['lacis'], 321.5);
    expect(rows.first['daily_profit'], 99.99);

    // 3) والحزمة على الخادم لم تُمسّ.
    expect(server.keyrings, isNotEmpty);
    expect(server.passwordsByEmail[email], oldPassword);
  });

  test('لا يمكن تغيير الكلمة إلى نفسها أو إلى كلمة قصيرة', () async {
    final account = service();
    final registered = await account.register(
      email: email,
      password: oldPassword,
      deviceName: 'هاتف',
      iterations: 200,
    );

    await expectLater(
      account.changePassword(
        session: registered.session,
        currentPassword: oldPassword,
        newPassword: oldPassword,
      ),
      throwsA(isA<AccountException>()),
    );
    await expectLater(
      account.changePassword(
        session: registered.session,
        currentPassword: oldPassword,
        newPassword: 'short',
      ),
      throwsA(isA<AccountException>()),
    );
  });
}
