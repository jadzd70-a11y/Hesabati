/// مخطط العودة إلى التطبيق — مصدر واحد لكل الروابط.
///
/// كان المخطط مكتوباً حرفياً في عدة مواضع (`oauth_link`، `recovery_redirect`،
/// `email_register_screen`، والمانيفست)، وأي انحراف بينها يعني رابطاً يُنشئه
/// الخادم ولا يعرفه التطبيق فيصل المستخدم إلى صفحة ويب بدل التطبيق.
///
/// القاعدة الآن:
///   * الافتراضي = مخطط النسخة الرسمية `ma.hesabati.app`.
///   * بناء المعاينة يمرّر `--dart-define=AUTH_CALLBACK_SCHEME=ma.hesabati.preview`
///     ليبقى مطابقاً للمخطط الذي يعلنه `AndroidManifest.xml` في تلك القناة
///     (Gradle يضبط `manifestPlaceholders["authCallbackScheme"]` بنفس القاعدة).
///   * الروابط القديمة بمخطط المعاينة تبقى **مقبولة عند الاستقبال فقط** من أجل
///     النسخة المثبتة سابقاً على الهاتف؛ لا تُستخدم أبداً في الإرسال الجديد.
library;

/// المخطط الفعّال في هذا البناء.
const String kAuthCallbackScheme = String.fromEnvironment(
  'AUTH_CALLBACK_SCHEME',
  defaultValue: 'ma.hesabati.app',
);

/// مخطط المعاينة القديم — للتوافق في الاستقبال فقط.
const String kLegacyPreviewCallbackScheme = 'ma.hesabati.preview';

/// المضيف الثابت لكل روابط العودة.
const String kAuthCallbackHost = 'auth-callback';

/// العنوان الكامل الذي نرسله إلى Supabase في `redirect_to`.
const String kAuthCallbackUri = '$kAuthCallbackScheme://$kAuthCallbackHost';

/// هل المخطط أحد مخططي تطبيقنا (الرسمي أو المعاينة القديم)؟
bool isOurCallbackScheme(String scheme) =>
    scheme == kAuthCallbackScheme || scheme == kLegacyPreviewCallbackScheme;
