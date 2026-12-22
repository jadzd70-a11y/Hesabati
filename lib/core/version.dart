/// مصدر واحد لرقم الإصدار المعروض في الواجهة.
///
/// يُحدَّث مع `pubspec.yaml` في كل إصدار رسمي.
library;

const String appVersionName = '1.2.0';
const int appVersionCode = 20;

/// الصيغة المعروضة: «1.2.0 (20)»
String get appVersionLabel => '$appVersionName ($appVersionCode)';
