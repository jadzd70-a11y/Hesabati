import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// S3: صف الجلسة في قاعدة البيانات ليس دليلاً كافياً لفتح الدفتر.
///
/// عقد البوابة (main.dart) هو `auth.unlockedAccount`، وهو حالة ذاكرة تُفرَّغ بإعادة
/// تشغيل التطبيق. هذا الاختبار يثبت العقد دون تشغيل واجهة كاملة (تفادي تعليق
/// اختبارات الواجهة المعروفة سابقاً في هذا المستودع).
void main() {
  late Directory tmp;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_session_gate_');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('جلسة قديمة موجودة لا تعني حساباً مفتوحاً بعد إعادة التشغيل', () async {
    final first = AuthRepository(tmp.path);
    await first.register(name: 'أحمد', phone: '0612345678', pin: '1234');
    expect(await first.sessionUserId(), isNotNull, reason: 'التسجيل ينشئ جلسة');
    expect(first.isUnlockedThisRun, isTrue);
    await first.close();

    // «إعادة تشغيل»: عملية جديدة، نفس الملفات، لا حالة في الذاكرة.
    final restarted = AuthRepository(tmp.path);
    expect(await restarted.sessionUserId(), isNotNull, reason: 'صف الجلسة ما زال في القاعدة');
    expect(restarted.unlockedAccount, isNull, reason: 'لا يجب أن يُفتح الدفتر بلا رمز');
    expect(restarted.isUnlockedThisRun, isFalse);

    // الدخول الصريح هو وحده ما يفتح.
    final ok = await restarted.login(phone: '0612345678', pin: '1234');
    expect(ok.ok, isTrue);
    expect(restarted.isUnlockedThisRun, isTrue);
    expect(restarted.unlockedAccount?.phone, '0612345678');
    await restarted.close();
  });

  test('الخروج يُفرّغ الفتح الفوري ولو بقي صف الجلسة سليماً', () async {
    final auth = AuthRepository(tmp.path);
    await auth.register(name: 'أحمد', phone: '0612345679', pin: '1234');
    expect(auth.isUnlockedThisRun, isTrue);
    await auth.logout();
    expect(auth.isUnlockedThisRun, isFalse);
    expect(auth.unlockedAccount, isNull);
    expect(await auth.sessionUserId(), isNull);

    // ولا يمكن تغيير الرمز بعد الخروج
    final acc = await auth.login(phone: '0612345679', pin: '1234');
    expect(acc.ok, isTrue);
    final id = acc.account!.id;
    await auth.logout();
    expect(await auth.changePin(userId: id, oldPin: '1234', newPin: '4321'), isFalse);
    await auth.close();
  });
}
