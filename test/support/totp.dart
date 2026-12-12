/// حساب رموز TOTP (RFC 6238) داخل الاختبارات فقط.
///
/// يُستخدم للتحقق من أن الخادم (الوهمي والحقيقي) يقبل رموزاً حقيقية يولّدها
/// تطبيق مصادقة قياسي — لا رموز ثابتة مكتوبة في الاختبار.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const String _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

/// فك ترميز Base32 (بلا حشو) إلى بايتات.
Uint8List base32Decode(String input) {
  final clean = input.replaceAll('=', '').replaceAll(' ', '').toUpperCase();
  final out = <int>[];
  var buffer = 0;
  var bits = 0;
  for (final ch in clean.split('')) {
    final value = _alphabet.indexOf(ch);
    if (value < 0) throw FormatException('حرف Base32 غير صالح: $ch');
    buffer = (buffer << 5) | value;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.add((buffer >> bits) & 0xFF);
    }
  }
  return Uint8List.fromList(out);
}

/// رمز TOTP الحالي للمفتاح السري (Base32).
///
/// [at] يسمح بتوليد رمز لحظة محددة (لاختبار انتهاء الصلاحية).
String generateTotp(
  String base32Secret, {
  DateTime? at,
  int digits = 6,
  int period = 30,
}) {
  final moment = (at ?? DateTime.now().toUtc()).toUtc();
  final counter = moment.millisecondsSinceEpoch ~/ 1000 ~/ period;
  final key = base32Decode(base32Secret);
  final message = ByteData(8)..setUint64(0, counter, Endian.big);
  final hash = Hmac(sha1, key).convert(message.buffer.asUint8List()).bytes;
  final offset = hash[hash.length - 1] & 0x0F;
  final binary = ((hash[offset] & 0x7F) << 24) |
      ((hash[offset + 1] & 0xFF) << 16) |
      ((hash[offset + 2] & 0xFF) << 8) |
      (hash[offset + 3] & 0xFF);
  final code = binary % _pow(10, digits);
  return code.toString().padLeft(digits, '0');
}

/// يقبل الرمز الحالي أو الرمز المجاور (انحراف ±1 كما تفعل التطبيقات).
bool totpIsValid(String base32Secret, String code, {DateTime? at}) {
  final moment = at ?? DateTime.now().toUtc();
  for (final shift in <int>[-1, 0, 1]) {
    final candidate = generateTotp(
      base32Secret,
      at: moment.add(Duration(seconds: 30 * shift)),
    );
    if (candidate == code.trim()) return true;
  }
  return false;
}

int _pow(int base, int exponent) {
  var result = 1;
  for (var i = 0; i < exponent; i++) {
    result *= base;
  }
  return result;
}

/// مفتاح Base32 عشوائي بطول [length] حرفاً (للخادم الوهمي).
String randomBase32(int length) {
  final random = DateTime.now().microsecondsSinceEpoch;
  final bytes = utf8.encode('$random-${DateTime.now().hashCode}');
  final buffer = StringBuffer();
  for (var i = 0; i < length; i++) {
    buffer.write(_alphabet[(bytes[i % bytes.length] + i) % 32]);
  }
  return buffer.toString();
}
