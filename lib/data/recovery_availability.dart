/// بوابة واحدة تحدّد هل «الاسترجاع بمفتاح الاسترجاع» متاح للمستخدم.
///
/// القاعدة: لا يُعرض الاسترجاع كخيار إلا إذا كان مساره **منفّذاً وموصولاً
/// بالواجهة** و**مُثبتاً على الخادم الحقيقي**. الحالة الآن:
///  • `registerWithPhone` / `recoverWithPhone` ممرَّرتان على المشروع الحقيقي
///    في `test/live/supabase_live_test.dart` (الاختبار 9 و9b) — أخضر في سير
///    العمل «Supabase Live Verification».
///  • الشاشة موصولة: إنشاء حساب برقم الهاتف + شاشة «استرجاع الحساب».
/// ما لم يُثبت بعد: التجربة على هاتفين حقيقيين (انظر `docs/TEST_TWO_PHONES_AR.md`).
class RecoveryPath {
  const RecoveryPath._();

  /// يُضبط على `true` فقط بعد إثبات المسار على خادم حقيقي — وهو مُثبت.
  static const bool provenOnRealServer = true;

  static bool get isAvailable => provenOnRealServer;

  /// شرح الحالة للمستخدم — بلا وعود زائدة.
  static const String disabledReason =
      'الاسترجاع برقم الهاتف + مفتاح الاسترجاع متاح للحسابات المُنشأة برقم الهاتف. '
      'أما حساب البريد وكلمة المرور فلا استرجاع له بلا البريد نفسه: '
      'لا يوجد خادم بريد في هذه النسخة.';

  /// رسالة قصيرة تحت الزر.
  static String get buttonHint => disabledReason;
}
