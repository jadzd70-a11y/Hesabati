/// مصدر واحد لرقم الإصدار المعروض في الواجهة.
///
/// يُحدَّث مع `pubspec.yaml` في كل إصدار رسمي.
library;

const String appVersionName = '1.2.4';
const int appVersionCode = 24;

/// الصيغة المعروضة: «1.2.4 (24)»
String get appVersionLabel => '$appVersionName ($appVersionCode)';
