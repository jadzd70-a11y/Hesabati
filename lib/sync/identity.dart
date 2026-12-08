/// هوية السحابة المشتقة من رقم الهاتف.
///
/// الفكرة: المستخدم لا يرى بريداً ولا يكتبه. رقم هاتفه يُحوَّل إلى «عنوان»
/// ثابت يمكن لأي جهاز إعادة حسابه، بينما **السرّ** الذي يفتح الحساب هو مفتاح
/// الاسترجاع (200 بت) مشتقاً بـPBKDF2 في نطاق مستقل.
///
/// قواعد صارمة:
///  * لا يُرسل الرقم نفسه إلى الخادم أبداً — فقط بصمة HMAC-SHA256 مختصرة.
///  * لا يُستخدم مفتاح الاسترجاع الخام ككلمة مرور؛ يُشتق منه اعتماد منفصل.
///  * لا يُستخدم نفس المفتاح لغرضين (نطاقات HKDF/PBKDF2 مختلفة).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../crypto/base32.dart';
import '../crypto/kdf.dart';
import '../crypto/keyring.dart';

class CloudIdentity {
  const CloudIdentity._();

  /// ملح التطبيق: يمنع أن تكون البصمة دالة عارية من الرقم في قواعد بيانات منشورة.
  /// لا يُعدّ سرّاً — الأمان يأتي من مفتاح الاسترجاع لا من إخفاء هذا.
  static const String appSalt = 'hesabati/identity/v1';

  /// نطاق مستقل تماماً عن نطاق تغليف المفتاح الرئيسي.
  static const String loginScope = 'hesabati/login/v1';

  /// نطاق تغليف المفتاح الرئيسي بالمفتاح (موجود في Keyring) — مذكور هنا للتوثيق.
  static const String masterKeyScope = 'hesabati/mk/recovery/v1';

  /// النطاق العام للحسابات التقنية. غير قابل للاستقبال (لا صناديق بريد).
  static const String loginDomain = 'hesabati.app';

  /// عدد الحروف المأخوذة من البصمة (26 حرفاً base32 ≈ 130 بت).
  static const int hashChars = 26;

  /// تكرارات PBKDF2 لاعتماد الخادم — أعلى من الافتراضي لأن الخادم يتلقى الخرج.
  static const int loginIterations = 600000;

  /// أرقام فقط: الأرقام المطلوبة للهاتف بلا رموز.
  static String phoneDigits(String raw) => raw.replaceAll(RegExp(r'[^0-9]'), '');

  /// بصمة ثابتة للرقم. نفس الرقم ⇒ نفس البصمة على أي جهاز.
  static String phoneHash(String rawPhone) {
    final digits = phoneDigits(rawPhone);
    if (digits.isEmpty) {
      throw ArgumentError('رقم الهاتف فارغ');
    }
    final mac = Hmac(sha256, utf8.encode(appSalt)).convert(utf8.encode(digits));
    final encoded = encodeBase32(mac.bytes).toLowerCase();
    return encoded.substring(0, hashChars);
  }

  /// «بريد» تقني مشتق من الرقم. يُستخدم كمعرّف دخول فقط، ولا يُرسل إليه شيء.
  static String loginEmail(String rawPhone) => 'p${phoneHash(rawPhone)}@$loginDomain';

  /// هل هذا بريد تقني أنشأه التطبيق (وليس بريد المستخدم)؟
  static bool isDerivedEmail(String email) =>
      email.startsWith('p') && email.endsWith('@$loginDomain');

  /// اعتماد الخادم المشتق من مفتاح الاسترجاع.
  ///
  /// - PBKDF2 في نطاق `hesabati/login/v1` ⇒ لا يصلح لفكّ `wrapped_by_recovery`.
  /// - الخرج Base64URL بلا حشو، 32 بايت (256 بت).
  /// - `iterations` قابل للتخفيض في الاختبارات فقط.
  static String loginPasswordFromRecovery(
    String recoveryKeyText, {
    int iterations = loginIterations,
  }) {
    final secret = Keyring.parseRecoveryKey(recoveryKeyText);
    if (secret == null) {
      throw ArgumentError('مفتاح الاسترجاع غير صالح');
    }
    final derived = pbkdf2HmacSha256(
      password: base64Url.encode(secret),
      salt: utf8.encode(loginScope),
      iterations: iterations,
      length: 32,
    );
    return base64Url.encode(derived).replaceAll('=', '');
  }

  /// اعتماد الخادم من بايتات السرّ مباشرة (للاستخدام الداخلي بعد التحقق).
  static String loginPasswordFromSecret(
    Uint8List secret, {
    int iterations = loginIterations,
  }) {
    if (secret.length != Keyring.recoverySecretLength) {
      throw ArgumentError('سرّ غير صالح');
    }
    final derived = pbkdf2HmacSha256(
      password: base64Url.encode(secret),
      salt: utf8.encode(loginScope),
      iterations: iterations,
      length: 32,
    );
    return base64Url.encode(derived).replaceAll('=', '');
  }
}
