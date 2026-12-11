import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/db_migrator.dart';
import 'package:hesabati/data/encrypted_open.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// سياسة فتح القاعدة: لا فتح صريح لملف مشفّر، ولا قاعدة فارغة مكان بيانات،
/// ولا تعطيل للتطبيق عند فشل المفتاح.
///
/// الاختبارات تستخدم SQLite عادياً: «المفتاح» هنا محاكاة تُثبت **السياسة**
/// وليس التشفير نفسه (التشفير يُثبته بناء SQLCipher داخل الـAPK).
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late String live;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_encopen_');
    live = p.join(dir.path, 'ledger.db');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  DbOpen raw() => (path, password) => databaseFactoryFfi.openDatabase(path);

  Future<void> seed(String path, {double amount = 42.0}) async {
    final db = await databaseFactoryFfi.openDatabase(path);
    await db.execute(
      'CREATE TABLE IF NOT EXISTS home_income '
      '(id INTEGER PRIMARY KEY AUTOINCREMENT, amount REAL)',
    );
    await db.insert('home_income', <String, Object?>{'amount': amount});
    await db.close();
  }

  Future<double> total(String path) async {
    final db = await databaseFactoryFfi.openDatabase(path);
    final r = await db.rawQuery('SELECT SUM(amount) s FROM home_income');
    await db.close();
    return (r.first['s'] as num).toDouble();
  }

  test('بلا مفتاح وملف صريح: يُفتح عادياً ولا يُرحَّل', () async {
    await seed(live);
    final outcome = await EncryptedOpen.open(
      path: live,
      password: null,
      openPlainLive: () => databaseFactoryFfi.openDatabase(live),
      openCipherLive: (_) async => throw StateError('يجب ألا يُستدعى'),
      rawOpen: raw(),
    );
    expect(outcome.degradedReason, isNull);
    expect(outcome.recoveredFrom, isNull);
    expect(await total(live), 42.0);
    await outcome.db.close();
    expect(dir.listSync().where((f) => f.path.contains('.plain.bak')), isEmpty);
  });

  test('بلا مفتاح وملف مشفّر بلا نسخة استرداد: خطأ واضح والملف لا يُمسّ', () async {
    final bytes = List<int>.generate(4096, (i) => (i * 31 + 7) % 256);
    await File(live).writeAsBytes(bytes);

    await expectLater(
      EncryptedOpen.open(
        path: live,
        password: null,
        openPlainLive: () async => throw StateError('ممنوع الفتح الصريح'),
        openCipherLive: (_) async => throw StateError('لا مفتاح'),
        rawOpen: raw(),
      ),
      throwsA(isA<EncryptedOpenException>()),
    );

    expect((await File(live).readAsBytes()).length, bytes.length,
        reason: 'الملف الأصلي يجب ألا يتغيّر إطلاقاً');
    final entries = dir.listSync().map((e) => p.basename(e.path)).toList();
    expect(entries.where((e) => e.endsWith('.db')).length, 1,
        reason: 'لا تُنشأ قاعدة فارغة ثانية');
  });

  test('بلا مفتاح وملف مشفّر مع نسخة استرداد: تُفتح النسخة والبيانات كاملة', () async {
    // نسخة استرداد صريحة سليمة + ملف «مشفّر» غير قابل للفتح.
    await seed('$live.plain.bak.100');
    await File(live).writeAsBytes(List<int>.generate(2048, (i) => (i * 13) % 251));

    final outcome = await EncryptedOpen.open(
      path: live,
      password: null,
      openPlainLive: () => databaseFactoryFfi.openDatabase(live),
      openCipherLive: (_) async => throw StateError('لا مفتاح'),
      rawOpen: raw(),
    );

    expect(outcome.recoveredFrom, isNotNull);
    expect(outcome.degradedReason, contains('نسخة الاسترداد'));
    expect(await total(live), 42.0, reason: 'بيانات المستخدم يجب أن تعود');

    // النسخة غير القابلة للفتح محفوظة لا محذوفة.
    final parked = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.unopenable.'))
        .toList();
    expect(parked, hasLength(1));
    await outcome.db.close();
  });

  test('مفتاح موجود: الملف الصريح يُرحَّل ويُفتح مشفّراً وتُترك نسخة استرداد', () async {
    await seed(live, amount: 77.0);
    var cipherCalls = 0;

    final outcome = await EncryptedOpen.open(
      path: live,
      password: 'device-key',
      openPlainLive: () => databaseFactoryFfi.openDatabase(live),
      openCipherLive: (_) async {
        cipherCalls++;
        return databaseFactoryFfi.openDatabase(live);
      },
      rawOpen: raw(),
    );

    expect(cipherCalls, 1);
    expect(outcome.degradedReason, isNull);
    expect(await total(live), 77.0);
    final backups = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.plain.bak.'))
        .toList();
    expect(backups, hasLength(1), reason: 'نسخة الاسترداد الصريحة تُحفظ بعد الترحيل');
    await outcome.db.close();
  });

  test('فشل فتح المشفّرة مع وجود نسخة استرداد: رجوع آمن بلا فقدان', () async {
    await seed(live, amount: 15.0);
    // ترحيل أول (ينشئ نسخة استرداد)، ثم فتح يفشل عمداً.
    final first = await EncryptedOpen.open(
      path: live,
      password: 'device-key',
      openPlainLive: () => databaseFactoryFfi.openDatabase(live),
      openCipherLive: (_) => databaseFactoryFfi.openDatabase(live),
      rawOpen: raw(),
    );
    await first.db.close();
    // نكسّر «القاعدة المشفّرة» كأن المفتاح تغيّر.
    await File(live).writeAsBytes(List<int>.generate(512, (i) => (i * 7) % 253));

    final outcome = await EncryptedOpen.open(
      path: live,
      password: 'device-key',
      openPlainLive: () => databaseFactoryFfi.openDatabase(live),
      openCipherLive: (_) async => throw StateError('مفتاح غير صالح'),
      rawOpen: raw(),
    );

    expect(outcome.degradedReason, contains('تعذّر فتح القاعدة المشفّرة'));
    expect(await total(live), 15.0);
    await outcome.db.close();
  });

  test('قاعدة جديدة (لا ملف): تُفتح مباشرة بلا ترحيل', () async {
    final outcome = await EncryptedOpen.open(
      path: live,
      password: 'device-key',
      openPlainLive: () => databaseFactoryFfi.openDatabase(live),
      openCipherLive: (_) => databaseFactoryFfi.openDatabase(live),
      rawOpen: raw(),
    );
    expect(File(live).existsSync(), isTrue);
    expect(outcome.degradedReason, isNull);
    await outcome.db.close();
  });
}
