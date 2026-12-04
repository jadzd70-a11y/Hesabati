import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/shop_repository.dart';

/// اختبارات الحسابات — التسجيل، الدخول، القفل، العزل بين المستخدمين، وهجرة القاعدة القديمة
void main() {
  late Directory tmp;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_auth_');
  });

  tearDown(() async {
    await tmp.delete(recursive: true);
  });

  test('التسجيل ينشئ حساباً ويفتح الجلسة ويحجز الرقم', () async {
    final auth = AuthRepository(tmp.path);
    final result = await auth.register(name: 'أحمد', phone: '06 12 34 56 78', pin: '1234');
    expect(result.ok, isTrue);
    expect(result.account!.phone, '0612345678'); // تطبيع الأرقام

    final dup = await auth.register(name: 'آخر', phone: '0612345678', pin: '9999');
    expect(dup.ok, isFalse);
    expect(dup.errorCode, AuthErrorCode.phoneTaken);

    final session = await auth.sessionUserId();
    expect(session, result.account!.id);
    await auth.close();
  });

  test('الدخول برمز خاطئ ثم القفل بعد 5 محاولات', () async {
    final auth = AuthRepository(tmp.path);
    await auth.register(name: 'أحمد', phone: '0612345678', pin: '1234');
    await auth.logout();

    for (var i = 0; i < 4; i++) {
      final r = await auth.login(phone: '0612345678', pin: '9999');
      expect(r.errorCode, AuthErrorCode.wrongPin);
    }
    final fifth = await auth.login(phone: '0612345678', pin: '9999');
    expect(fifth.errorCode, AuthErrorCode.locked);

    final lockedEvenWithCorrect = await auth.login(phone: '0612345678', pin: '1234');
    expect(lockedEvenWithCorrect.errorCode, AuthErrorCode.locked);
    await auth.close();
  });

  test('عزل البيانات: كل حساب له قاعدة مستقلة تماماً', () async {
    final auth = AuthRepository(tmp.path);
    final r1 = await auth.register(name: 'مستخدم أول', phone: '0611111111', pin: '1111');
    final user1Service = DatabaseService(auth.ledgerPathFor(r1.account!.id));
    await ShopRepository(user1Service)
        .saveDay(date: '2026-11-18', lacisToday: 4000, worker: 0, dailyProfit: 700);
    await user1Service.close();
    await auth.logout();

    final r2 = await auth.register(name: 'مستخدم ثان', phone: '0622222222', pin: '2222');
    final user2Service = DatabaseService(auth.ledgerPathFor(r2.account!.id));
    final v2 = await ShopRepository(user2Service).getDay('2026-11-18');
    expect(v2.exists, isFalse); // لا يرى بيانات الأول
    await user2Service.close();
    await auth.close();
  });

  test('أول حساب يرث القاعدة القديمة hesabati.db دون تغييرها', () async {
    // جهّز قاعدة قديمة بالشكل القديم
    final legacy = DatabaseService(p.join(tmp.path, 'hesabati.db'));
    await ShopRepository(legacy)
        .saveDay(date: '2026-11-18', lacisToday: 4000, worker: 1000, dailyProfit: 500);
    await legacy.close();

    final auth = AuthRepository(tmp.path);
    final r = await auth.register(name: 'المالك القديم', phone: '0633333333', pin: '1234');
    expect(r.ok, isTrue);

    final migrated = DatabaseService(auth.ledgerPathFor(r.account!.id));
    final v = await ShopRepository(migrated).getDay('2026-11-18');
    expect(v.lacisToday, 4000);
    expect(v.dailyProfit, 500);
    await migrated.close();

    // القاعدة القديمة ما تزال كما هي (نسخة لا نقل)
    final legacyCheck = DatabaseService(p.join(tmp.path, 'hesabati.db'));
    final vOld = await ShopRepository(legacyCheck).getDay('2026-11-18');
    expect(vOld.lacisToday, 4000);
    await legacyCheck.close();
    await auth.close();
  });

  test('تغيير الرمز السري يتطلب الرمز الحالي', () async {
    final auth = AuthRepository(tmp.path);
    final r = await auth.register(name: 'أحمد', phone: '0644444444', pin: '1234');
    final ok = await auth.changePin(userId: r.account!.id, oldPin: '1234', newPin: '5678');
    expect(ok, isTrue);
    await auth.logout();

    final relogin = await auth.login(phone: '0644444444', pin: '5678');
    expect(relogin.ok, isTrue);

    final wrongOld = await auth.changePin(userId: r.account!.id, oldPin: '1234', newPin: '9999');
    expect(wrongOld, isFalse);
    await auth.close();
  });
}
