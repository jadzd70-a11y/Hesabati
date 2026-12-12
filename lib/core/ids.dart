import 'dart:math';

/// معرّفات المزامنة (UUID v4) — بلا أي حزمة خارجية.
///
/// تُستخدم كمعرّف ثابت للصف عبر الأجهزة: الصف نفسه على جهازين له نفس `uuid`،
/// بينما `id` المحلي يختلف. لا تُستخدم في أي حساب مالي.
String uuidV4({Random? random}) {
  final r = random ?? _secureRandom;
  final bytes = List<int>.generate(16, (_) => r.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40; // version 4
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // variant RFC 4122

  final out = StringBuffer();
  for (var i = 0; i < 16; i++) {
    out.write(bytes[i].toRadixString(16).padLeft(2, '0'));
    if (i == 3 || i == 5 || i == 7 || i == 9) {
      out.write('-');
    }
  }
  return out.toString();
}

final Random _secureRandom = Random.secure();

/// تحقق شكلي من UUID v4 (يُستخدم في الاختبارات والتحقق من النسخ المستوردة).
final RegExp uuidV4Pattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);
