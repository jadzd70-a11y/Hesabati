/// مصدر واحد لرقم الإصدار المعروض في الواجهة.
///
/// يُحدَّث مع `pubspec.yaml` في كل إصدار رسمي.
library;

const String appVersionName = '1.2.3';
const int appVersionCode = 23;

/// الصيغة المعروضة: «1.2.3 (23)»
String get appVersionLabel => '$appVersionName ($appVersionCode)';
