/// ترميز Base32 (Crockford) — لكتابة مفاتيح الاسترجاع بشكل مقروء وآمن للنسخ.
///
/// الحروف المستثناة (I, L, O, U) تمنع الالتباس عند النسخ اليدوي، ويُقبل
/// استبدالها تلقائياً عند الإدخال (O→0، I/L→1).
library;

import 'dart:typed_data';

const String crockfordAlphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

String encodeBase32(List<int> bytes) {
  final out = StringBuffer();
  var buffer = 0;
  var bits = 0;
  for (final byte in bytes) {
    buffer = (buffer << 8) | (byte & 0xFF);
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      out.write(crockfordAlphabet[(buffer >> bits) & 0x1F]);
    }
  }
  if (bits > 0) {
    out.write(crockfordAlphabet[(buffer << (5 - bits)) & 0x1F]);
  }
  return out.toString();
}

/// يعيد `null` عند وجود حرف غير صالح — لا يرمي، لأن المدخل من المستخدم.
Uint8List? decodeBase32(String input, {int? expectedBytes}) {
  final cleaned = input
      .toUpperCase()
      .replaceAll(RegExp(r'[\s\-_]'), '')
      .replaceAll('O', '0')
      .replaceAll('I', '1')
      .replaceAll('L', '1');

  var buffer = 0;
  var bits = 0;
  final out = <int>[];
  for (final char in cleaned.split('')) {
    final index = crockfordAlphabet.indexOf(char);
    if (index < 0) return null;
    buffer = (buffer << 5) | index;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.add((buffer >> bits) & 0xFF);
    }
  }
  if (expectedBytes != null && out.length != expectedBytes) {
    return null;
  }
  return Uint8List.fromList(out);
}
