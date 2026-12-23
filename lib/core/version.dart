/// مصدر واحد لرقم الإصدار المعروض في الواجهة.
///
/// يُحدَّث مع `pubspec.yaml` في كل إصدار رسمي.
library;

const String appVersionName = '1.2.5';
const int appVersionCode = 25;

/// الصيغة المعروضة: «1.2.5 (25)»
String get appVersionLabel => '$appVersionName ($appVersionCode)';
