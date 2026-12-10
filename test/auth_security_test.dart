import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/ed25519.dart';
import 'package:hesabati/data/ownership_proof.dart';
import 'package:hesabati/data/security_policy.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// اختبارات أمان المصادقة: S1 (الحسابات القديمة)، S4 (تغيير الرمز)، S6 (القفل التدريجي)
/// ومسار إثبات الملكية. كل شيء على قواعد مؤقتة داخل Directory.systemTemp.
void main() {
  late Directory tmp;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_authsec_');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  // زوج مفاتيح خاص بالاختبارات فقط — يُمرَّر صراحةً إلى المستودع.
  final testSeed = Ed25519.generateSeed();
  final List<int> testPublic = Ed25519.publicKeyFromSeed(testSeed);

  String accountsPath() => p.join(tmp.path, 'hesabati_accounts.db');

  Future<Map<String, Object?>> accountRow(String phone) async {
    final db = await databaseFactory.openDatabase(accountsPath());
    try {
      final rows = await db.query('accounts', where: 'phone = ?', whereArgs: [phone], limit: 1);
      return Map<String, Object?>.from(rows.first);
    } finally {
      await db.close();
    }
  }

  Future<int> sessionCount() async {
    final db = await databaseFactory.openDatabase(accountsPath());
    try {
      final rows = await db.query('session');
      return rows.length;
    } finally {
      await db.close();
    }
  }

  /// يحوّل حساباً موجوداً إلى النمط القديم (تجزئة لا تحمل معلومة عن الرمز).
  Future<int> makeLegacy(String phone) async {
    final db = await databaseFactory.openDatabase(accountsPath());
    try {
      final rows = await db.query('accounts', where: 'phone = ?', whereArgs: [phone], limit: 1);
      final row = rows.first;
      final id = (row['id'] as num).toInt();
      final salt = row['salt'] as String;
      await db.update(
        'accounts',
        {'pin_hash': AuthRepository.legacyHashForSaltHex(salt), 'fail_count': 0, 'locked_until': null},
        where: 'id = ?',
        whereArgs: [id],
      );
      await db.delete('session');
      return id;
    } finally {
      await db.close();
    }
  }

  group('الحساب السليم', () {
    test('PIN الصحيح يفتح، والخاطئ يُرفض بلا جلسة', () async {
      final auth = AuthRepository(tmp.path);
      await auth.register(name: 'سليم', phone: '0611111111', pin: '1234');
      await auth.logout();

      final wrong = await auth.login(phone: '0611111111', pin: '0000');
      expect(wrong.ok, isFalse);
      expect(wrong.errorCode, AuthErrorCode.wrongPin);
      expect(await auth.sessionUserId(), isNull);
      expect(auth.isUnlockedThisRun, isFalse);

      final ok = await auth.login(phone: '0611111111', pin: '1234');
      expect(ok.ok, isTrue);
      expect(auth.isUnlockedThisRun, isTrue);
      await auth.close();
    });
  });

  group('S1 — الحسابات القديمة', () {
    test('كل رمز يُرفض للحساب القديم، ولا يُكتب أي شيء ولا تُنشأ جلسة', () async {
      final first = AuthRepository(tmp.path);
      await first.register(name: 'قديم', phone: '0622222222', pin: '1234');
      await first.close();
      await makeLegacy('0622222222');

      final before = await accountRow('0622222222');
      final auth = AuthRepository(tmp.path);
      for (final pin in <String>['0000', '1234', '9999', '000000']) {
        final r = await auth.login(phone: '0622222222', pin: pin);
        expect(r.ok, isFalse, reason: 'يجب رفض الحساب القديم مهما كان الرمز ($pin)');
        expect(r.errorCode, AuthErrorCode.legacyAccountLocked);
        expect(auth.isUnlockedThisRun, isFalse);
      }
      await auth.close();

      final after = await accountRow('0622222222');
      expect(after['pin_hash'], before['pin_hash']);
      expect(after['salt'], before['salt']);
      expect(after['fail_count'], before['fail_count']);
      expect(await sessionCount(), 0);
    });

    test('securityStateFor يميّز القديم من السليم', () async {
      final first = AuthRepository(tmp.path);
      await first.register(name: 'قديم', phone: '0622222222', pin: '1234');
      await first.register(name: 'سليم', phone: '0611111111', pin: '1234');
      await first.close();
      await makeLegacy('0622222222');

      final auth = AuthRepository(tmp.path);
      expect(await auth.securityStateFor('0622222222'), AccountSecurityState.legacyNeedsProof);
      expect(await auth.securityStateFor('0611111111'), AccountSecurityState.healthy);
      expect(await auth.accountRefForPhone('0622222222'), isNotNull);
      await auth.close();
    });
  });

  group('إثبات الملكية', () {
    test('كود مزوّر أو منتهٍ أو لحساب آخر يُرفض دون أي كتابة', () async {
      final first = AuthRepository(tmp.path);
      await first.register(name: 'قديم', phone: '0622222222', pin: '1234');
      await first.close();
      final id = await makeLegacy('0622222222');

      final before = await accountRow('0622222222');
      final auth = AuthRepository(tmp.path, claimPublicKey: testPublic);

      // كود موقَّع بمفتاح آخر (ليس مفتاح التطبيق) — يجب رفضه
      final forged = OwnershipProof.issue(
        accountId: id,
        phone: '0622222222',
        privateSeed: Ed25519.generateSeed(),
      );
      expect(
        (await auth.claimLegacyAccount(phone: '0622222222', proofCode: forged, newPin: '5678')).status,
        ClaimStatus.invalidProof,
      );

      // كود مشوّه التركيب
      expect(
        (await auth.claimLegacyAccount(phone: '0622222222', proofCode: 'HSB2.abc.def', newPin: '5678')).status,
        ClaimStatus.invalidProof,
      );

      final expired = OwnershipProof.issue(
        accountId: id,
        phone: '0622222222',
        privateSeed: testSeed,
        now: DateTime.now().subtract(const Duration(days: 3)),
        ttl: const Duration(hours: 1),
      );
      expect(
        (await auth.claimLegacyAccount(phone: '0622222222', proofCode: expired, newPin: '5678')).status,
        ClaimStatus.expired,
      );

      final otherAccount = OwnershipProof.issue(accountId: id + 1, phone: '0622222222', privateSeed: testSeed);
      expect(
        (await auth.claimLegacyAccount(phone: '0622222222', proofCode: otherAccount, newPin: '5678')).status,
        ClaimStatus.invalidProof,
      );

      final valid = OwnershipProof.issue(accountId: id, phone: '0622222222', privateSeed: testSeed);
      expect(
        (await auth.claimLegacyAccount(phone: '0622222222', proofCode: valid, newPin: '12')).status,
        ClaimStatus.pinTooShort,
      );
      await auth.close();

      final after = await accountRow('0622222222');
      expect(after['pin_hash'], before['pin_hash']);
      expect(after['salt'], before['salt']);
    });

    test('كود صالح يفتح الحساب مرة واحدة ويحوّله إلى سليم', () async {
      final first = AuthRepository(tmp.path);
      await first.register(name: 'قديم', phone: '0622222222', pin: '1234');
      await first.close();
      final id = await makeLegacy('0622222222');

      final auth = AuthRepository(tmp.path, claimPublicKey: testPublic);
      final valid = OwnershipProof.issue(accountId: id, phone: '0622222222', privateSeed: testSeed);
      final claim = await auth.claimLegacyAccount(phone: '0622222222', proofCode: valid, newPin: '5678');
      expect(claim.ok, isTrue);
      expect(auth.isUnlockedThisRun, isFalse, reason: 'الاستلام لا يفتح جلسة تلقائياً');

      final oldPin = await auth.login(phone: '0622222222', pin: '1234');
      expect(oldPin.ok, isFalse);
      expect(oldPin.errorCode, AuthErrorCode.wrongPin, reason: 'الحساب صار سليماً فلا يُقبل أي رمز');

      final newPin = await auth.login(phone: '0622222222', pin: '5678');
      expect(newPin.ok, isTrue);
      expect(await auth.securityStateFor('0622222222'), AccountSecurityState.healthy);
      await auth.close();
    });

    test('المفتاح المضمَّن يرفض كوداً موقّعاً بمفتاح آخر', () async {
      final first = AuthRepository(tmp.path);
      await first.register(name: 'قديم', phone: '0622222222', pin: '1234');
      await first.close();
      final id = await makeLegacy('0622222222');

      final auth = AuthRepository(tmp.path); // المفتاح المضمَّن في التطبيق
      final validButForeign = OwnershipProof.issue(
        accountId: id,
        phone: '0622222222',
        privateSeed: testSeed,
      );
      expect(
        (await auth.claimLegacyAccount(phone: '0622222222', proofCode: validButForeign, newPin: '5678')).status,
        ClaimStatus.invalidProof,
        reason: 'الكود صحيح التوقيع لكن بمفتاح غير مفتاح التطبيق',
      );
      await auth.close();
    });

    test('الكود يُستهلك مرة واحدة فقط', () async {
      final first = AuthRepository(tmp.path);
      await first.register(name: 'قديم', phone: '0622222222', pin: '1234');
      await first.close();
      final id = await makeLegacy('0622222222');

      final code = OwnershipProof.issue(
        accountId: id,
        phone: '0622222222',
        privateSeed: testSeed,
        nonce: 'abcdef12',
      );
      final db = await databaseFactory.openDatabase(accountsPath());
      await db.insert('meta', {'key': 'proof_used_abcdef12', 'value': 'seeded'});
      await db.close();

      final before = await accountRow('0622222222');
      final auth = AuthRepository(tmp.path, claimPublicKey: testPublic);
      expect(
        (await auth.claimLegacyAccount(phone: '0622222222', proofCode: code, newPin: '5678')).status,
        ClaimStatus.proofUsed,
      );
      await auth.close();

      final after = await accountRow('0622222222');
      expect(after['pin_hash'], before['pin_hash']);
    });
  });

  group('S4 — تغيير الرمز', () {
    test('يتطلب حساباً مفتوحاً في العملية الحالية وجلسة مطابقة', () async {
      final auth = AuthRepository(tmp.path);
      final reg = await auth.register(name: 'سليم', phone: '0644444444', pin: '1234');
      final id = reg.account!.id;

      expect(await auth.changePin(userId: id, oldPin: '1234', newPin: '4321'), isTrue);

      await auth.logout();
      expect(await auth.changePin(userId: id, oldPin: '4321', newPin: '1111'), isFalse);

      expect((await auth.login(phone: '0644444444', pin: '4321')).ok, isTrue);
      expect(await auth.changePin(userId: id + 999, oldPin: '4321', newPin: '1111'), isFalse);
      expect(await auth.changePin(userId: id, oldPin: '1234', newPin: '1111'), isFalse);
      await auth.close();
    });

    test('صف جلسة مفروض لا يسمح بتغيير الرمز، والحساب القديم محمي', () async {
      final first = AuthRepository(tmp.path);
      final reg = await first.register(name: 'قديم', phone: '0622222222', pin: '1234');
      final id = reg.account!.id;
      await first.logout();
      await first.close();
      await makeLegacy('0622222222');

      // فرض صف جلسة كما لو أن أحداً عدّل القاعدة يدوياً
      final db = await databaseFactory.openDatabase(accountsPath());
      await db.insert('session', {
        'id': 1,
        'user_id': id,
        'created_at': DateTime.now().toIso8601String(),
      });
      await db.close();

      final auth = AuthRepository(tmp.path);
      final login = await auth.login(phone: '0622222222', pin: '1234');
      expect(login.ok, isFalse);
      expect(login.errorCode, AuthErrorCode.legacyAccountLocked);
      expect(await auth.changePin(userId: id, oldPin: '1234', newPin: '9999'), isFalse);
      await auth.close();
    });
  });

  group('S6 — القفل التدريجي', () {
    test('سلّم المدد محدد ولا يوجد قفل دائم', () {
      expect(SecurityPolicy.lockDurationFor(4), Duration.zero);
      expect(SecurityPolicy.lockDurationFor(5), const Duration(seconds: 30));
      expect(SecurityPolicy.lockDurationFor(6), Duration.zero);
      expect(SecurityPolicy.lockDurationFor(9), Duration.zero);
      expect(SecurityPolicy.lockDurationFor(10), const Duration(minutes: 2));
      expect(SecurityPolicy.lockDurationFor(15), const Duration(minutes: 10));
      expect(SecurityPolicy.lockDurationFor(20), const Duration(minutes: 30));
      expect(SecurityPolicy.lockDurationFor(25), const Duration(minutes: 60));
      expect(SecurityPolicy.lockDurationFor(500), const Duration(minutes: 60));
    });

    test('القفل يُفعّل زمنياً، يتحرر تلقائياً، ويتصاعد دون قفل دائم', () async {
      var now = DateTime(2026, 1, 1, 12);
      final auth = AuthRepository(tmp.path, clock: () => now);
      await auth.register(name: 'سليم', phone: '0633333333', pin: '1234');
      await auth.logout();

      // 5 محاولات ⇒ قفل 30 ثانية
      for (var i = 0; i < 5; i++) {
        final r = await auth.login(phone: '0633333333', pin: '0000');
        expect(r.ok, isFalse);
      }
      expect((await auth.login(phone: '0633333333', pin: '1234')).errorCode, AuthErrorCode.locked);

      // بعد انتهاء القفل: 5 محاولات أخرى ⇒ 10 إجمالاً ⇒ قفل دقيقتين
      now = now.add(const Duration(seconds: 31));
      for (var i = 0; i < 5; i++) {
        await auth.login(phone: '0633333333', pin: '0000');
      }
      now = now.add(const Duration(seconds: 61));
      expect((await auth.login(phone: '0633333333', pin: '1234')).errorCode, AuthErrorCode.locked);

      // انتهاء الدقيقتين ⇒ يفتح بالرمز الصحيح (لا قفل دائم)
      now = now.add(const Duration(seconds: 61));
      expect((await auth.login(phone: '0633333333', pin: '1234')).ok, isTrue);
      await auth.close();
    });
  });
}
