import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/sync/identity.dart';

/// توكن اصطناعي: الرأس والتوقيع بلا معنى، الحمولة هي المقصودة.
String _jwt(Map<String, Object?> payload) {
  String seg(Object? json) => base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${seg(<String, Object?>{'alg': 'HS256'})}.${seg(payload)}.c2ln';
}

void main() {
  group('انتهاء صلاحية الجلسة', () {
    test('توكن صالح لم ينته بعد', () {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final jwt = _jwt(<String, Object?>{'exp': now + 3600});
      expect(CloudIdentity.isJwtExpired(jwt), isFalse);
    });

    test('توكن منتهٍ', () {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final jwt = _jwt(<String, Object?>{'exp': now - 10});
      expect(CloudIdentity.isJwtExpired(jwt), isTrue);
    });

    test('هامش 60 ثانية: توكن ينتهي بعد 30 ثانية يُعدّ منتهياً', () {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      final jwt = _jwt(<String, Object?>{'exp': now + 30});
      expect(CloudIdentity.isJwtExpired(jwt), isTrue,
          reason: 'نتجنب طلباً محكوماً عليه بالفشل');
    });

    test('فارغ أو تالف أو بلا exp ⇒ منتهٍ (فشل آمن)', () {
      expect(CloudIdentity.isJwtExpired(null), isTrue);
      expect(CloudIdentity.isJwtExpired(''), isTrue);
      expect(CloudIdentity.isJwtExpired('not-a-jwt'), isTrue);
      expect(CloudIdentity.isJwtExpired(_jwt(<String, Object?>{'sub': 'x'})), isTrue);
      expect(CloudIdentity.isJwtExpired('a.%%%.b'), isTrue);
    });

    test('الانقطاع: توكن صالح لا يحتاج تجديداً ⇒ لا شبكة مطلوبة', () {
      final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
      expect(CloudIdentity.isJwtExpired(_jwt(<String, Object?>{'exp': now + 3600})), isFalse);
    });
  });
}
