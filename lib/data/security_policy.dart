/// سياسة الأمان المركزية لتطبيق حساباتي.
///
/// كل القيم هنا محلية بالكامل: لا اتصال بأي خدمة خارجية، ولا أسرار تُرسل عبر الشبكة،
/// ولا شيء منها يمسّ الدفاتر المالية أو معادلة الأرباح.
class SecurityPolicy {
  const SecurityPolicy._();

  /// الاسترجاع الذاتي للرمز (OTP / Supabase / أي مزوّد رسائل) معطّل نهائياً.
  /// إعادة تفعيله تتطلب قراراً مستقلاً + مزوّداً موثوقاً + إثبات ملكية مربوطاً بالحساب.
  static const bool pinRecoveryEnabled = false;

  /// أقل طول مقبول للرمز السري. لم نرفعه إلى 6 لأن ذلك يغيّر عقد التسجيل
  /// للحسابات القائمة ويحتاج قراراً منفصلاً.
  static const int minPinLength = 4;

  /// عدد المحاولات الفاشلة قبل أول قفل مؤقت.
  static const int failuresBeforeLock = 5;

  /// سلّم القفل التدريجي — آخر درجة ساعة واحدة فقط، ولا يوجد قفل دائم.
  static const List<Duration> lockLadder = <Duration>[
    Duration(seconds: 30),
    Duration(minutes: 2),
    Duration(minutes: 10),
    Duration(minutes: 30),
    Duration(minutes: 60),
  ];

  /// مدة القفل الموافقة لعدد محاولات فاشلة متراكم.
  static Duration lockDurationFor(int failures) {
    if (failures < failuresBeforeLock) return Duration.zero;
    // القفل يُطبَّق فقط عند مضاعفات عدد المحاولات (5، 10، 15...) حتى يتصاعد السلّم
    // بدل أن يعيد نفس القفل القصير عند كل محاولة فاشلة.
    if (failures % failuresBeforeLock != 0) return Duration.zero;
    final level = (failures ~/ failuresBeforeLock) - 1;
    if (level <= 0) return lockLadder.first;
    if (level >= lockLadder.length) return lockLadder.last;
    return lockLadder[level];
  }

  /// صلاحية كود إثبات الملكية قبل الاستعمال.
  static const Duration ownershipProofLifetime = Duration(hours: 24);
}
