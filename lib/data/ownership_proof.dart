import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'claim_key.dart';
import 'ed25519.dart';
import 'security_policy.dart';

/// نتيجة التحقق من كود إثبات الملكية.
class OwnershipProofCheck {
  final bool ok;
  final String? reason; // malformed | mismatch | expired | bad_signature
  final String? nonce;
  const OwnershipProofCheck._(this.ok, this.reason, this.nonce);

  factory OwnershipProofCheck.ok(String nonce) => OwnershipProofCheck._(true, null, nonce);
  factory OwnershipProofCheck.fail(String reason) => OwnershipProofCheck._(false, reason, null);
}

/// أكواد استلام الحسابات القديمة — **توقيع رقمي غير متماثل (Ed25519)**.
///
/// • التطبيق يحمل **المفتاح العام فقط** ويتحقق به. لا يوجد أي مفتاح خاص ولا HMAC
///   سرّي داخل APK.
/// • الإصدار يتم خارج التطبيق بأداة الدعم `tool/issue_claim_code.dart` بمفتاح خاص
///   محفوظ عند المالك.
/// • كل كود مربوط بحساب واحد + رقم هاتف واحد، ومحدود الصلاحية، ويُستهلك مرة واحدة.
///
/// الصيغة: `HSB2.<base64url(payload)>.<base64url(signature)>`
/// payload: `HSB2|<accountId>|<expiryMillis>|<nonce8>|<phoneDigits>`
class OwnershipProof {
  const OwnershipProof._();

  static const String prefix = 'HSB2';
  static const int nonceLength = 8;

  /// المفتاح العام المضمَّن (يمكن تجاوزه في الاختبارات فقط).
  static Uint8List defaultPublicKey() => hexToBytes(kClaimPublicKeyHex);

  static String payload({
    required int accountId,
    required int expiresMillis,
    required String nonce,
    required String phone,
  }) =>
      '$prefix|$accountId|$expiresMillis|$nonce|${normalizePhone(phone)}';

  /// إصدار كود — **لأداة الدعم والاختبارات فقط**. يحتاج المفتاح الخاص (بذرة 32 بايت).
  static String issue({
    required int accountId,
    required String phone,
    required List<int> privateSeed,
    DateTime? now,
    Duration? ttl,
    String? nonce,
  }) {
    final issuedAt = now ?? DateTime.now();
    final expiresMillis = issuedAt.add(ttl ?? SecurityPolicy.ownershipProofLifetime).millisecondsSinceEpoch;
    final value = nonce ?? randomNonce();
    final message = utf8.encode(payload(
      accountId: accountId,
      expiresMillis: expiresMillis,
      nonce: value,
      phone: phone,
    ));
    final signature = Ed25519.sign(seed: privateSeed, message: message);
    return '$prefix.${base64UrlNoPad(message)}.${base64UrlNoPad(signature)}';
  }

  /// التحقق — يُستدعى من طبقة المصادقة فقط، بمفتاح عام.
  static OwnershipProofCheck verify({
    required String code,
    required int accountId,
    required String phone,
    List<int>? publicKey,
    DateTime? now,
  }) {
    final parts = code.trim().split('.');
    if (parts.length != 3 || parts.first != prefix) {
      return OwnershipProofCheck.fail('malformed');
    }
    List<int> message;
    List<int> signature;
    try {
      message = base64UrlDecode(parts[1]);
      signature = base64UrlDecode(parts[2]);
    } catch (_) {
      return OwnershipProofCheck.fail('malformed');
    }
    if (signature.length != 64) return OwnershipProofCheck.fail('malformed');

    String text;
    try {
      text = utf8.decode(message);
    } catch (_) {
      return OwnershipProofCheck.fail('malformed');
    }
    final fields = text.split('|');
    if (fields.length != 5 || fields[0] != prefix) {
      return OwnershipProofCheck.fail('malformed');
    }
    final id = int.tryParse(fields[1]);
    final expiresMillis = int.tryParse(fields[2]);
    final nonce = fields[3];
    final phoneInCode = fields[4];
    if (id == null || expiresMillis == null || nonce.length != nonceLength) {
      return OwnershipProofCheck.fail('malformed');
    }
    if (id != accountId) return OwnershipProofCheck.fail('mismatch');
    if (phoneInCode != normalizePhone(phone)) return OwnershipProofCheck.fail('mismatch');
    if ((now ?? DateTime.now()).millisecondsSinceEpoch >= expiresMillis) {
      return OwnershipProofCheck.fail('expired');
    }

    final key = publicKey ?? defaultPublicKey();
    final valid = Ed25519.verify(publicKey: key, message: message, signature: signature);
    if (!valid) return OwnershipProofCheck.fail('bad_signature');
    return OwnershipProofCheck.ok(nonce);
  }

  static String randomNonce() {
    final rand = Random.secure();
    return List<int>.generate(4, (_) => rand.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static String normalizePhone(String input) => input.replaceAll(RegExp(r'\D'), '');

  static String base64UrlNoPad(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static List<int> base64UrlDecode(String value) {
    final padded = value.padRight(value.length + ((4 - value.length % 4) % 4), '=');
    return base64Url.decode(padded);
  }

  static Uint8List hexToBytes(String hex) {
    final clean = hex.trim().toLowerCase();
    if (clean.length != 64 || !RegExp(r'^[0-9a-f]{64}$').hasMatch(clean)) {
      throw const FormatException('claim public key must be 64 hex chars');
    }
    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }
}
