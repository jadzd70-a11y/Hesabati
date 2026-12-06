import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/ed25519.dart';

/// تحقق من تنفيذ Ed25519 مقابل متجهات الاختبار الرسمية في RFC 8032 (§7.1).
void main() {
  Uint8List hex(String value) {
    final clean = value.trim();
    return Uint8List.fromList(
      List<int>.generate(clean.length ~/ 2, (i) => int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16)),
    );
  }

  String toHex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  const vectors = <List<String>>[
    // seed, public, message, signature  — RFC 8032 TEST 1 (empty message)
    [
      '9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60',
      'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
      '',
      'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
    ],
    // TEST 2 (1 byte message)
    [
      '4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb',
      '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
      '72',
      '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
    ],
    // TEST 3 (2 byte message)
    [
      'c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7',
      'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025',
      'af82',
      '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a',
    ],
  ];

  test('اشتقاق المفتاح العام مطابق لـRFC 8032', () {
    for (final v in vectors) {
      final seed = hex(v[0]);
      expect(toHex(Ed25519.publicKeyFromSeed(seed)), v[1]);
    }
  });

  test('التوقيع مطابق بايت-ببايت لمتجهات RFC 8032', () {
    for (final v in vectors) {
      final seed = hex(v[0]);
      final message = hex(v[2]);
      expect(toHex(Ed25519.sign(seed: seed, message: message)), v[3]);
    }
  });

  test('التحقق يقبل التوقيع الصحيح ويرفض أي تعديل', () {
    for (final v in vectors) {
      final public = hex(v[1]);
      final message = hex(v[2]);
      final signature = hex(v[3]);

      expect(Ed25519.verify(publicKey: public, message: message, signature: signature), isTrue);

      // تعديل في الرسالة
      expect(
        Ed25519.verify(publicKey: public, message: <int>[...message, 0x00], signature: signature),
        isFalse,
      );

      // تعديل في التوقيع
      final tampered = Uint8List.fromList(signature);
      tampered[10] ^= 0x01;
      expect(Ed25519.verify(publicKey: public, message: message, signature: tampered), isFalse);

      // مفتاح عام خاطئ
      final otherSeed = Uint8List(32)..fillRange(0, 32, 7);
      final otherPublic = Ed25519.publicKeyFromSeed(otherSeed);
      if (toHex(otherPublic) != v[1]) {
        expect(Ed25519.verify(publicKey: otherPublic, message: message, signature: signature), isFalse);
      }

      // أطوال غير صالحة
      expect(Ed25519.verify(publicKey: public.sublist(0, 31), message: message, signature: signature), isFalse);
      expect(Ed25519.verify(publicKey: public, message: message, signature: signature.sublist(0, 63)), isFalse);
    }
  });

  test('دورة كاملة: توليد بذرة عشوائية ثم توقيع وتحقق', () {
    final seed = Ed25519.generateSeed();
    final public = Ed25519.publicKeyFromSeed(seed);
    final message = utf8.encode('HSB2|7|1796600000000|deadbeef|0612345678');
    final signature = Ed25519.sign(seed: seed, message: message);
    expect(Ed25519.verify(publicKey: public, message: message, signature: signature), isTrue);
    expect(
      Ed25519.verify(publicKey: public, message: utf8.encode('HSB2|8|1796600000000|deadbeef|0612345678'), signature: signature),
      isFalse,
    );
  });
}
