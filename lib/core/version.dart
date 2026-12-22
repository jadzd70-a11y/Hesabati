/// مصدر واحد لرقم الإصدار المعروض في الواجهة.
///
/// يُحدَّث مع `pubspec.yaml` في كل إصدار رسمي.
library;

const String appVersionName = '1.2.1';
const int appVersionCode = 21;

/// الصيغة المعروضة: «1.2.1 (21)»
String get appVersionLabel => '$appVersionName ($appVersionCode)';
