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

  /// بصمة ثابتة للرقم (للتشخيص فقط — **لا تُستخدم** كمعرّف دخول).
  static String phoneHash(String rawPhone) {
    final digits = phoneDigits(rawPhone);
    if (digits.isEmpty) {
      throw ArgumentError('رقم الهاتف فارغ');
    }
    final mac = Hmac(sha256, utf8.encode(appSalt)).convert(utf8.encode(digits));
    final encoded = encodeBase32(mac.bytes).toLowerCase();
    return encoded.substring(0, hashChars);
  }

  /// «بريد» تقني مشتق من **الرقم + مفتاح الاسترجاع**.
  ///
  /// لماذا مفتاح الاسترجاع داخل HMAC؟
  /// لأن الرقم وحده معلوم للجميع: لو كان المعرّف دالة من الرقم فقط لأمكن لأي
  /// حامل للتطبيق حساب معرّف أي رقم وسؤال Supabase «هل هو مسجّل؟» عبر signUp.
  /// بإدخال سرّ 200 بت في المفتاح، يصبح المعرّف **غير قابل للحساب** بلا مفتاح
  /// الاسترجاع ⇒ لا تعداد، ولا اعتماد على حدود المعدل.
  /// معرّف الدخول لحساب «هاتف + كلمة مرور» — مثل فيسبوك: الرقم هو الهوية.
  ///
  /// مشتق من الرقم وحده كي يتمكّن المستخدم من الدخول على أي هاتف بمجرّد
  /// إدخال رقمه وكلمة مروره، بلا مفتاح استرجاع.
  /// المقايضة المعلنة: هذا يجعل «هل لهذا الرقم حساب؟» قابلاً للتخمين، لذا
  /// تعتمد الحماية على كلمة المرور + تحديد المحاولات في الخادم. أما المفتاح
  /// الرئيسي (E2EE) فلا يُشتق من الرقم ولا يصل للخادم أبداً.
  static String phoneAccountEmail(String rawPhone) {
    final digits = phoneDigits(rawPhone);
    if (digits.isEmpty) {
      throw ArgumentError('رقم الهاتف فارغ');
    }
    return 'p$digits@$phoneLoginDomain';
  }

  /// نطاق الدخول لحسابات «رقم + كلمة مرور» (منفصل عن نطاق الحسابات القديمة).
  static const String phoneLoginDomain = 'phone.hesabati.app';

  static String loginEmail(String rawPhone, String recoveryKeyText) {
    final secret = Keyring.parseRecoveryKey(recoveryKeyText);
    if (secret == null) {
      throw ArgumentError('مفتاح الاسترجاع غير صالح');
    }
    final digits = phoneDigits(rawPhone);
    if (digits.isEmpty) {
      throw ArgumentError('رقم الهاتف فارغ');
    }
    final mac = Hmac(sha256, secret).convert(utf8.encode('$appSalt|$digits'));
    final encoded = encodeBase32(mac.bytes).toLowerCase();
    return 'p${encoded.substring(0, hashChars)}@$loginDomain';
  }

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

  /// هل انتهت صلاحية توكن JWT؟ (بلا تحقق توقيع — القرار النهائي للخادم)
  ///
  /// يُستخدم لتقرير التجديد **قبل** إرسال أي طلب يفشل بـ401.
  static bool isJwtExpired(String? jwt, {Duration skew = const Duration(seconds: 60)}) {
    if (jwt == null || jwt.isEmpty) return true;
    final parts = jwt.split('.');
    if (parts.length < 2) return true;
    try {
      final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      ) as Map<String, Object?>;
      final exp = (payload['exp'] as num?)?.toInt();
      if (exp == null) return true;
      final expiresAt = DateTime.fromMillisecondsSinceEpoch(exp * 1000, isUtc: true);
      return DateTime.now().toUtc().add(skew).isAfter(expiresAt);
    } catch (_) {
      return true;
    }
  }
}
