/// AEAD موثّق: ChaCha20-Poly1305 (RFC 8439 §2.8).
///
/// هذا هو الأساس لكل تشفير في التطبيق (بيانات مالية، مفاتيح، عمليات مزامنة).
/// الواجهة مقصودة بشكل بسيط كي تُستبدل بمكتبة مدقّقة (cryptography/pointycastle)
/// بتغيير هذا الملف وحده.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'chacha20.dart';
import 'poly1305.dart';

/// خطأ في سلامة البيانات المشفّرة — لا يُعاد أي نص صريح عند حدوثه.
class AeadFailure implements Exception {
  final String message;
  const AeadFailure(this.message);
  @override
  String toString() => message;
}

class Aead {
  const Aead._();

  static const int tagLength = 16;
  static const int keyLength = 32;
  static const int nonceLength = 12;

  /// يشفّر ويعيد `ciphertext || tag`.
  static Uint8List seal({
    required List<int> key,
    required List<int> nonce,
    required List<int> plaintext,
    List<int> aad = const <int>[],
  }) {
    if (key.length != keyLength) {
      throw ArgumentError('مفتاح AEAD يجب أن يكون 32 بايت');
    }
    if (nonce.length != nonceLength) {
      throw ArgumentError('nonce يجب أن يكون 12 بايت');
    }

    final oneTimeKey = chacha20Block(key, 0, nonce).sublist(0, 32);
    final ciphertext = chacha20Xor(key, nonce, 1, plaintext);
    final tag = _tag(oneTimeKey, aad, ciphertext);

    final out = Uint8List(ciphertext.length + tagLength);
    out.setRange(0, ciphertext.length, ciphertext);
    out.setRange(ciphertext.length, out.length, tag);
    return out;
  }

  /// يفكّ التشفير ويتحقق من الوسم. يرمي [AeadFailure] عند أي تلاعب.
  static Uint8List open({
    required List<int> key,
    required List<int> nonce,
    required List<int> sealed,
    List<int> aad = const <int>[],
  }) {
    if (sealed.length < tagLength) {
      throw const AeadFailure('بيانات مشفّرة أقصر من الوسم');
    }
    final ciphertext = sealed.sublist(0, sealed.length - tagLength);
    final tag = sealed.sublist(sealed.length - tagLength);

    final oneTimeKey = chacha20Block(key, 0, nonce).sublist(0, 32);
    final expected = _tag(oneTimeKey, aad, ciphertext);
    if (!constantTimeEquals(expected, tag)) {
      throw const AeadFailure('فشل التحقق من سلامة البيانات (تلاعب أو مفتاح خاطئ)');
    }
    return chacha20Xor(key, nonce, 1, ciphertext);
  }

  static Uint8List _tag(List<int> oneTimeKey, List<int> aad, List<int> ciphertext) {
    final mac = BytesBuilder(copy: false)
      ..add(aad)
      ..add(_pad16(aad.length))
      ..add(ciphertext)
      ..add(_pad16(ciphertext.length))
      ..add(_le64(aad.length))
      ..add(_le64(ciphertext.length));
    return poly1305Mac(oneTimeKey, mac.takeBytes());
  }

  static List<int> _pad16(int length) {
    final remainder = length % 16;
    return remainder == 0 ? const <int>[] : List<int>.filled(16 - remainder, 0);
  }

  static List<int> _le64(int value) {
    final out = List<int>.filled(8, 0);
    var v = value;
    for (var i = 0; i < 8; i++) {
      out[i] = v & 0xFF;
      v >>= 8;
    }
    return out;
  }

  // ---------- مساعدات نصية ----------

  static Uint8List sealUtf8({
    required List<int> key,
    required List<int> nonce,
    required String plaintext,
    String aad = '',
  }) =>
      seal(
        key: key,
        nonce: nonce,
        plaintext: utf8.encode(plaintext),
        aad: utf8.encode(aad),
      );

  static String openUtf8({
    required List<int> key,
    required List<int> nonce,
    required List<int> sealed,
    String aad = '',
  }) =>
      utf8.decode(open(
        key: key,
        nonce: nonce,
        sealed: sealed,
        aad: utf8.encode(aad),
      ));
}
