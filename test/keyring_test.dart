import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/aead.dart';
import 'package:hesabati/crypto/base32.dart';
import 'package:hesabati/crypto/keyring.dart';

void main() {
  // عدد تكرارات صغير للاختبار فقط (الإنتاج 210,000).
  const rounds = 1200;

  group('Base32 (Crockford)', () {
    test('الترميز وفك الترميز يعيدان نفس البايتات', () {
      for (final length in <int>[1, 2, 5, 16, 25, 30, 32]) {
        final bytes = List<int>.generate(length, (i) => (i * 37) & 0xFF);
        final text = encodeBase32(bytes);
        final back = decodeBase32(text);
        expect(back, isNotNull);
        expect(back!.sublist(0, length), bytes, reason: 'طول $length');
      }
    });

    test('يقبل الحروف الملتبسة ويحوّلها (O→0، I/L→1)', () {
      final bytes = List<int>.generate(5, (i) => i + 1);
      final text = encodeBase32(bytes).replaceAll('0', 'O').replaceAll('1', 'I');
      expect(decodeBase32(text), isNotNull);
    });

    test('الحروف غير الصالحة تُرفض بلا استثناء', () {
      expect(decodeBase32('AB@CD'), isNull);
      expect(decodeBase32('AB!CD'), isNull);
    });
  });

  group('مفتاح الاسترجاع', () {
    test('الصيغة: 11 مجموعة من 4 أحرف', () {
      final generated = Keyring.generateRecoveryKey();
      final text = generated.$1;

      final groups = text.split('-');
      expect(groups, hasLength(11));
      for (final g in groups) {
        expect(g.length, 4);
      }
      expect(Keyring.isValidRecoveryKey(text), isTrue);
    });

    test('يُعاد نفس السرّ بعد التحليل', () {
      final generated = Keyring.generateRecoveryKey();
      final parsed = Keyring.parseRecoveryKey(generated.$1);
      expect(parsed, isNotNull);
      expect(parsed, generated.$2);
    });

    test('يقبل الإدخال بأحرف صغيرة وبمسافات', () {
      final generated = Keyring.generateRecoveryKey();
      final messy = '  ${generated.$1.toLowerCase().replaceAll('-', ' ')}  ';
      expect(Keyring.parseRecoveryKey(messy), generated.$2);
    });

    test('خطأ حرف واحد يُكشف (مجموع تحقق)', () {
      final generated = Keyring.generateRecoveryKey();
      final chars = generated.$1.replaceAll('-', '').split('');
      // اقلب أول حرف إلى حرف مختلف
      chars[0] = chars[0] == '2' ? '3' : '2';
      final broken = chars.join();

      expect(Keyring.parseRecoveryKey(broken), isNull);
    });

    test('طول خاطئ يُرفض', () {
      expect(Keyring.parseRecoveryKey('ABCD-EFGH'), isNull);
      expect(Keyring.parseRecoveryKey(''), isNull);
    });
  });

  group('المفتاح الرئيسي', () {
    late String userId;
    late String password;
    late String recoveryText;
    late Uint8List masterKey;
    late WrappedKeySet keys;

    setUp(() {
      userId = 'user-123';
      password = 'كلمة-مرور-قوية-2027';
      final recovery = Keyring.generateRecoveryKey();
      recoveryText = recovery.$1;

      final created = Keyring.createAccountKeys(
        password: password,
        recoveryKeyText: recoveryText,
        userId: userId,
        iterations: rounds,
      );
      masterKey = created.masterKey;
      keys = created.keys;
    });

    test('فك المفتاح بكلمة المرور يعيد نفس المفتاح', () {
      final opened = Keyring.openWithPassword(
        keys: keys,
        password: password,
        userId: userId,
      );
      expect(opened, masterKey);
    });

    test('كلمة مرور خاطئة لا تفتح شيئاً', () {
      expect(
        () => Keyring.openWithPassword(keys: keys, password: 'خطأ', userId: userId),
        throwsA(isA<AeadFailure>()),
      );
    });

    test('مفتاح الاسترجاع يفتح نفس المفتاح بلا كلمة مرور', () {
      final opened = Keyring.openWithRecovery(
        keys: keys,
        recoveryKeyText: recoveryText,
        userId: userId,
      );
      expect(opened, masterKey);
    });

    test('مفتاح استرجاع خاطئ لا يفتح', () {
      final other = Keyring.generateRecoveryKey();
      expect(
        () => Keyring.openWithRecovery(keys: keys, recoveryKeyText: other.$1, userId: userId),
        throwsA(isA<AeadFailure>()),
      );
    });

    test('المغلف مربوط بالمستخدم: لا يُنقل لحساب آخر', () {
      expect(
        () => Keyring.openWithPassword(keys: keys, password: password, userId: 'user-999'),
        throwsA(isA<AeadFailure>()),
      );
    });

    test('حزمة المفاتيح تُسلسل وتُستعاد بلا فقدان', () {
      final json = keys.toJson();
      final back = WrappedKeySet.fromJson(json);
      expect(
        Keyring.openWithPassword(keys: back, password: password, userId: userId),
        masterKey,
      );
    });
  });

  group('مفاتيح الأجهزة', () {
    test('الجهاز يفتح المفتاح المغلّف له فقط', () {
      final mk = Keyring.newMasterKey();
      final deviceSecret = Uint8List.fromList(List<int>.generate(32, (i) => i * 3));
      final otherSecret = Uint8List.fromList(List<int>.generate(32, (i) => i * 5));

      final blob = Keyring.wrapForDevice(
        masterKey: mk,
        deviceSecret: deviceSecret,
        userId: 'u1',
        deviceId: 'dev-a',
      );

      expect(
        Keyring.openForDevice(blob: blob, deviceSecret: deviceSecret, userId: 'u1', deviceId: 'dev-a'),
        mk,
      );

      // جهاز آخر لا يفتحه
      expect(
        () => Keyring.openForDevice(blob: blob, deviceSecret: otherSecret, userId: 'u1', deviceId: 'dev-a'),
        throwsA(isA<AeadFailure>()),
      );

      // حتى لو عرف السرّ، ربط الجهاز يمنع النقل بين الأجهزة
      expect(
        () => Keyring.openForDevice(blob: blob, deviceSecret: deviceSecret, userId: 'u1', deviceId: 'dev-b'),
        throwsA(isA<AeadFailure>()),
      );
    });
  });

  group('تدوير المفاتيح', () {
    test('مفتاح جديد وإصدار أعلى، والقديم يبقى قابلاً للفك', () {
      final recovery = Keyring.generateRecoveryKey();
      const userId = 'u-rotate';
      const password = 'pw';

      final created = Keyring.createAccountKeys(
        password: password,
        recoveryKeyText: recovery.$1,
        userId: userId,
        iterations: rounds,
      );

      final rotated = Keyring.rotate(
        current: created.keys,
        currentMasterKey: created.masterKey,
        password: password,
        recoveryKeyText: recovery.$1,
        userId: userId,
        iterations: rounds,
      );

      expect(rotated.keys.keyVersion, created.keys.keyVersion + 1);
      expect(rotated.masterKey, isNot(created.masterKey));

      // المفتاح الجديد يُفتح بكلمة المرور
      expect(
        Keyring.openWithPassword(keys: rotated.keys, password: password, userId: userId),
        rotated.masterKey,
      );

      // المفتاح القديم مُؤرشف وقابل للفك بمفتاح الاسترجاع (لا يُحذف أبداً)
      final archivedSecret = Keyring.parseRecoveryKey(recovery.$1)!;
      final restoredOld = Keyring.unwrap(
        blob: rotated.archivedKey,
        wrappingKey: Keyring.recoveryKey(archivedSecret),
        context: 'hesabati/mk/archive/$userId/${created.keys.keyVersion}',
      );
      expect(restoredOld, created.masterKey);
    });
  });

  group('تشفير العمليات (E2EE)', () {
    test('الحمولة تُشفّر وتُفك بنفس المفتاح', () {
      final mk = Keyring.newMasterKey();
      final payload = <String, Object?>{
        'table': 'home_income',
        'amount': 125.5,
        'note': 'راتب',
      };

      final sealed = Keyring.sealOp(masterKey: mk, userId: 'u1', payload: payload);
      expect(sealed, isNot(contains('راتب')));
      expect(sealed, isNot(contains('home_income')));

      final opened = Keyring.openOp(masterKey: mk, userId: 'u1', sealedBase64: sealed);
      expect(opened['amount'], 125.5);
      expect(opened['note'], 'راتب');
    });

    test('مفتاح مختلف لا يفك التشفير', () {
      final mk = Keyring.newMasterKey();
      final sealed = Keyring.sealOp(masterKey: mk, userId: 'u1', payload: <String, Object?>{'a': 1});

      expect(
        () => Keyring.openOp(masterKey: Keyring.newMasterKey(), userId: 'u1', sealedBase64: sealed),
        throwsA(isA<AeadFailure>()),
      );
    });

    test('ربط المستخدم: لا يُفك لحساب آخر', () {
      final mk = Keyring.newMasterKey();
      final sealed = Keyring.sealOp(masterKey: mk, userId: 'u1', payload: <String, Object?>{'a': 1});

      expect(
        () => Keyring.openOp(masterKey: mk, userId: 'u2', sealedBase64: sealed),
        throwsA(isA<AeadFailure>()),
      );
    });

    test('تعديل بايت واحد يُبطل الفك', () {
      final mk = Keyring.newMasterKey();
      final sealed = Keyring.sealOp(masterKey: mk, userId: 'u1', payload: <String, Object?>{'a': 1});
      final bytes = base64Decode(sealed);
      bytes[bytes.length - 1] ^= 0x01;
      final tampered = base64Encode(bytes);

      expect(
        () => Keyring.openOp(masterKey: mk, userId: 'u1', sealedBase64: tampered),
        throwsA(isA<AeadFailure>()),
      );
    });

    test('كل عملية بنفس الحمولة تُشفَّر مختلفاً (nonce عشوائي)', () {
      final mk = Keyring.newMasterKey();
      final a = Keyring.sealOp(masterKey: mk, userId: 'u1', payload: <String, Object?>{'a': 1});
      final b = Keyring.sealOp(masterKey: mk, userId: 'u1', payload: <String, Object?>{'a': 1});
      expect(a, isNot(b));
    });
  });
}
