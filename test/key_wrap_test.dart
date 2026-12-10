import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/key_wrap.dart';
import 'package:hesabati/crypto/keyring.dart';

Uint8List mk() => Uint8List.fromList(List<int>.generate(32, (i) => (i * 5 + 1) & 0xff));
Uint8List exportKey(int seed) =>
    Uint8List.fromList(List<int>.generate(64, (i) => (i * seed + 7) & 0xff));

void main() {
  const user = 'acct-1';

  test('نفس exportKey ونفس الحساب ⇒ نفس مفتاح التغليف (تسجيل = دخول)', () {
    final a = MkWrap.deriveKey(exportKey: exportKey(3), userId: user);
    final b = MkWrap.deriveKey(exportKey: exportKey(3), userId: user);
    expect(a, equals(b));
    expect(a.length, 32);
  });

  test('حساب آخر ⇒ مفتاح آخر، ولا يُفتح الغلاف عبره', () {
    final blob = MkWrap.wrapFromExport(masterKey: mk(), exportKey: exportKey(3), userId: user);
    final otherKey = MkWrap.deriveKey(exportKey: exportKey(3), userId: 'acct-2');
    expect(otherKey, isNot(equals(MkWrap.deriveKey(exportKey: exportKey(3), userId: user))));
    expect(
      () => MkWrap.unwrap(blob: blob, keyWrapKey: otherKey, userId: 'acct-2'),
      throwsA(anything),
    );
  });

  test('دورة كاملة: غلاف ثم فك يعيد نفس MK', () {
    final master = mk();
    final blob = MkWrap.wrapFromExport(masterKey: master, exportKey: exportKey(5), userId: user);
    final opened = MkWrap.unwrapFromExport(blob: blob, exportKey: exportKey(5), userId: user);
    expect(opened, equals(master));
  });

  test('exportKey مختلف (دخول بحساب آخر) لا يفتح الغلاف', () {
    final blob = MkWrap.wrapFromExport(masterKey: mk(), exportKey: exportKey(5), userId: user);
    expect(
      () => MkWrap.unwrapFromExport(blob: blob, exportKey: exportKey(9), userId: user),
      throwsA(anything),
    );
  });

  test('تلاعب بالغلاف مرفوض (AEAD)', () {
    final blob = MkWrap.wrapFromExport(masterKey: mk(), exportKey: exportKey(5), userId: user);
    final tampered = '${blob.substring(0, blob.length - 4)}AAAA';
    expect(
      () => MkWrap.unwrapFromExport(blob: tampered, exportKey: exportKey(5), userId: user),
      throwsA(anything),
    );
  });

  test('الصف المخزَّن لا يحتوي exportKey ولا MK ولا مفتاح التغليف', () {
    final e = exportKey(5);
    final master = mk();
    final row = MkWrapRecord(
      userId: user,
      kind: 'password',
      wrappedMk: MkWrap.wrapFromExport(masterKey: master, exportKey: e, userId: user),
    ).toRow();
    final json = jsonEncode(row).toLowerCase();
    expect(json.contains(base64Encode(e).toLowerCase()), isFalse);
    expect(json.contains(base64Encode(master).toLowerCase()), isFalse);
    expect(json.contains(base64Encode(MkWrap.deriveKey(exportKey: e, userId: user)).toLowerCase()), isFalse);
    expect(json.contains('export_key'), isFalse);
    expect(json.contains('key_wrap'), isFalse);
  });

  test('الحساب القديم يبقى قابلاً للفتح بكلمة المرور (توافق)', () {
    final legacy = PasswordFlowLike.legacyWrap(master: mk(), password: 'Hesabati2027x', user: user);
    expect(legacy.opened, equals(legacy.master));
  });
}

/// غلاف قديم مبني على كلمة المرور — يبقى يعمل ولا يُستبدل تلقائياً.
class PasswordFlowLike {
  static ({Uint8List master, Uint8List opened}) legacyWrap({
    required Uint8List master,
    required String password,
    required String user,
  }) {
    final salt = Uint8List.fromList(List<int>.generate(16, (i) => i + 1));
    final key = Keyring.passwordKey(password: password, salt: salt, iterations: 1000);
    final blob = Keyring.wrap(keyToWrap: master, wrappingKey: key, context: 'hesabati/mk/password/$user');
    final opened = Keyring.unwrap(blob: blob, wrappingKey: key, context: 'hesabati/mk/password/$user');
    return (master: master, opened: opened);
  }
}
