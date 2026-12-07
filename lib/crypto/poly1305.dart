/// Poly1305 (RFC 8439 §2.5) — حساب رسالة تحقق موثّق.
///
/// يُنفَّذ بحساب BigInt مباشر: أبطأ من التمثيل بـ26-bit limbs لكنه واضح
/// وصحيح بلا أخطاء تجاوز، وأحجام عملياتنا صغيرة (كيلوبايتات).
library;

import 'dart:math' as math;
import 'dart:typed_data';

BigInt _leToBig(List<int> bytes) {
  var result = BigInt.zero;
  for (var i = bytes.length - 1; i >= 0; i--) {
    result = (result << 8n) | BigInt.from(bytes[i] & 0xFF);
  }
  return result;
}

Uint8List _bigToLe(BigInt value, int length) {
  final out = Uint8List(length);
  var v = value;
  final mask = BigInt.from(0xFF);
  for (var i = 0; i < length; i++) {
    out[i] = (v & mask).toInt();
    v = v >> 8n;
  }
  return out;
}

/// يبني مفتاح `r` بعد عملية القصّ (clamp) المنصوص عليها في RFC.
BigInt _clampR(List<int> key) {
  final r = List<int>.from(key.sublist(0, 16));
  r[3] &= 15;
  r[7] &= 15;
  r[11] &= 15;
  r[15] &= 15;
  r[4] &= 252;
  r[8] &= 252;
  r[12] &= 252;
  return _leToBig(r);
}

/// يحسب وسم Poly1305 (16 بايت) لمفتاح من 32 بايت.
Uint8List poly1305Mac(List<int> key, List<int> message) {
  if (key.length != 32) {
    throw ArgumentError('مفتاح Poly1305 يجب أن يكون 32 بايت');
  }
  final r = _clampR(key);
  final s = _leToBig(key.sublist(16, 32));
  final p = (BigInt.one << 130n) - BigInt.from(5);

  var acc = BigInt.zero;
  for (var offset = 0; offset < message.length; offset += 16) {
    final end = math.min(offset + 16, message.length);
    final chunk = <int>[...message.sublist(offset, end), 0x01];
    final n = _leToBig(chunk);
    acc = ((acc + n) * r) % p;
  }
  acc = (acc + s) % (BigInt.one << 128n);
  return _bigToLe(acc, 16);
}

/// مقارنة ثابتة الزمن — تمنع تسريب موقع الخطأ.
bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}
