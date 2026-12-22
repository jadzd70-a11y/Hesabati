import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// إصلاح B (الخروج الحقيقي) + جزء من P8 (سحب الجلسات الأخرى).
///
/// قبل الإصلاح: `signOut` كان يمسح الحالة المحلية فقط، وجلسة الخادم تبقى
/// صالحة إلى الأبد (لا انتهاء بالخمول، ولا مُهلة زمنية في إعدادات المشروع).
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;
  late SupabaseRestClient rest;

  const rounds = 600; // تسريع KDF داخل الاختبار فقط
  const email = 'owner@hesabati.test';
  const password = 'كلمة-قوية-1';

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_logout_');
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

  Future<AccountService> serviceWithAccount(String name) async {
    final db = DatabaseService(p.join(dir.path, '$name.db'));
    await db.database;
    final service = AccountService(rest: rest, db: db);
    await service.register(
      email: email,
      password: password,
      deviceName: 'هاتف أ',
      iterations: rounds,
    );
    return service;
  }

  test('الخروج يُلغي الجلسة على الخادم (scope=local) ثم يمسح المحلي', () async {
    final service = await serviceWithAccount('a');
    expect(server.logoutCalls, 0, reason: 'لا خروج قبل أن يطلبه المستخدم');
    final keyringBefore = server.keyrings['user-1']!.toString();
    final devicesBefore = server.devices.length;

    expect(await service.hasLinkedAccount(), isTrue);
    await service.signOut();

    expect(server.logoutCalls, 1,
        reason: 'الخروج لم يصل إلى الخادم — الجلسة تبقى صالحة');
    expect(server.logoutScopes.single, 'local',
        reason: 'الخروج العادي يلغي جلسته فقط');
    expect(await service.hasLinkedAccount(), isFalse,
        reason: 'رموز الجلسة لم تُمسح محلياً');
    // لا شيء مالي أو تشفيري تغيّر:
    expect(server.keyrings['user-1']!.toString(), keyringBefore);
    expect(server.devices, hasLength(devicesBefore));

    await service.db.close();
  });

  test('الخروج بلا شبكة: لا يفشل، ويمسح الحالة المحلية', () async {
    final service = await serviceWithAccount('b');
    server.offline = true;

    await service.signOut();

    expect(await service.hasLinkedAccount(), isFalse);
    server.offline = false;
    await service.db.close();
  });

  test('logoutOtherSessions: scope=others مع إبقاء الجلسة الحالية', () async {
    final service = await serviceWithAccount('c');

    await service.logoutOtherSessions();

    expect(server.logoutCalls, 1);
    expect(server.logoutScopes.single, 'others',
        reason: 'يجب ألا يكون global: الحالي يبقى صالحاً');
    expect(await service.hasLinkedAccount(), isTrue,
        reason: 'سحب الجلسات الأخرى يجب ألا يمسّ جلستنا');

    await service.db.close();
  });

  test('الخروج مرتين لا يفشل ولا يُرسل نداءً ثانياً بلا جلسة', () async {
    final service = await serviceWithAccount('d');
    await service.signOut();
    await service.signOut();
    expect(server.logoutCalls, 1, reason: 'لا جلسة ⇒ لا نداء');

    await service.db.close();
  });
}
