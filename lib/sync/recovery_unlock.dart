/// مادة فتح حزمة المفاتيح أثناء الاسترجاع — بلا أي إنشاء مفتاح جديد.
///
/// الخيار الافتراضي هو غلاف هذا الجهاز. إذا فشل (جهاز أُعيد تثبيته، سرّ جهاز
/// تغيّر، أو صف غلاف مفقود) فالبديلان الوحيدان المشروعان هما ما يملكه المستخدم
/// فعلاً: الكود السري القديم، أو نص مفتاح الاسترجاع. كلاهما يفكّ **نفس**
/// المفتاح الرئيسي الموجود على الخادم؛ لا يُولَّد مفتاح ولا يُحذف صف.
library;

import 'account_service.dart';

/// نوع المادة المستخدمة للفتح.
enum RecoveryUnlockKind {
  /// غلاف الجهاز الحالي (الافتراضي، بلا إدخال من المستخدم).
  device,

  /// الكود السري القديم ⇒ يفكّ `wrapped_by_password`.
  oldPassword,

  /// نص مفتاح الاسترجاع ⇒ يفكّ `wrapped_by_recovery`.
  recoveryKey,
}

class RecoveryUnlock {
  final RecoveryUnlockKind kind;
  final String secret;

  const RecoveryUnlock.device()
      : kind = RecoveryUnlockKind.device,
        secret = '';

  const RecoveryUnlock.withOldPassword(String password)
      : kind = RecoveryUnlockKind.oldPassword,
        secret = password;

  const RecoveryUnlock.withRecoveryKey(String keyText)
      : kind = RecoveryUnlockKind.recoveryKey,
        secret = keyText;

  bool get needsSecret => kind != RecoveryUnlockKind.device;
}

/// رموز الفشل المميّزة — تظهر للمستخدم كرمز قصير كي نعرف السبب الحقيقي
/// بدل رسالة واحدة غامضة. لا تحتوي أي سرّ.
class RecoveryUnlockCode {
  static const String ok = 'OK';
  static const String deviceSecretAbsent = 'DEV1'; // لا سرّ جهاز في القاعدة المحلية
  static const String deviceBlobMissing = 'DEV2'; // لا صف غلاف لهذا الجهاز على الخادم
  static const String deviceUnwrapFailed = 'DEV3'; // الغلاف موجود لكن السرّ لا يطابقه
  static const String deviceNetwork = 'DEV4'; // تعذّر جلب الغلاف (شبكة/صلاحية)
  static const String oldCodeWrong = 'PWD1';
  static const String recoveryKeyInvalid = 'REC1'; // النص ليس مفتاح استرجاع صالحاً
  static const String recoveryKeyWrong = 'REC2'; // صالح الشكل لكنه لا يفكّ الحزمة
  static const String keyringMissing = 'KEY1';
}

/// يُرمى حين يتعذّر فتح المفتاح الرئيسي بأي مادة. الرسالة عربية وتقول صراحة
/// إن شيئاً لم يتغيّر، والرمز يميّز السبب.
class RecoveryUnlockException extends AccountException {
  final String code;

  const RecoveryUnlockException(this.code, String message) : super(message);
}
