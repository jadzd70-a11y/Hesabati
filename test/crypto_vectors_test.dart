import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/aead.dart';
import 'package:hesabati/crypto/chacha20.dart';
import 'package:hesabati/crypto/kdf.dart';
import 'package:hesabati/crypto/poly1305.dart';

Uint8List hex(String value) {
  final clean = value.replaceAll(RegExp(r'[^0-9a-fA-F]'), '');
  final out = Uint8List(clean.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

String toHex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

void main() {
  group('ChaCha20 — متجهات RFC 8439', () {
    test('§2.3.2 كتلة keystream عند العدّاد 1', () {
      final key = hex(
        '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f',
      );
      final nonce = hex('000000090000004a00000000');

      final block = chacha20Block(key, 1, nonce);

      expect(
        toHex(block),
        '10f1e7e4d13b5915500fdd1fa32071c4'
        'c7d1f4c733c068030422aa9ac3d46c4e'
        'd2826446079faa0914c2d705d98b02a2'
        'b5129cd1de164eb9cbd083e8a2503c4e',
      );
    });

    test('تشفير نص RFC §2.4.2 (nonce مختلف عن §2.3.2)', () {
      final key = hex(
        '000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f',
      );
      final nonce = hex('000000000000004a00000000');
      const plaintext =
          "Ladies and Gentlemen of the class of '99: If I could offer you "
          'only one tip for the future, sunscreen would be it.';

      final ciphertext = chacha20Xor(key, nonce, 1, utf8.encode(plaintext));

      expect(
        toHex(ciphertext),
        '6e2e359a2568f98041ba0728dd0d6981e97e7aec1d4360c20a27afccfd9fae0b'
        'f91b65c5524733ab8f593dabcd62b3571639d624e65152ab8f530c359f0861d8'
        '07ca0dbf500d6a6156a38e088a22b65e52bc514d16ccf806818ce91ab7793736'
        '5af90bbf74a35be6b40b8eedf2785e42874d',
      );

      // والعكس يعيد النص الأصلي
      expect(utf8.decode(chacha20Xor(key, nonce, 1, ciphertext)), plaintext);
    });
  });

  test('Poly1305 — متجه RFC 8439 §2.5.2', () {
    final key = hex('85d6be7857556d337f4452fe42d506a80103808afb0db2fd4abff6af4149f51b');
    final message = utf8.encode('Cryptographic Forum Research Group');

    expect(toHex(poly1305Mac(key, message)), 'a8061dc1305136c6c22b8baf0c0127a9');
  });

  group('ChaCha20-Poly1305 AEAD — متجه RFC 8439 §2.8.2', () {
    final key = hex(
      '808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f',
    );
    final nonce = hex('070000004041424344454647');
    final aad = hex('50515253c0c1c2c3c4c5c6c7');
    const plaintext =
        "Ladies and Gentlemen of the class of '99: If I could offer you "
        'only one tip for the future, sunscreen would be it.';

    test('التشفير يطابق الناتج المرجعي (نص + وسم)', () {
      final sealed = Aead.seal(
        key: key,
        nonce: nonce,
        plaintext: utf8.encode(plaintext),
        aad: aad,
      );

      expect(
        toHex(sealed),
        'd31a8d34648e60db7b86afbc53ef7ec2a4aded51296e08fea9e2b5a736ee62d6'
        '3dbea45e8ca9671282fafb69da92728b1a71de0a9e060b2905d6a5b67ecd3b36'
        '92ddbd7f2d778b8c9803aee328091b58fab324e4fad675945585808b4831d7bc'
        '3ff4def08e4b7a9de576d26586cec64b6116'
        '1ae10b594f09e26a7e902ecbd0600691',
      );
    });

    test('فك التشفير يعيد النص الأصلي', () {
      final sealed = Aead.seal(
        key: key,
        nonce: nonce,
        plaintext: utf8.encode(plaintext),
        aad: aad,
      );
      final opened = Aead.open(key: key, nonce: nonce, sealed: sealed, aad: aad);
      expect(utf8.decode(opened), plaintext);
    });
  });

  group('كشف التلاعب', () {
    final key = List<int>.generate(32, (i) => i);
    final nonce = List<int>.generate(12, (i) => i + 1);

    test('تغيير بايت في النص المشفّر يرمي خطأ ولا يعيد بيانات', () {
      final sealed = Aead.seal(key: key, nonce: nonce, plaintext: utf8.encode('رصيد البيت 1250'));
      final tampered = Uint8List.fromList(sealed);
      tampered[3] ^= 0x01;

      expect(
        () => Aead.open(key: key, nonce: nonce, sealed: tampered),
        throwsA(isA<AeadFailure>()),
      );
    });

    test('تغيير الوسم يرمي خطأ', () {
      final sealed = Aead.seal(key: key, nonce: nonce, plaintext: utf8.encode('مبلغ'));
      final tampered = Uint8List.fromList(sealed);
      tampered[tampered.length - 1] ^= 0xFF;

      expect(
        () => Aead.open(key: key, nonce: nonce, sealed: tampered),
        throwsA(isA<AeadFailure>()),
      );
    });

    test('مفتاح خاطئ لا يفك التشفير', () {
      final sealed = Aead.seal(key: key, nonce: nonce, plaintext: utf8.encode('سري'));
      final wrongKey = List<int>.generate(32, (i) => 255 - i);

      expect(
        () => Aead.open(key: wrongKey, nonce: nonce, sealed: sealed),
        throwsA(isA<AeadFailure>()),
      );
    });

    test('AAD مختلف يمنع الفك (ربط السياق بالبيانات)', () {
      final sealed = Aead.seal(key: key, nonce: nonce, plaintext: utf8.encode('x'), aad: utf8.encode('user-1'));

      expect(
        () => Aead.open(key: key, nonce: nonce, sealed: sealed, aad: utf8.encode('user-2')),
        throwsA(isA<AeadFailure>()),
      );
    });

    test('نص فارغ يعمل بشكل صحيح', () {
      final sealed = Aead.seal(key: key, nonce: nonce, plaintext: const <int>[]);
      expect(sealed.length, Aead.tagLength);
      expect(Aead.open(key: key, nonce: nonce, sealed: sealed), isEmpty);
    });
  });

  group('اشتقاق المفاتيح', () {
    test('HKDF-SHA256 — RFC 5869 حالة الاختبار 1', () {
      final ikm = hex('0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b');
      final salt = hex('000102030405060708090a0b0c');
      final info = hex('f0f1f2f3f4f5f6f7f8f9');

      final prk = hkdfExtract(salt: salt, ikm: ikm);
      expect(
        toHex(prk),
        '077709362c2e32df0ddc3f0dc47bba6390b6c73bb50f9c3122ec844ad7c2b3e5',
      );

      final okm = hkdfExpand(prk: prk, info: info, length: 42);
      expect(
        toHex(okm),
        '3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf'
        '34007208d5b887185865',
      );
    });

    test('PBKDF2-HMAC-SHA256 — متجه قياسي (كلمة "password"، ملح "salt")', () {
      final dk = pbkdf2HmacSha256(
        password: 'password',
        salt: utf8.encode('salt'),
        iterations: 1,
        length: 32,
      );
      expect(
        toHex(dk),
        '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b',
      );
    });

    test('PBKDF2 حتمي ويتغير بتغير الملح', () {
      final a = pbkdf2HmacSha256(password: 'كلمة', salt: utf8.encode('s1'), iterations: 1200, length: 32);
      final b = pbkdf2HmacSha256(password: 'كلمة', salt: utf8.encode('s1'), iterations: 1200, length: 32);
      final c = pbkdf2HmacSha256(password: 'كلمة', salt: utf8.encode('s2'), iterations: 1200, length: 32);

      expect(toHex(a), toHex(b));
      expect(toHex(a), isNot(toHex(c)));
      expect(a.length, 32);
    });

    test('العشوائية آمنة وتنتج قيماً مختلفة', () {
      final a = secureRandomBytes(32);
      final b = secureRandomBytes(32);
      expect(toHex(a), isNot(toHex(b)));
      expect(a.length, 32);
    });
  });
}
