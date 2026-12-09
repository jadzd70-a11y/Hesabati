import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/password_flow.dart';
import 'package:hesabati/crypto/keyring.dart';

void main() {
  const user = 'user-a';

  test('إنشاء حساب ثم فتحه بنفس كلمة المرور يعطي نفس MK', () {
    final e = PasswordFlow.enroll(password: 'Hesabati2027x', userId: user);
    final opened = PasswordFlow.open(keys: e.keys, password: 'Hesabati2027x', userId: user);
    expect(opened, equals(e.masterKey));
    expect(e.masterKey.length, Keyring.masterKeyLength);
  });

  test('كلمة مرور خاطئة لا تفتح MK', () {
    final e = PasswordFlow.enroll(password: 'Hesabati2027x', userId: user);
    expect(PasswordFlow.tryOpen(keys: e.keys, password: 'Wrong2027x', userId: user), isNull);
  });

  test('مفتاح الاسترجاع يفتح نفس MK (وليس مفتاحاً مختلفاً)', () {
    final e = PasswordFlow.enroll(password: 'Hesabati2027x', userId: user);
    final viaRecovery = PasswordFlow.openWithRecovery(
      keys: e.keys,
      recoveryKeyText: e.recoveryKeyText,
      userId: user,
    );
    expect(viaRecovery, equals(e.masterKey));
  });

  test('تلاعب في الغلاف يُرفض (AEAD)', () {
    final e = PasswordFlow.enroll(password: 'Hesabati2027x', userId: user);
    final tampered = WrappedKeySet(
      passwordSalt: e.keys.passwordSalt,
      iterations: e.keys.iterations,
      wrappedByPassword: '${e.keys.wrappedByPassword.substring(0, e.keys.wrappedByPassword.length - 4)}AAAA',
      wrappedByRecovery: e.keys.wrappedByRecovery,
      keyVersion: e.keys.keyVersion,
    );
    expect(PasswordFlow.tryOpen(keys: tampered, password: 'Hesabati2027x', userId: user), isNull);
  });

  test('ربط MK بـuser_id: غلاف مستخدم آخر لا يُفتح', () {
    final e = PasswordFlow.enroll(password: 'Hesabati2027x', userId: user);
    expect(PasswordFlow.tryOpen(keys: e.keys, password: 'Hesabati2027x', userId: 'user-b'), isNull);
  });

  test('مستخدمان مختلفان بنفس كلمة المرور يحصلان على MK مختلف', () {
    final a = PasswordFlow.enroll(password: 'Hesabati2027x', userId: 'user-a');
    final b = PasswordFlow.enroll(password: 'Hesabati2027x', userId: 'user-b');
    expect(a.masterKey, isNot(equals(b.masterKey)));
  });

  test('قواعد كلمة المرور', () {
    expect(PasswordFlow.validatePassword('short1'), isNotNull);
    expect(PasswordFlow.validatePassword('onlylettersx'), isNotNull);
    expect(PasswordFlow.validatePassword('Hesabati2027x'), isNull);
  });

  test('MK موجود يُعاد استخدامه ولا يُستبدل', () {
    final existing = Uint8List.fromList(List<int>.generate(32, (i) => i));
    final e = PasswordFlow.enroll(password: 'Hesabati2027x', userId: user, masterKey: existing);
    expect(e.masterKey, equals(existing));
    expect(PasswordFlow.open(keys: e.keys, password: 'Hesabati2027x', userId: user), equals(existing));
  });
}
