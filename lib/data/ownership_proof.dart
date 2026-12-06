import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'security_policy.dart';

/// نتيجة التحقق من كود إثبات الملكية.
class OwnershipProofCheck {
  final bool ok;
  final String? reason; // expired | malformed | mismatch
  final String? nonce;
  const OwnershipProofCheck._(this.ok, this.reason, this.nonce);

  factory OwnershipProofCheck.ok(String nonce) => OwnershipProofCheck._(true, null, nonce);
  factory OwnershipProofCheck.fail(String reason) => OwnershipProofCheck._(false, reason, null);
}

/// أكواد إثبات الملكية — تعمل دون شبكة، ومربوطة بالحساب والغرض والوقت، وتُستعمل مرة واحدة.
///
/// الصيغة:  HSB1-<accountId>-<expiryMillis>-<nonce8>-<mac12>
///
/// توليد الكود يتم في أداة الدعم `tool/issue_claim_code.dart` (لا تُضمَّن في التطبيق)،
/// وتسليمه للمستخدم يمر عبر قناة تحقّق خارج التطبيق. التطبيق يتحقق فقط.
class OwnershipProof {
  const OwnershipProof._();

  static const String prefix = 'HSB1';

  /// يُستخدم في أداة الدعم والاختبارات — غير مستدعى من واجهات التطبيق.
  static String issue({
    required int accountId,
    required String phone,
    DateTime? now,
    Duration? ttl,
    String? nonce,
  }) {
    final issuedAt = now ?? DateTime.now();
    final expires = issuedAt.add(ttl ?? SecurityPolicy.ownershipProofLifetime);
    final value = nonce ?? _randomNonce();
    final payload = _payload(
      accountId: accountId,
      expiresMillis: expires.millisecondsSinceEpoch,
      nonce: value,
      phone: _normalizePhone(phone),
    );
    return '$prefix-$accountId-${expires.millisecondsSinceEpoch}-$value-${_mac(payload).substring(0, 12)}';
  }

  static OwnershipProofCheck verify({
    required String code,
    required int accountId,
    required String phone,
    DateTime? now,
  }) {
    final parts = code.trim().split('-');
    if (parts.length != 5 || parts.first != prefix) {
      return OwnershipProofCheck.fail('malformed');
    }
    final codeAccount = int.tryParse(parts[1]);
    final expiresMillis = int.tryParse(parts[2]);
    final nonce = parts[3];
    final mac = parts[4];
    if (codeAccount == null || expiresMillis == null || nonce.length != 8 || mac.length != 12) {
      return OwnershipProofCheck.fail('malformed');
    }
    if (codeAccount != accountId) {
      return OwnershipProofCheck.fail('mismatch');
    }
    final current = (now ?? DateTime.now()).millisecondsSinceEpoch;
    if (current >= expiresMillis) {
      return OwnershipProofCheck.fail('expired');
    }
    final payload = _payload(
      accountId: accountId,
      expiresMillis: expiresMillis,
      nonce: nonce,
      phone: _normalizePhone(phone),
    );
    final expected = _mac(payload).substring(0, 12);
    if (!_constantTimeEquals(expected, mac.toLowerCase())) {
      return OwnershipProofCheck.fail('mismatch');
    }
    return OwnershipProofCheck.ok(nonce);
  }

  static String _payload({
    required int accountId,
    required int expiresMillis,
    required String nonce,
    required String phone,
  }) =>
      '$prefix|$accountId|$expiresMillis|$nonce|$phone';

  static String _mac(String payload) => Hmac(
        sha256,
        utf8.encode(SecurityPolicy.ownershipProofKey),
      ).convert(utf8.encode(payload)).toString();

  static String _normalizePhone(String input) => input.replaceAll(RegExp(r'\D'), '');

  static String _randomNonce() {
    final rand = Random.secure();
    return List<int>.generate(4, (_) => rand.nextInt(256))
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
  }

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }
}
