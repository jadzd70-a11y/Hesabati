import 'dart:typed_data';

import '../crypto/keyring.dart';

/// تسجيل/فتح الحساب بكلمة مرور — فوق نواة التشفير الموجودة في المشروع.
///
/// الفصل مقصود: كلمة المرور تُلفّ MK فقط، ولا تُستخدم أبداً كمفتاح بيانات،
/// ولا تُرسل إلى أي خادم. مفتاح الاسترجاع مستقل تماماً عن كلمة المرور.
class PasswordFlow {
  const PasswordFlow._();

  /// الحدّ الأدنى: 10 محارف مع حرف ورقم على الأقل.
  static String? validatePassword(String password) {
    if (password.length < 10) return 'كلمة المرور أقصر من 10 محارف';
    final hasLetter = password.contains(RegExp(r'[A-Za-z\u0600-\u06FF]'));
    final hasDigit = password.contains(RegExp(r'[0-9]'));
    if (!hasLetter || !hasDigit) return 'أضف حرفاً ورقماً على الأقل';
    return null;
  }

  /// ينشئ أغلفة MK لحساب جديد ويعيد مفتاح الاسترجاع كنص لعرضه مرة واحدة.
  static ({WrappedKeySet keys, Uint8List masterKey, String recoveryKeyText}) enroll({
    required String password,
    required String userId,
    Uint8List? masterKey,
  }) {
    final (recoveryKeyText, _) = Keyring.generateRecoveryKey();
    final created = Keyring.createAccountKeys(
      password: password,
      recoveryKeyText: recoveryKeyText,
      userId: userId,
      masterKey: masterKey,
    );
    return (keys: created.keys, masterKey: created.masterKey, recoveryKeyText: recoveryKeyText);
  }

  /// يفتح MK بكلمة المرور. يرمي `AeadFailure` عند خطأ أو تلاعب.
  static Uint8List open({
    required WrappedKeySet keys,
    required String password,
    required String userId,
  }) =>
      Keyring.openWithPassword(keys: keys, password: password, userId: userId);

  /// يفتح MK بمفتاح الاسترجاع (للطوارئ فقط).
  static Uint8List openWithRecovery({
    required WrappedKeySet keys,
    required String recoveryKeyText,
    required String userId,
  }) =>
      Keyring.openWithRecovery(keys: keys, recoveryKeyText: recoveryKeyText, userId: userId);

  /// تعيد MK إن كانت كلمة المرور صحيحة، وإلا null — بلا استثناءات للواجهة.
  static Uint8List? tryOpen({
    required WrappedKeySet keys,
    required String password,
    required String userId,
  }) {
    try {
      return open(keys: keys, password: password, userId: userId);
    } catch (_) {
      return null;
    }
  }
}
