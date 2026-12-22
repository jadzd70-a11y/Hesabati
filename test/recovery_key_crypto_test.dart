import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/aead.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/password_flow.dart';
import 'package:hesabati/data/recovery_availability.dart';

/// إثبات crypto الكامل لمسار الاسترجاع — بلا خادم ولا قاعدة:
/// مفتاح صحيح يفتح، مفتاح خاطئ يُرفض، كلمة مرور خاطئة تُرفض، وإعادة التغليف
/// تُبقي نفس MK وتُبطل المفتاح القديم.
void main() {
  const userId = 'u-recovery-01';
  const password = 'Hesabati2027!';

  late WrappedKeySet keys;
  late List<int> masterKey;

  setUp(() {
    final enrolled = PasswordFlow.enroll(password: password, userId: userId);
    keys = enrolled.keys;
    masterKey = enrolled.masterKey;
  });

  test('كلمة المرور الصحيحة تفتح MK، والخاطئة تُرفض', () {
    expect(PasswordFlow.open(keys: keys, password: password, userId: userId),
        equals(masterKey));
    expect(PasswordFlow.tryOpen(keys: keys, password: 'wrong-pass-1', userId: userId),
        isNull);
  });

  test('مفتاح الاسترجاع الصحيح يفتح نفس MK', () {
    final (text, _) = Keyring.generateRecoveryKey();
    final rewrapped = Keyring.rewrapRecovery(
      keys: keys,
      masterKey: masterKey,
      recoveryKeyText: text,
      userId: userId,
    );
    expect(
      PasswordFlow.openWithRecovery(
          keys: rewrapped, recoveryKeyText: text, userId: userId),
      equals(masterKey),
    );
  });

  test('مفتاح استرجاع خاطئ يُرفض ولا يفتح شيئاً', () {
    final (good, _) = Keyring.generateRecoveryKey();
    final (bad, _) = Keyring.generateRecoveryKey();
    final rewrapped = Keyring.rewrapRecovery(
      keys: keys,
      masterKey: masterKey,
      recoveryKeyText: good,
      userId: userId,
    );
    expect(
      () => PasswordFlow.openWithRecovery(
          keys: rewrapped, recoveryKeyText: bad, userId: userId),
      throwsA(isA<AeadFailure>()),
    );
  });

  test('مفتاح بصيغة تالفة يُرفض قبل أي محاولة فك', () {
    expect(Keyring.isValidRecoveryKey('XXXX-XXXX'), isFalse);
    expect(Keyring.isValidRecoveryKey(''), isFalse);
    final (text, _) = Keyring.generateRecoveryKey();
    expect(Keyring.isValidRecoveryKey(text), isTrue);

    // تغيير حرف واحد في مجموعة التحقق يجب أن يُكشف.
    final tampered = text.substring(0, text.length - 1) +
        (text.endsWith('0') ? '1' : '0');
    expect(Keyring.isValidRecoveryKey(tampered), isFalse);

    // وآخر حرف يحمل بتّات حشو: تغييره يجب أن يُرفض أيضاً (لا يُتجاهل بصمت).
    const lastIdx = 43; // آخر حرف في 44 حرفاً
    final lastChar = text.replaceAll('-', '')[lastIdx];
    final paddingTamper = text.substring(0, text.length - 1) +
        (lastChar == 'Z' ? 'Y' : 'Z');
    expect(Keyring.isValidRecoveryKey(paddingTamper), isFalse,
        reason: 'بتّات الحشو غير الأصفار تُرفض بدل أن تُقبل كأنها صحيحة');
  });

  test('صيغة العرض: 44 حرفاً في 11 مجموعة', () {
    final (text, _) = Keyring.generateRecoveryKey();
    final groups = text.split('-');
    expect(groups.length, 11);
    expect(text.replaceAll('-', '').length, 44);
  });

  test('إعادة التغليف تُبقي MK وتُبطل المفتاح القديم', () {
    final (oldKey, _) = Keyring.generateRecoveryKey();
    final withOld = Keyring.rewrapRecovery(
      keys: keys,
      masterKey: masterKey,
      recoveryKeyText: oldKey,
      userId: userId,
    );

    final (newKey, _) = Keyring.generateRecoveryKey();
    final withNew = Keyring.rewrapRecovery(
      keys: withOld,
      masterKey: masterKey,
      recoveryKeyText: newKey,
      userId: userId,
    );

    expect(PasswordFlow.openWithRecovery(
            keys: withNew, recoveryKeyText: newKey, userId: userId),
        equals(masterKey));
    expect(
      () => PasswordFlow.openWithRecovery(
          keys: withNew, recoveryKeyText: oldKey, userId: userId),
      throwsA(isA<AeadFailure>()),
      reason: 'المفتاح القديم لم يعد صالحاً',
    );
    // كلمة المرور تعمل دائماً ولم تتغيّر.
    expect(PasswordFlow.tryOpen(keys: withNew, password: password, userId: userId),
        equals(masterKey));
  });

  test('بوابة الواجهة: الاسترجاع غير معروض كمتاح قبل إثباته', () {
    // المسار مُثبت على الخادم الحقيقي وموصول بالواجهة ⇒ متاح.
    expect(RecoveryPath.isAvailable, isTrue);
    expect(RecoveryPath.provenOnRealServer, isTrue);
    expect(RecoveryPath.disabledReason, isNotEmpty);
    // الشرح يجب أن يبقى صادقاً: لا وعد باسترجاع حساب بريد بلا بريد.
    expect(RecoveryPath.disabledReason.contains('البريد'), isTrue);
    expect(RecoveryPath.buttonHint, RecoveryPath.disabledReason);
  });
}
