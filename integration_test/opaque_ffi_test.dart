// اختبار Rust FFI من Dart على جهاز Android حقيقي (محاكي) — لا C ABI فقط.
// يُشغَّل عبر: flutter test integration_test/opaque_ffi_test.dart -d <device>
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:hesabati/crypto/opaque_ffi.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  const password = 'correct horse battery staple 2027!';
  const wrongPassword = 'correct horse battery staple 2026!';

  testWidgets('النواة الأصلية تُحمَّل داخل APK على Android', (tester) async {
    expect(Platform.isAndroid, isTrue, reason: 'هذا الاختبار مخصّص لأندرويد');
    final ffi = OpaqueFfi.instance;
    expect(ffi, isNotNull);
  });

  testWidgets('تسجيل ثم دخول ثم استرجاع MK على جهاز آخر', (tester) async {
    final ffi = OpaqueFfi.instance;

    final record = ffi.register(password);
    expect(record.length, 192, reason: 'حجم سجل OPAQUE ثابت');

    final exportA = ffi.loginExportKey(password, record);
    expect(exportA.length, 64);

    // كلمة مرور خاطئة لا تُنتج أي مفتاح
    expect(
      () => ffi.loginExportKey(wrongPassword, record),
      throwsA(isA<OpaqueFfiException>()
          .having((e) => e.code, 'code', OpaqueStatus.wrongPassword)),
    );

    // جهاز ثانٍ: نفس كلمة المرور ⇒ نفس مفتاح التصدير
    final exportB = ffi.loginExportKey(password, record);
    expect(exportB, equals(exportA));

    final mk = Uint8List.fromList(List<int>.generate(32, (i) => (i * 7 + 3) & 0xff));
    final wrapped = ffi.wrapMk(exportB, mk);
    expect(wrapped.length, 76, reason: 'salt|nonce|ct|tag');

    // جهاز ثالث: يفكّ نفس الغلاف
    final exportC = ffi.loginExportKey(password, record);
    expect(ffi.unwrapMk(exportC, wrapped, mk), isTrue);
    expect(Platform.isAndroid, isTrue);
  });

  testWidgets('الغلاف المعدَّل لا يُفتح (سلامة AEAD)', (tester) async {
    final ffi = OpaqueFfi.instance;
    final record = ffi.register(password);
    final export = ffi.loginExportKey(password, record);
    final mk = Uint8List(32);
    final wrapped = Uint8List.fromList(ffi.wrapMk(export, mk));
    wrapped[wrapped.length - 1] ^= 0x01;
    expect(ffi.unwrapMk(export, wrapped, mk), isFalse);
  });
}
