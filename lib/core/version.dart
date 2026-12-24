/// مصدر واحد لرقم الإصدار المعروض في الواجهة.
///
/// يُحدَّث مع `pubspec.yaml` في كل إصدار رسمي.
library;

const String appVersionName = '1.2.6';
const int appVersionCode = 26;

/// الصيغة المعروضة: «1.2.6 (26)»
String get appVersionLabel => '$appVersionName ($appVersionCode)';
