/// مصدر واحد لرقم الإصدار المعروض في الواجهة.
///
/// يُحدَّث مع `pubspec.yaml` في كل إصدار رسمي.
library;

const String appVersionName = '1.2.2';
const int appVersionCode = 22;

/// الصيغة المعروضة: «1.2.2 (22)»
String get appVersionLabel => '$appVersionName ($appVersionCode)';
