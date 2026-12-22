import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:hesabati/data/ed25519.dart';

/// توليد زوج مفاتيح جديد لأكواد استلام الحسابات (Ed25519) — أداة تدوير فقط.
///
/// الاستخدام: `dart run tool/claim_keygen.dart`
///
/// • المفتاح العام (64 hex) يُوضع في `lib/data/claim_key.dart` ويُشحن في التطبيق.
/// • المفتاح الخاص (بذرة 32 بايت) يُحفظ **خارج التطبيق والمستودع**، ويُستعمل مع
///   `tool/issue_claim_code.dart` عبر متغيّر البيئة `HESABATI_CLAIM_PRIVATE_KEY`
///   أو ملف مفتاح.
///
/// تحذير: لا تُودِع المفتاح الخاص في git ولا في CI ولا في أي سجل.
void main() {
  final Uint8List seed = Ed25519.generateSeed();
  final public = Ed25519.publicKeyFromSeed(seed);
  final seedHex = seed.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  final pubHex = public.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  stdout.writeln('PUBLIC_KEY_HEX=$pubHex');
  stdout.writeln('PRIVATE_SEED_HEX=$seedHex');
  stdout.writeln('PRIVATE_SEED_BASE64=${base64Url.encode(seed)}');
  stderr.writeln('احفظ المفتاح الخاص خارج المستودع، ولا تشاركه. المفتاح العام فقط هو ما يُشحن.');
}
