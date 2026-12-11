import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/backup_crypto.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// تشفير النسخ الاحتياطية — إضافة لا تُغيّر أي مسار قديم.
///
/// المُثبَت هنا:
///  1) الغلاف يفكّ نفس البايتات، وكلمة مرور خاطئة تُرفض بلا أي أثر.
///  2) أي تعديل بايت في الترويسة أو الجسم يُكتشف (AEAD).
///  3) نسخة JSON مشفّرة تُستعاد كاملة إلى قاعدة فارغة.
///  4) نسخة SQLite مشفّرة تُستعاد كذلك، وملف صريح لا يُترك خلفها.
///  5) ملف غير مشفّر (الصيغة القديمة) لا يطلب كلمة مرور ويعمل كما هو.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_bkp_enc_');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('الغلاف: نفس البايتات، وكلمة خطأ تُرفض، والتلاعب يُكتشف', () {
    final data = utf8.encode('{"app":"hesabati","tables":{}}');
    final blob = BackupCrypto.seal(
      plaintext: data,
      password: 'correct horse battery',
      iterations: 1200, // سريع في الاختبار
    );

    expect(BackupCrypto.looksEncrypted(blob), isTrue);
    expect(utf8.decode(blob, allowMalformed: true).contains('hesabati'), isFalse,
        reason: 'النص الأصلي يجب ألا يظهر في الملف');

    final opened = BackupCrypto.open(blob: blob, password: 'correct horse battery');
    expect(opened, data);

    expect(
      () => BackupCrypto.open(blob: blob, password: 'wrong password'),
      throwsA(isA<BackupCryptoException>()),
    );

    final tampered = List<int>.from(blob);
    tampered[tampered.length - 20] ^= 0x01;
    expect(
      () => BackupCrypto.open(blob: tampered, password: 'correct horse battery'),
      throwsA(isA<BackupCryptoException>()),
    );
  });

  test('JSON مشفّر: يُستعاد كاملاً إلى قاعدة فارغة', () async {
    final source = DatabaseService(p.join(dir.path, 'src.db'));
    final db = await source.database;
    await db.insert('shop_days', <String, Object?>{
      'date': '2026-12-01',
      'lacis': 100.0,
      'worker': 10.0,
      'daily_profit': 90.0,
      'created_at': '2026-12-01T10:00:00Z',
      'updated_at': '2026-12-01T10:00:00Z',
    });
    final repo = BackupRepository(source);
    final encPath = p.join(dir.path, 'backup.json.hsbenc');
    await repo.exportEncryptedJsonTo(encPath, password: 'BackupPass1');
    expect(await BackupCrypto.isEncryptedFile(encPath), isTrue);
    await source.close();

    final target = DatabaseService(p.join(dir.path, 'dst.db'));
    await target.database;
    final restore = BackupRepository(target);
    final result = await restore.restoreFromFile(
      encPath,
      password: 'BackupPass1',
      safetyDir: p.join(dir.path, 'safety'),
    );
    expect(result.source, 'json');

    final restored = await target.database;
    final rows = await restored.query('shop_days');
    expect(rows.length, 1);
    expect((rows.first['daily_profit'] as num).toDouble(), 90.0);
    await target.close();
  });

  test('SQLite مشفّرة: تُستعاد، ولا تُترك نسخة صريحة', () async {
    final source = DatabaseService(p.join(dir.path, 's2.db'));
    final db = await source.database;
    await db.insert('home_income', <String, Object?>{
      'date': '2026-12-02',
      'amount': 55.0,
      'note': 'دخل',
      'created_at': '2026-12-02T10:00:00Z',
    });
    final repo = BackupRepository(source);
    final encPath = p.join(dir.path, 'snapshot.db.hsbenc');
    await repo.exportEncryptedDatabaseTo(encPath, password: 'BackupPass2');
    expect(await BackupCrypto.isEncryptedFile(encPath), isTrue);

    // لا ملفات صريحة متبقية في المجلد.
    final leftovers = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.plain.'))
        .toList();
    expect(leftovers, isEmpty, reason: 'بقي ملف صريح على القرص');
    await source.close();

    final target = DatabaseService(p.join(dir.path, 'dst2.db'));
    await target.database;
    final restore = BackupRepository(target);
    await restore.restoreFromFile(
      encPath,
      password: 'BackupPass2',
      safetyDir: p.join(dir.path, 'safety2'),
    );
    final restored = await target.database;
    final rows = await restored.query('home_income');
    expect(rows.length, 1);
    expect((rows.first['amount'] as num).toDouble(), 55.0);
    await target.close();
  });

  test('كلمة مرور خاطئة للاسترجاع: لا يُلمس أي شيء', () async {
    final source = DatabaseService(p.join(dir.path, 's3.db'));
    await source.database;
    final repo = BackupRepository(source);
    final encPath = p.join(dir.path, 'b.json.hsbenc');
    await repo.exportEncryptedJsonTo(encPath, password: 'RightPass');
    await source.close();

    final target = DatabaseService(p.join(dir.path, 'dst3.db'));
    final tdb = await target.database;
    await tdb.insert('home_income', <String, Object?>{
      'date': '2026-12-03',
      'amount': 7.0,
      'note': 'موجود قبل المحاولة',
      'created_at': '2026-12-03T10:00:00Z',
    });
    final restore = BackupRepository(target);
    await expectLater(
      restore.restoreFromFile(
        encPath,
        password: 'WrongPass',
        safetyDir: p.join(dir.path, 'safety3'),
      ),
      throwsA(isA<Exception>()),
    );
    final rows = await tdb.query('home_income');
    expect(rows.length, 1, reason: 'البيانات الأصلية يجب ألا تتغيّر');
    expect(rows.first['note'], 'موجود قبل المحاولة');
    await target.close();
  });

  test('نسخة غير مشفّرة قديمة تبقى مدعومة بلا كلمة مرور', () async {
    final source = DatabaseService(p.join(dir.path, 's4.db'));
    final db = await source.database;
    await db.insert('home_income', <String, Object?>{
      'date': '2026-12-04',
      'amount': 11.0,
      'note': 'قديم',
      'created_at': '2026-12-04T10:00:00Z',
    });
    final repo = BackupRepository(source);
    final plainPath = p.join(dir.path, 'old.json');
    await repo.exportJsonTo(plainPath);
    expect(await BackupCrypto.isEncryptedFile(plainPath), isFalse);
    await source.close();

    final target = DatabaseService(p.join(dir.path, 'dst4.db'));
    await target.database;
    final restore = BackupRepository(target);
    await restore.restoreFromFile(
      plainPath,
      safetyDir: p.join(dir.path, 'safety4'),
    );
    final rows = await (await target.database).query('home_income');
    expect(rows.length, 1);
    await target.close();
  });
}
