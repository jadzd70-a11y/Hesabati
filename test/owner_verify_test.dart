import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/owner_access.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/cloud_sync_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/owner_service.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// R54 — سبب اختفاء تبويبي «السلع» و«لوحة ترقيم السيارات» على الهاتف.
///
/// هذه الاختبارات تُثبت ثلاث حقائق على خادم HTTP حقيقي:
///  1. قرار المالك يأتي من الخادم، و`ownerUid` (مصدر إظهار التبويبين) يصبح
///     غير فارغ عند الإقلاع العادي (استئناف الجلسة) — وهو المسار الذي كان
///     مُعطّلاً في 1.2.4.
///  2. مسار احتياطي عبر `owner_identities` يكفي وحده إن لم تعرف نسخة
///     PostgREST الدالة `is_owner` بعد (404 PGRST202).
///  3. الفشل العابر (لا شبكة) لا يحذف التحقق المحفوظ، والرفض الصريح يحذفه.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late FakeSupabase server;
  late SupabaseRestClient rest;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_owner_');
    server = FakeSupabase()..userId = 'owner-uid';
    await server.start();
    rest = SupabaseRestClient(
      config: SupabaseConfig(url: server.url, anonKey: 'anon'),
    );
  });

  tearDown(() async {
    await server.stop();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<DatabaseService> device(String name) async {
    final service = DatabaseService(p.join(dir.path, '$name.db'));
    await service.database;
    return service;
  }

  group('OwnerService — سلسلة التحقق', () {
    test('دالة is_owner تقول نعم ⇒ مالك + ربط محلي محفوظ', () async {
      server.ownerIdentityUserId = 'owner-uid';
      final db = await device('a');
      final service = OwnerService(rest: rest, service: db);

      final status = await service.verify(userId: 'owner-uid', accessToken: 'tok');

      expect(status.isOwner, isTrue);
      expect(status.source, OwnerCheckSource.rpc);
      expect(status.error, isNull);
      expect(server.rpcIsOwnerCalls, 1);
      expect(await OwnerAccess.boundOwner(await db.database), 'owner-uid');
    });

    test('نسخة PostgREST لا تعرف الدالة (404) ⇒ التحقق ينجح عبر owner_identities',
        () async {
      server.ownerIdentityUserId = 'owner-uid';
      server.rpcIsOwnerMissing = true;
      final db = await device('b');
      final service = OwnerService(rest: rest, service: db);

      final status = await service.verify(userId: 'owner-uid', accessToken: 'tok');

      expect(status.isOwner, isTrue, reason: 'المسار الاحتياطي يجب أن يكفي');
      expect(status.source, OwnerCheckSource.table);
      // السبب الحقيقي يظهر (PGRST202) بدل إخفائه.
      expect(status.error, contains('PGRST202'));
      expect(await OwnerAccess.boundOwner(await db.database), 'owner-uid');
    });

    test('حساب ليس في owner_identities ⇒ ليس مالكاً ويُفكّ أي ربط سابق', () async {
      server.ownerIdentityUserId = null;
      final db = await device('c');
      final database = await db.database;
      await OwnerAccess.bind(database, 'owner-uid'); // ربط قديم (جهاز مستعمل)

      final status =
          await OwnerService(rest: rest, service: db).verify(userId: 'owner-uid', accessToken: 'tok');

      expect(status.isOwner, isFalse);
      expect(status.source, OwnerCheckSource.table);
      expect(await OwnerAccess.boundOwner(database), isNull);
    });

    test('فشل الشبكة مع تحقق محفوظ لنفس الهوية ⇒ يبقى مالكاً ويُعرض السبب', () async {
      server.ownerIdentityUserId = 'owner-uid';
      server.offline = true;
      final db = await device('d');
      final database = await db.database;
      await OwnerAccess.bind(database, 'owner-uid');

      final status =
          await OwnerService(rest: rest, service: db).verify(userId: 'owner-uid', accessToken: 'tok');

      expect(status.isOwner, isTrue);
      expect(status.source, OwnerCheckSource.cache);
      expect(status.error, isNotNull);
      expect(await OwnerAccess.boundOwner(database), 'owner-uid');
    });

    test('فشل الشبكة بلا تحقق محفوظ ⇒ ليس مالكاً والخطأ الحقيقي معروض', () async {
      server.offline = true;
      final db = await device('e');

      final status =
          await OwnerService(rest: rest, service: db).verify(userId: 'owner-uid', accessToken: 'tok');

      expect(status.isOwner, isFalse);
      expect(status.error, isNotNull);
      expect(status.error, isNot(contains('null')));
    });

    test('جلسة حساب آخر على نفس الجهاز لا ترى شيئاً', () async {
      server.ownerIdentityUserId = 'owner-uid';
      // الجلسة الحالية على الخادم تخصّ حساباً آخر (لا صف له في owner_identities).
      server.userId = 'someone-else';
      final db = await device('f');
      final database = await db.database;
      await OwnerAccess.bind(database, 'owner-uid');

      // الدالة تُرجع false، والجدول يعيد صف المالك الحقيقي ≠ هوية الجلسة.
      final status = await OwnerService(rest: rest, service: db)
          .verify(userId: 'someone-else', accessToken: 'tok');

      expect(status.isOwner, isFalse);
      expect(await OwnerAccess.boundOwner(database), isNull);
    });
  });

  group('CloudSyncService — مسار الإقلاع كما على الهاتف', () {
    test('استئناف الجلسة عند الفتح يجعل ownerUid غير فارغ (التبويبان يظهران)',
        () async {
      server.ownerIdentityUserId = 'owner-uid';
      final db = await device('phone');
      // حساب حقيقي على الخادم الوهمي: يسجّل الجلسة والجهاز كما يفعل التطبيق.
      await AccountService(rest: rest, db: db).register(
        email: 'a@b.com',
        password: 'كلمة-قوية-1',
        deviceName: 'هاتف',
        iterations: 600,
      );

      final cloud = CloudSyncService.forTest(service: db, rest: rest);
      await cloud.boot();
      await cloud.ownerCheckDone;

      expect(cloud.session, isNotNull, reason: 'الجلسة تُستأنف بلا كلمة مرور');
      expect(cloud.ownerUid, 'owner-uid');
      expect(cloud.owner.value.source, OwnerCheckSource.rpc);
      cloud.dispose();
    });

    test('حساب غير مالك على نفس المسار ⇒ ownerUid فارغ (التبويبان مخفيان)',
        () async {
      server.ownerIdentityUserId = null;
      final db = await device('phone2');
      await AccountService(rest: rest, db: db).register(
        email: 'a@b.com',
        password: 'كلمة-قوية-1',
        deviceName: 'هاتف',
        iterations: 600,
      );

      final cloud = CloudSyncService.forTest(service: db, rest: rest);
      await cloud.boot();
      await cloud.ownerCheckDone;

      expect(cloud.session, isNotNull);
      expect(cloud.ownerUid, isNull);
      cloud.dispose();
    });

    test('إعادة التحقق اليدوية تعمل ولو كاش المخطط قديم', () async {
      server.ownerIdentityUserId = 'owner-uid';
      server.rpcIsOwnerMissing = true;
      final db = await device('phone3');
      await AccountService(rest: rest, db: db).register(
        email: 'a@b.com',
        password: 'كلمة-قوية-1',
        deviceName: 'هاتف',
        iterations: 600,
      );

      final cloud = CloudSyncService.forTest(service: db, rest: rest);
      await cloud.boot();
      await cloud.ownerCheckDone;
      final status = await cloud.refreshOwner();

      expect(status.isOwner, isTrue);
      expect(cloud.ownerUid, 'owner-uid');
      cloud.dispose();
    });
  });
}
