/// اشتقاق المفاتيح: HKDF-SHA256 (RFC 5869) وPBKDF2-HMAC-SHA256 (RFC 8018).
///
/// HMAC/SHA-256 من حزمة `crypto` الموقّعة والمقفلة مسبقاً — لا نكتب دالة تجزئة.
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// بايتات عشوائية آمنة تشفيرياً.
Uint8List secureRandomBytes(int length) {
  final rng = Random.secure();
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = rng.nextInt(256);
  }
  return out;
}

Uint8List hmacSha256(List<int> key, List<int> data) =>
    Uint8List.fromList(Hmac(sha256, key).convert(data).bytes);

/// HKDF-Extract.
Uint8List hkdfExtract({required List<int> salt, required List<int> ikm}) =>
    hmacSha256(salt.isEmpty ? List<int>.filled(32, 0) : salt, ikm);

/// HKDF-Expand.
Uint8List hkdfExpand({
  required List<int> prk,
  required List<int> info,
  required int length,
}) {
  if (length > 255 * 32) {
    throw ArgumentError('طول HKDF كبير جداً');
  }
  final out = BytesBuilder(copy: false);
  var previous = <int>[];
  var counter = 1;
  while (out.length < length) {
    final input = <int>[...previous, ...info, counter];
    previous = hmacSha256(prk, input);
    out.add(previous);
    counter++;
  }
  return Uint8List.sublistView(out.takeBytes(), 0, length);
}

/// HKDF كامل — يُستخدم لاشتقاق مفاتيح فرعية من مفتاح رئيسي.
Uint8List hkdf({
  required List<int> ikm,
  List<int> salt = const <int>[],
  List<int> info = const <int>[],
  required int length,
}) =>
    hkdfExpand(prk: hkdfExtract(salt: salt, ikm: ikm), info: info, length: length);

/// PBKDF2-HMAC-SHA256 — يبطئ تخمين كلمة المرور.
///
/// ملاحظة أمنية: كلمة المرور **لا تُستخدم كمفتاح بيانات**؛ تُستخدم لتغليف
/// المفتاح الرئيسي فقط (قرار 1).
Uint8List pbkdf2HmacSha256({
  required String password,
  required List<int> salt,
  required int iterations,
  required int length,
}) {
  if (iterations < 1) {
    throw ArgumentError('عدد التكرارات يجب أن يكون ≥ 1');
  }
  final passwordBytes = utf8.encode(password);
  final blocks = (length / 32).ceil();
  final out = BytesBuilder(copy: false);

  for (var block = 1; block <= blocks; block++) {
    final blockIndex = <int>[
      (block >> 24) & 0xFF,
      (block >> 16) & 0xFF,
      (block >> 8) & 0xFF,
      block & 0xFF,
    ];
    var u = hmacSha256(passwordBytes, <int>[...salt, ...blockIndex]);
    final acc = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = hmacSha256(passwordBytes, u);
      for (var k = 0; k < acc.length; k++) {
        acc[k] ^= u[k];
      }
    }
    out.add(acc);
  }

  return Uint8List.sublistView(out.takeBytes(), 0, length);
}
