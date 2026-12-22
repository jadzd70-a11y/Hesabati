import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/aead.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/sync/recovery_unlock.dart';

/// عقد الاسترجاع: نفس المفتاح الرئيسي يُفتح بمواد يملكها المستخدم،
/// بلا أي توليد مفتاح جديد وبلا تعديل أي غلاف.
void main() {
  const userId = '11111111-2222-3333-4444-555555555555';
  const oldPassword = 'Kode-Qadim-2026';

  late String recoveryKeyText;
  late WrappedKeySet keys;
  late Uint8List masterKey;

  setUp(() {
    final generated = Keyring.generateRecoveryKey();
    recoveryKeyText = Keyring.formatRecoveryKey(generated.$2);
    final created = Keyring.createAccountKeys(
      password: oldPassword,
      recoveryKeyText: recoveryKeyText,
      userId: userId,
      iterations: 10,
    );
    keys = created.keys;
    masterKey = created.masterKey;
  });

  test('الكود القديم يفتح نفس masterKey حرفياً', () {
    final opened = Keyring.openWithPassword(
      keys: keys,
      password: oldPassword,
      userId: userId,
    );
    expect(opened, masterKey);
  });

  test('مفتاح الاسترجاع يفتح نفس masterKey حرفياً', () {
    final opened = Keyring.openWithRecovery(
      keys: keys,
      recoveryKeyText: recoveryKeyText,
      userId: userId,
    );
    expect(opened, masterKey);
  });

  test('كود قديم خاطئ يُرفض بلا تغيير أي شيء', () {
    final before = keys.toJson();
    expect(
      () => Keyring.openWithPassword(
        keys: keys,
        password: 'kode-khata-2026',
        userId: userId,
      ),
      throwsA(isA<AeadFailure>()),
    );
    // الحزمة لم تتغيّر (لا إعادة لف عند الفشل)
    expect(keys.toJson(), before);
  });

  test('مفتاح استرجاع صالح الشكل لكنه ليس مفتاح هذا الحساب يُرفض', () {
    final other = Keyring.formatRecoveryKey(Keyring.generateRecoveryKey().$2);
    expect(
      () => Keyring.openWithRecovery(
        keys: keys,
        recoveryKeyText: other,
        userId: userId,
      ),
      throwsA(isA<AeadFailure>()),
    );
  });

  test('مفتاح استرجاع مشوّه يُرفض قبل أي محاولة فك', () {
    expect(Keyring.parseRecoveryKey('1234'), isNull);
    expect(
      () => Keyring.openWithRecovery(
        keys: keys,
        recoveryKeyText: '1234',
        userId: userId,
      ),
      throwsA(isA<AeadFailure>()),
    );
  });

  test('إعادة اللف بالكود الجديد تُبقي نفس masterKey قابلاً للفتح', () {
    const newPassword = 'Kode-Jadid-2026';
    final rewrapped = Keyring.rewrapPassword(
      keys: keys,
      masterKey: masterKey,
      password: newPassword,
      userId: userId,
      iterations: keys.iterations,
    );
    // الكود الجديد يفتح نفس المفتاح
    expect(
      Keyring.openWithPassword(
        keys: rewrapped,
        password: newPassword,
        userId: userId,
      ),
      masterKey,
    );
    // ومفتاح الاسترجاع ما زال يفتحه (لم يُمسّ)
    expect(
      Keyring.openWithRecovery(
        keys: rewrapped,
        recoveryKeyText: recoveryKeyText,
        userId: userId,
      ),
      masterKey,
    );
    // والكود القديم لم يعد صالحاً — سلوك مقصود بعد تغيير الكود
    expect(
      () => Keyring.openWithPassword(
        keys: rewrapped,
        password: oldPassword,
        userId: userId,
      ),
      throwsA(isA<AeadFailure>()),
    );
  });

  test('رموز الفشل مميّزة وثابتة (تظهر للمستخدم للتشخيص)', () {
    const codes = <String>{
      RecoveryUnlockCode.deviceSecretAbsent,
      RecoveryUnlockCode.deviceBlobMissing,
      RecoveryUnlockCode.deviceUnwrapFailed,
      RecoveryUnlockCode.deviceNetwork,
      RecoveryUnlockCode.oldCodeWrong,
      RecoveryUnlockCode.recoveryKeyInvalid,
      RecoveryUnlockCode.recoveryKeyWrong,
    };
    expect(codes.length, 7);
    expect(codes.every((c) => c.length == 4), isTrue);
    expect(const RecoveryUnlock.device().needsSecret, isFalse);
    expect(const RecoveryUnlock.withOldPassword('x').needsSecret, isTrue);
  });
}
