import 'package:flutter/foundation.dart';
import 'version.dart';

enum AppLang { ar, fr }

/// لغة التطبيق — عربية أو فرنسية، تُبدَّل فوراً وتُحفظ في قاعدة الحسابات
class AppLanguage extends ValueNotifier<AppLang> {
  AppLanguage._() : super(AppLang.ar);
  static final AppLanguage instance = AppLanguage._();

  bool get isAr => value == AppLang.ar;
  String get code => isAr ? 'ar' : 'fr';

  void setLang(AppLang lang) {
    if (value != lang) value = lang;
  }

  void toggle() => value = isAr ? AppLang.fr : AppLang.ar;
}

bool get _ar => AppLanguage.instance.value == AppLang.ar;
String _s(String ar, String fr) => _ar ? ar : fr;

/// جدول النصوص — كل نص يظهر في الواجهة يمر من هنا (عربي/فرنسي)
class S {
  static String get appTagline => _s('إدارة أموالك بذكاء وأمان', 'Gérez votre argent intelligemment et en toute sécurité');

  // عام
  static String get save => _s('حفظ', 'Enregistrer');
  static String get cancel => _s('إلغاء', 'Annuler');
  static String get close => _s('إغلاق', 'Fermer');
  static String get add => _s('إضافة', 'Ajouter');
  static String get confirm => _s('تأكيد', 'Confirmer');
  static String get ok => _s('حسناً', 'OK');
  static String get back => _s('رجوع', 'Retour');
  static String get amount => _s('المبلغ (DH)', 'Montant (DH)');
  static String get amountShort => _s('المبلغ', 'Montant');
  static String get note => _s('ملاحظة (اختياري)', 'Note (facultative)');
  static String get today => _s('اليوم', 'Aujourd’hui');
  static String get errorGeneric => _s('حدث خطأ، حاول مجدداً', 'Une erreur est survenue, réessayez');
  static String get currency => 'DH';

  // التنقل السفلي
  static String get navShop => _s('المحل', 'Boutique');
  static String get navHome => _s('البيت', 'Maison');
  static String get navBank => _s('البنك', 'Banque');
  static String get navReports => _s('التقارير', 'Rapports');

  // تبويبات المالك (تظهر لحساب المالك فقط)
  static String get navPlates => _s('الترقيم', 'Plaques');
  static String get navGoods => _s('السلع', 'Stock');
  static String get ownerOnlyHint => _s(
        'هاتان الصفحتان خاصّتان بمالك التطبيق فقط',
        'Ces deux pages sont réservées au propriétaire de l’application',
      );

  // تسجيل الدخول / إنشاء حساب / استرجاع
  static String get loginTitle => _s('تسجيل الدخول', 'Connexion');
  static String get welcomeBack => _s('مرحباً بك في حساباتي', 'Bienvenue sur Hesabati');
  static String get phoneLabel => _s('رقم الهاتف', 'Numéro de téléphone');
  static String get phoneHint => _s('06 00 00 00 00', '06 00 00 00 00');
  static String get pinLabel => _s('الرمز السري', 'Code secret');
  static String get pinHint => _s('4 أرقام على الأقل', 'Au moins 4 chiffres');
  static String get login => _s('تسجيل الدخول', 'Se connecter');
  static String get forgotPin => _s('نسيت الرمز السري؟', 'Code oublié ?');
  static String get createAccount => _s('إنشاء حساب جديد', 'Créer un compte');
  static String get registerTitle => _s('إنشاء حساب جديد', 'Créer un compte');
  static String get registerSubtitle => _s('حسابك وبياناتك خاصة بك ولا يراها أي مستخدم آخر على هذا الهاتف', 'Votre compte et vos données vous sont strictement personnels sur ce téléphone');
  static String get nameLabel => _s('الاسم الكامل', 'Nom complet');
  static String get nameHint => _s('مثال: أحمد الإدريسي', 'Ex : Ahmed El Idrissi');
  static String get confirmPin => _s('تأكيد الرمز السري', 'Confirmer le code');
  static String get register => _s('إنشاء حسابي', 'Créer mon compte');
  static String get haveAccount => _s('لديك حساب؟ سجّل الدخول', 'Déjà un compte ? Connectez-vous');
  static String get nameRequired => _s('الرجاء إدخال الاسم', 'Veuillez saisir un nom');
  static String get pinMismatch => _s('تأكيد الرمز غير مطابق', 'La confirmation ne correspond pas');
  static String get pinTooShort => _s('الرمز السري يجب أن يكون 4 أرقام على الأقل', 'Le code doit comporter au moins 4 chiffres');
  static String get invalidPhone => _s('رقم الهاتف غير صالح (9 إلى 15 رقماً)', 'Numéro invalide (9 à 15 chiffres)');
  static String get phoneTaken => _s('هذا الرقم مسجل بالفعل', 'Ce numéro est déjà enregistré');
  static String get wrongPin => _s('رمز سري غير صحيح', 'Code secret incorrect');
  static String get accountNotFound => _s('لا يوجد حساب بهذا الرقم', 'Aucun compte avec ce numéro');

  /// رسالة المسار المحلي بعد إزالة التطبيق: تُرشد إلى الدخول السحابي بدل
  /// الإيحاء بأن الحساب غير موجود أصلاً.
  static String get accountNotFoundLocal => _s(
      'لا يوجد حساب محلي بهذا الرقم. إن كان حسابك في السحابة فاضغط «لدي حساب Hesabati — دخول برقم الهاتف».',
      "Aucun compte local avec ce numéro. Si votre compte est dans le cloud, appuyez sur « J'ai un compte Hesabati ».");
  static String get lockedOut => _s('محاولات كثيرة — انتظر قليلاً ثم أعد المحاولة (القفل مؤقت ويتصاعد تدريجياً)', 'Trop de tentatives — patientez puis réessayez (verrou temporaire et progressif)');
  static String get wrongPinRetry => _s('رمز غير صحيح، حاول مجدداً', 'Code incorrect, réessayez');

  static String get recoverTitle => _s('استرجاع الحساب عبر WhatsApp', 'Récupération via WhatsApp');
  static String get recoverHint => _s('أدخل رقم هاتفك وسنرسل لك رمز التحقق عبر WhatsApp', 'Saisissez votre numéro pour recevoir le code par WhatsApp');
  static String get sendOtp => _s('إرسال رمز التحقق عبر WhatsApp', 'Envoyer le code par WhatsApp');
  static String get otpSent => _s('تم إرسال الرمز عبر WhatsApp', 'Code envoyé via WhatsApp');
  static String get otpCode => _s('رمز التحقق (6 أرقام)', 'Code de vérification (6 chiffres)');
  static String get newPin => _s('الرمز السري الجديد', 'Nouveau code secret');
  static String get resetPin => _s('تعيين الرمز الجديد', 'Définir le nouveau code');
  static String get resendOtp => _s('إعادة إرسال الرمز', 'Renvoyer le code');
  static String get otpNotConfiguredTitle => _s('خدمة WhatsApp OTP غير مفعّلة بعد', 'Service OTP WhatsApp non activé');
  static String get otpNotConfiguredBody => _s('لن يتم عرض «تم إرسال الرمز» ما دامت الخدمة غير معدة. لتفعيلها تحتاج: مشروع Supabase مع تفعيل مزوّد الهاتف (Phone) برقم WhatsApp (مثلاً عبر Twilio)، ثم إدخال الرابط والمفتاح العام في الإعدادات أو عند بناة التطبيق.', '« Code envoyé » ne s’affiche pas tant que le service n’est pas configuré. Pour l’activer : un projet Supabase avec le provider Téléphone activé via un expéditeur WhatsApp (ex. Twilio), puis saisissez l’URL et la clé publique dans les réglages.');
  static String get otpSendFailed => _s('تعذر إرسال الرمز — تحقق من إعداد الخدمة', 'Échec de l’envoi — vérifiez la configuration');
  static String get otpVerifyFailed => _s('رمز غير صحيح أو منتهي الصلاحية', 'Code incorrect ou expiré');
  static String get otpResetOk => _s('تم تعيين الرمز الجديد — سجّل الدخول الآن', 'Nouveau code défini — connectez-vous');

  // لوحة القيادة
  static String get dashboardTitle => _s('ملخص أموالك', 'Vue d’ensemble');
  static String get greeting => _s('مرحباً', 'Bonjour');
  static String get balanceShop => _s('المحل', 'Boutique');
  static String get balanceHome => _s('البيت', 'Maison');
  static String get balanceBank => _s('البنك', 'Banque');
  static String get balanceSavings => _s('المدخرات', 'Épargne');
  static String get balanceTpe => _s('TPE المنتظر', 'TPE en attente');
  static String get todaySummary => _s('ملخص اليوم', 'Résumé du jour');
  static String get todayIncome => _s('مداخيل اليوم', 'Revenus du jour');
  static String get todayExpenses => _s('مصاريف اليوم', 'Dépenses du jour');
  static String get todayNet => _s('دخل اليوم', 'Recettes du jour');
  static String get latestOperations => _s('آخر العمليات', 'Dernières opérations');
  static String get noOperations => _s('لا توجد عمليات بعد — ابدأ بالدفتر اليومي للمحل', 'Aucune opération — commencez par le journal de la boutique');
  static String get backupAction => _s('نسخ احتياطي', 'Sauvegarde');
  static String get settingsAction => _s('الإعدادات', 'Réglages');
  static String get totalsBox => _s('إجمالي أرصدتك', 'Total de vos soldes');

  // المحل
  static String get shopTitle => _s('المحل — الدفتر اليومي', 'Boutique — Journal du jour');
  static String get lacisToday => _s('مجموع لاكيس اليوم', 'Total des caisses du jour');
  static String get worker => _s('العامل — أجرة أسبوعية', 'Ouvrier — salaire hebdo');
  static String get shopExpenses => _s('المصروفات', 'Dépenses');
  static String get shopGoods => _s('السلع (بضائع)', 'Marchandises');
  static String get dailyProfit => _s('الربح اليومي (إدخال يدوي)', 'Bénéfice du jour (manuel)');
  static String get dailyProfitNote => _s('يُحوَّل تلقائياً إلى صندوق البيت ولا يُحتسب مرتين', 'Viré automatiquement à la Maison — jamais compté deux fois');
  static String get prevLacis => _s('مجموع لاكيس البارحة', 'Caisses d’hier');
  static String get prevLacisFootnote => _s('آخر يوم عمل مسجَّل', 'Dernier jour enregistré');
  static String get closedDayTitle => _s('يوم عطلة — لا حركة مالية', 'Jour fermé — aucune activité');
  static String get closedDayHelp => _s(
      'لا يُنشأ سجل مالي لهذا اليوم ولا يُحسب كرصيد 0.00. «لاكيس البارح» هو لاكيس آخر يوم عمل مسجَّل، والأيام السابقة لا تتغيّر.',
      'Aucun enregistrement créé pour ce jour et aucun solde 0,00. « Caisses d’hier » reste la caisse du dernier jour enregistré ; les journées passées ne changent pas.');
  static String get netProfit => _s('الربح الصافي (تلقائي)', 'Bénéfice net (auto)');
  static String get saveDay => _s('حفظ اليوم', 'Enregistrer la journée');
  static String get daySaved => _s('تم حفظ يوم المحل ✓', 'Journée de la boutique enregistrée ✓');
  static String get addNoteHint => _s('ملاحظة', 'Note');
  static String get emptyList => _s('لا شيء بعد', 'Rien pour l’instant');
  static String get expensesTotal => _s('مجموع المصروفات', 'Total dépenses');
  static String get goodsTotal => _s('مجموع السلع', 'Total marchandises');

  // البيت
  static String get homeTitle => _s('البيت — صندوق البيت', 'Maison — Caisse');
  static String get homeBalance => _s('رصيد صندوق البيت', 'Solde de la caisse');
  static String get fromShop => _s('القادم من المحل (تلقائي)', 'Venu de la boutique (auto)');
  static String get otherIncome => _s('مداخيل أخرى', 'Autres revenus');
  static String get homeExpenses => _s('مصاريف البيت', 'Dépenses de la maison');
  static String get homePurchases => _s('مشتريات البيت', 'Achats de la maison');
  static String get depositToBank => _s('إيداع في البنك', 'Déposer à la banque');
  static String get withdrawFromBank => _s('سحب من البنك', 'Retirer de la banque');
  static String get remainingToday => _s('المتبقي لليوم', 'Reste du jour');
  static String get prevBalance => _s('الرصيد الافتتاحي لليوم', 'Solde d’ouverture du jour');
  static String get savingsTitle => _s('المدخرات', 'Épargne');
  static String get savingsBalance => _s('رصيد المدخرات', 'Solde épargne');
  static String get savingsDeposit => _s('إيداع في المدخرات', 'Déposer dans l’épargne');
  static String get savingsWithdraw => _s('سحب من المدخرات', 'Retirer de l’épargne');
  static String get savingsNote => _s('تحويل داخلي بين الصندوق والمدخرات — لا يُحتسب دخلاً ولا مصروفاً', 'Virement interne caisse ↔ épargne — jamais compté comme revenu ou dépense');
  static String get savingsInsufficient => _s('رصيد المدخرات غير كافٍ', 'Solde épargne insuffisant');
  static String get homeInsufficient => _s('رصيد الصندوق غير كافٍ لهذا المبلغ', 'Solde de la caisse insuffisant');
  static String get depositOk => _s('تم الإيداع ✓', 'Dépôt effectué ✓');
  static String get withdrawOk => _s('تم السحب ✓', 'Retrait effectué ✓');
  static String get depositFailed => _s('رصيد الصندوق غير كافٍ', 'Solde de la caisse insuffisant');
  static String get withdrawFailed => _s('رصيد البنك غير كافٍ', 'Solde bancaire insuffisant');

  // البنك
  static String get bankTitle => _s('البنك', 'Banque');
  static String get bankBalance => _s('رصيد الحساب البنكي', 'Solde bancaire');
  static String get depositFromHome => _s('إيداع أموال من البيت', 'Déposer depuis la maison');
  static String get withdrawToHome => _s('سحب أموال إلى البيت', 'Retirer vers la maison');
  static String get tpeTitle => _s('المبالغ المنتظرة (TPE / محفظة)', 'Montants en attente (TPE)');
  static String get tpeBalance => _s('المنتظر حالياً', 'En attente actuellement');
  static String get tpeAdd => _s('إضافة مبلغ منتظر', 'Ajouter un montant en attente');
  static String get tpeSettle => _s('تسوية إلى البنك', 'Virer vers la banque');
  static String get tpeNote => _s('لا تُحتسب في الصندوق ولا في البنك حتى تتم التسوية', 'Compté ni dans la caisse ni à la banque avant le virement');
  static String get tpeInsufficient => _s('المبلغ أكبر من المنتظر', 'Montant supérieur à l’attente');
  static String get bankDepositNote => _s('تحويل داخلي من الصندوق إلى البنك', 'Virement interne caisse → banque');
  static String get bankWithdrawNote => _s('تحويل داخلي من البنك إلى الصندوق', 'Virement interne banque → caisse');

  // التقارير
  static String get reportsTitle => _s('التقارير', 'Rapports');
  static String get periodDay => _s('اليوم', 'Jour');
  static String get periodWeek => _s('الأسبوع', 'Semaine');
  static String get periodMonth => _s('الشهر', 'Mois');
  static String get periodYear => _s('السنة', 'Année');
  static String get shopReport => _s('المحل', 'Boutique');
  static String get homeReport => _s('البيت', 'Maison');
  static String get bankReport => _s('البنك', 'Banque');
  static String get savingsReport => _s('المدخرات', 'Épargne');
  static String get lacisTotal => _s('مجموع لاكيس', 'Total des caisses');
  static String get dailyProfitTotal => _s('مجموع الكاش المحوَّل للبيت', 'Total caisse transférée');
  static String get netTotal => _s('الربح الصافي', 'Bénéfice net');
  static String get workerTotal => _s('مجموع أجور العامل', 'Total salaires');
  static String get shopExpensesTotal => _s('مصروفات المحل', 'Dépenses boutique');
  static String get goodsTotalLabel => _s('السلع', 'Marchandises');
  static String get daysCount => _s('عدد الأيام المحفوظة', 'Jours enregistrés');
  static String get otherIncomeTotal => _s('المداخيل الأخرى', 'Autres revenus');
  static String get fromShopTotal => _s('القادم من المحل', 'Venu de la boutique');
  static String get homeExpensesTotal => _s('مصاريف البيت', 'Dépenses maison');
  static String get homePurchasesTotal => _s('مشتريات البيت', 'Achats maison');
  static String get bankDepositsTotal => _s('الإيداعات', 'Dépôts');
  static String get bankWithdrawalsTotal => _s('السحوبات', 'Retraits');
  static String get settlementsTotal => _s('تسويات TPE', 'Règlements TPE');
  static String get pendingNow => _s('المنتظر الآن', 'En attente (actuel)');
  static String get pendingAdded => _s('مُضاف إلى المنتظر', 'Ajoutés en attente');
  static String get savingsInPeriod => _s('إيداعات المدخرات', 'Versements épargne');
  static String get savingsOutPeriod => _s('سحوبات المدخرات', 'Retraits épargne');
  static String get savingsBalanceNow => _s('رصيد المدخرات الآن', 'Épargne actuelle');
  static String get noDataPeriod => _s('لا توجد بيانات في هذه الفترة', 'Aucune donnée sur cette période');

  // الإعدادات
  static String get settingsTitle => _s('الإعدادات', 'Réglages');
  static String get profileSection => _s('الحساب', 'Compte');
  static String get languageSection => _s('اللغة', 'Langue');
  static String get arabic => _s('العربية', 'Arabe');
  static String get french => _s('الفرنسية', 'Français');
  static String get languageNote => _s('تُبدَّل واجهة التطبيق بالكامل فوراً (RTL / LTR)', 'Toute l’interface bascule instantanément (RTL / LTR)');
  static String get appearanceSection => _s('المظهر', 'Apparence');
  static String get themeLight => _s('فاتح', 'Clair');
  static String get themeDark => _s('داكن', 'Sombre');
  static String get themeSystem => _s('النظام', 'Système');
  static String get themeNote => _s('اختر مظهر التطبيق — يُحفظ اختيارك على هذا الهاتف', 'Choisissez l’apparence — votre choix est enregistré sur ce téléphone');
  static String get securitySection => _s('الحماية', 'Sécurité');
  static String get changePin => _s('تغيير الرمز السري', 'Changer le code');
  static String get oldPin => _s('الرمز الحالي', 'Code actuel');
  static String get newPinLabel => _s('الرمز الجديد', 'Nouveau code');
  static String get pinChanged => _s('تم تغيير الرمز ✓', 'Code modifié ✓');
  static String get pinChangeFailed => _s('الرمز الحالي غير صحيح', 'Code actuel incorrect');
  static String get backupSection => _s('النسخ الاحتياطي والاسترجاع', 'Sauvegarde et restauration');
  static String get exportDb => _s('تصدير قاعدة SQLite كاملة', 'Exporter la base SQLite complète');
  static String get exportJson => _s('تصدير نسخة JSON', 'Exporter une copie JSON');
  static String get restoreFromFile => _s('استرجاع من نسخة احتياطية', 'Restaurer depuis une sauvegarde');
  static String get restoreNote => _s('يتم إنشاء نسخة أمان تلقائياً قبل أي استرجاع — بياناتك القديمة لا تُمسّ', 'Une copie de sécurité est créée avant toute restauration');
  static String get restoreDone => _s('تم الاسترجاع ✓ (نسخة الأمان: موجودة)', 'Restauration effectuée ✓');
  static String get backupShared => _s('تم تجهيز النسخة لمشاركتها', 'Sauvegarde prête à être partagée');
  static String get otpSection => _s('استرجاع الحساب عبر WhatsApp (OTP)', 'Récupération via WhatsApp (OTP)');
  static String get otpEnabled => _s('الخدمة مفعّلة وتعمل', 'Service activé et fonctionnel');
  static String get otpDisabled => _s('الخدمة غير مفعّلة', 'Service non activé');
  static String get otpSetupBody => _s('أدخل رابط مشروع Supabase والمفتاح العام (anon key). ملاحظة: يجب تفعيل مزوّد الهاتف برقم WhatsApp في لوحة Supabase (Auth ← Phone، عبر Twilio مثلاً) — بدون ذلك لن ترسل أي رسالة ولن يُعرض «تم إرسال الرمز».', 'Saisissez l’URL du projet Supabase et la clé publique (anon key). Le provider Téléphone WhatsApp doit aussi être activé côté Supabase (Auth ← Phone, via Twilio par ex.) — sinon aucun message ne partira.');
  static String get supabaseUrl => _s('رابط Supabase', 'URL Supabase');
  static String get anonKey => _s('المفتاح العام (anon key)', 'Clé publique (anon key)');
  static String get saveOtpSetup => _s('حفظ وإعداد الخدمة', 'Enregistrer la configuration');
  static String get testOtpSend => _s('إرسال رمز اختبار إلى رقمي', 'Envoyer un code de test à mon numéro');
  static String get otpSetupSaved => _s('تم حفظ إعداد الخدمة', 'Configuration enregistrée');
  // ---------- الأقسام التسعة في الإعدادات ----------
  static String get secAccountGmail => _s('الحساب وGmail', 'Compte et Gmail');
  static String get secSecurityPin => _s('الأمان وتغيير PIN', 'Sécurité et code PIN');
  static String get secBackupRestore => _s('النسخ الاحتياطي والاستعادة', 'Sauvegarde et restauration');
  static String get secSync => _s('المزامنة', 'Synchronisation');
  static String get secAdvanced => _s('إعدادات متقدمة', 'Paramètres avancés');
  static String get backupNowAction => _s('إنشاء نسخة احتياطية', 'Créer une sauvegarde');
  static String get restoreNowAction => _s('استعادة من ملف', 'Restaurer depuis un fichier');
  static String get syncNowAction => _s('مزامنة الآن', 'Synchroniser maintenant');
  static String get syncLinkedLabel => _s('مرتبط بحساب Gmail', 'Lié à un compte Gmail');
  static String get syncUnlinkedLabel => _s('غير مرتبط بحساب سحابي', 'Non lié à un compte cloud');
  static String get syncPendingLabel => _s('عمليات بانتظار الرفع', 'Opérations en attente');
  static String get syncLastLabel => _s('آخر مزامنة', 'Dernière synchronisation');
  static String get syncNeverLabel => _s('لم تحدث بعد', 'Pas encore');
  static String get advancedUnlocked => _s('تم فتح الإعدادات المتقدمة', 'Paramètres avancés déverrouillés');
  static String get advancedHint => _s('اضغط رقم الإصدار سبع مرات لفتحها', 'Touchez la version 7 fois pour les afficher');

  static String get aboutSection => _s('عن التطبيق', 'À propos');
  static String get appVersion => _s('الإصدار $appVersionLabel', 'Version $appVersionLabel');
  static String get dataLocalNote => _s('بياناتك تُخزَّن محلياً على هاتفك ولا تُشارك مع أي جهة. كل حساب على هذا الهاتف معزول تماماً عن بقية الحسابات.', 'Vos données sont stockées localement et par compte (isolation totale).');
  static String get logout => _s('تسجيل الخروج', 'Se déconnecter');
  static String get logoutConfirm => _s('هل تريد تسجيل الخروج من هذا الحساب؟', 'Se déconnecter de ce compte ?');

  // أنواع العمليات (آخر العمليات)
  static String get opShopProfit => _s('كاش اليوم ← البيت', 'Caisse du jour → Maison');
  static String get opBankDeposit => _s('إيداع في البنك', 'Dépôt en banque');
  static String get opBankWithdrawal => _s('سحب من البنك', 'Retrait bancaire');
  static String get opBankToGoods => _s('سحب بنكي ← سلع', 'Retrait banque → Marchandises');
  static String get opBankToExpenses => _s('سحب بنكي ← مصروفات', 'Retrait banque → Dépenses');
  static String get opPendingSettle => _s('تسوية TPE ← البنك', 'Règlement TPE → Banque');
  static String get opHomeToSavings => _s('إيداع في المدخرات', 'Versement épargne');
  static String get opSavingsToHome => _s('سحب من المدخرات', 'Retrait épargne');
  static String get opHomeExpense => _s('مصروف بيت', 'Dépense maison');
  static String get opHomePurchase => _s('مشتريات بيت', 'Achat maison');
  static String get opHomeGoods => _s('سلع البيت', 'Marchandises maison');
  static String get opHomeIncome => _s('دخل إضافي', 'Revenu annexe');
  static String get opShopExpense => _s('مصروف محل', 'Dépense boutique');
  static String get opShopGoods => _s('سلع محل', 'Marchandises boutique');
  static String get opPendingIn => _s('مبلغ منتظر (TPE)', 'Montant en attente (TPE)');

  // --- الهوية الموحدة والصفحات المطوّرة ---
  static String get edit => _s('تعديل', 'Modifier');
  static String get delete => _s('حذف', 'Supprimer');
  static String get editOperation => _s('تعديل العملية', 'Modifier l’opération');
  static String get addOperation => _s('إضافة عملية', 'Ajouter une opération');
  static String get deleteConfirm => _s('هل تريد حذف هذه العملية؟ سيتم تحديث الرصيد تلقائياً.', 'Supprimer cette opération ? Le solde sera mis à jour.');
  static String get dateField => _s('التاريخ', 'Date');

  // المحل (التصميم الموحد)
  static String get shopHeaderSubtitle => _s('إدارة مالية بسيطة وفعالة', 'Gestion financière simple et efficace');
  static String get cashTodayCard => _s('مجموع كاش اليوم', 'Caisse du jour');
  static String get cashYesterdayCard => _s('مجموع كاش البارحة', 'Caisse d’hier');
  static String get workerWeeklyCard => _s('أجرة العامل الأسبوعية', 'Salaire hebdo ouvrier');
  static String get shopExpensesCard => _s('مصاريف المحل', 'Dépenses boutique');
  static String get goodsPurchasesCard => _s('مشتريات السلع', 'Achats marchandises');
  static String get netProfitCard => _s('دخل اليوم (مبيعات)', 'Recettes du jour');
  static String get shopOpsLogTitle => _s('سجل عمليات المحل لليوم', 'Journal du jour — Boutique');
  static String get noShopOpsToday => _s('لا توجد عمليات مضافة لهذا اليوم بعد', 'Aucune opération enregistrée pour ce jour');
  static String get tapToEditHint => _s('اضغط للتعديل أو الإضافة', 'Appuyez pour modifier ou ajouter');

  // البيت والتحويل بين المحل والبيت
  static String get homeHeaderSubtitle => _s('ميزانية البيت العائلية', 'Budget familial de la maison');
  static String get transferFromShopCard => _s('تحويل من المحل (تلقائي)', 'Virement boutique (auto)');
  static String get transferShopHomeTitle => _s('التحويل بين المحل والبيت', 'Virement Boutique et Maison');
  static String get transferSourceLabel => _s('المصدر', 'Source');

  /// قاعدة التحويل الداخلي: المبلغ = «كاش اليوم»، تلقائي، غير قابل للتعديل اليدوي.
  static String get transferAutoAmountLabel =>
      _s('مبلغ التحويل (تلقائي)', 'Montant du virement (auto)');
  static String get transferAutoAmountExplain => _s(
        'مبلغ التحويل يساوي «مجموع كاش اليوم» دائماً ويُسجَّل تلقائياً. لا يُخصم من لاكيس الصندوق لأن لاكيس يمثّل المتبقي بعد الإخراج، ولا يمكن تعديل مبلغ التحويل يدوياً.',
        'Le virement égale la caisse du jour, s’enregistre automatiquement et n’est pas déduit de la caisse (solde déjà net).',
      );
  static String get transferNoCashToday => _s(
        'لا يوجد كاش محفوظ لهذا اليوم بعد — سجّل «مجموع كاش اليوم» في شاشة المحل فيُسجَّل التحويل بنفس المبلغ.',
        'Aucune caisse enregistrée pour ce jour — saisissez la caisse du jour dans la boutique.',
      );
  static String get cashTodayHelper => _s(
        'يُضاف هذا المبلغ لصندوق البيت تلقائياً كتحويل داخلي، ولا يُخصم من لاكيس الصندوق — أدخل لاكيس بعد إخراج الكاش.',
        'Ce montant est ajouté automatiquement à la maison (virement interne) et n’est pas déduit de la caisse.',
      );

  /// النموذج B: لاكيس = المال المتبقي في الصندوق بعد إخراج الكاش (لا يُخصم منه شيء).
  static String get lacisTodayHelper => _s(
        'أدخل المال المتبقي فعلياً في الصندوق بعد إخراج كاش اليوم — لا يُخصم منه أي مبلغ.',
        'Saisissez l’argent réellement restant après avoir retiré la caisse du jour — aucune déduction.',
      );
  static String get transferDestLabel => _s('الوجهة', 'Destination');
  static String get confirmOperation => _s('تأكيد العملية', 'Confirmer l’opération');
  static String get homeSavingsBannerTitle => _s('مدخرات البيت', 'Épargne de la maison');
  static String get savingsNoBankHint => _s('(لا تدخل في البنك)', '(Hors compte bancaire)');
  static String get homeGoodsCard => _s('السلع', 'Marchandises');
  static String get homeOpsLogTitle => _s('سجل عمليات البيت لليوم', 'Journal du jour — Maison');
  static String get noHomeOpsToday => _s('لا توجد عمليات مسجلة في البيت لهذا اليوم', 'Aucune opération maison pour ce jour');
  static String get fromBankBadge => _s('من البنك', 'Via banque');
  static String get fromHomeBoxBadge => _s('من الصندوق', 'Via caisse');

  // البنك
  static String get bankHeaderSubtitle => _s('حسابك البنكي بأمان', 'Votre compte bancaire en sécurité');
  static String get bankBalanceHero => _s('رصيد البنك', 'Solde bancaire');
  static String get bankDepositBtn => _s('إيداع في البنك', 'Déposer en banque');
  static String get bankWithdrawBtn => _s('سحب من البنك', 'Retirer de la banque');
  static String get bankLatestOps => _s('آخر العمليات البنكية', 'Dernières opérations bancaires');
  static String get noBankOpsYet => _s('لا توجد عمليات بنكية مسجلة بعد', 'Aucune opération bancaire enregistrée');
  static String get chooseWithdrawDest => _s('اختر وجهة السحب (ربط تلقائي دون تكرار)', 'Choisissez la destination (liaison auto sans doublon)');
  static String get destHomeBox => _s('صندوق البيت', 'Caisse maison');
  static String get destGoods => _s('سلع', 'Marchandises');
  static String get destExpenses => _s('مصروفات', 'Dépenses');
  static String get bankOpInFromHome => _s('إيداع من البيت', 'Dépôt depuis la maison');
  static String get bankOpOutToHome => _s('سحب إلى البيت', 'Retrait vers la maison');
  static String get bankOpOutToGoods => _s('سحب — سلع', 'Retrait — marchandises');
  static String get bankOpOutToExpenses => _s('سحب — مصروفات', 'Retrait — dépenses');

  // الأرصدة الافتتاحية
  static String get openingBalancesTitle => _s('الأرصدة الافتتاحية', 'Soldes d’ouverture');
  static String get openingBalancesNotice => _s('تُسجل هذه الأرصدة مرة واحدة\nويمكنك تعديلها لاحقاً', 'Ces soldes sont enregistrés une seule fois\net restent modifiables ultérieurement');
  static String get openingShopLabel => _s('الرصيد الافتتاحي للمحل', 'Solde d’ouverture boutique');
  static String get openingHomeLabel => _s('الرصيد الافتتاحي للبيت', 'Solde d’ouverture maison');
  static String get openingBankLabel => _s('الرصيد الافتتاحي للبنك', 'Solde d’ouverture banque');
  static String get openingSavingsLabel => _s('الرصيد الافتتاحي للمدخرات', 'Solde d’ouverture épargne');
  static String get openingStartDateLabel => _s('تاريخ بداية الحسابات', 'Date de début des comptes');
  static String get saveEditsBtn => _s('حفظ التعديلات', 'Enregistrer les modifications');

  // التقارير
  static String get shopSummaryHeader => _s('ملخص المحل', 'Résumé de la boutique');
  static String get homeSummaryHeader => _s('ملخص البيت', 'Résumé de la maison');
  static String get bankSummaryHeader => _s('ملخص البنك', 'Résumé de la banque');
  static String get totalIncomesRow => _s('مجموع المداخيل', 'Total des revenus');
  static String get totalExpensesRow => _s('مجموع المصاريف', 'Total des dépenses');
  static String get currentBalancesHeader => _s('الأرصدة الحالية', 'Soldes actuels');
  static String get shopBalanceNowLabel => _s('رصيد المحل', 'Solde boutique');
  static String get homeBalanceNowLabel => _s('رصيد البيت', 'Solde maison');
  static String get bankBalanceNowLabel => _s('رصيد البنك', 'Solde banque');
  static String get dailyReportBtn => _s('تقرير يومي', 'Rapport quotidien');
  static String get monthlyReportBtn => _s('تقرير شهري', 'Rapport mensuel');

  // الإعدادات ورسالة النجاح
  static String get appSettingsHeader => _s('إعدادات التطبيق', 'Paramètres de l’application');
  static String get editPinItem => _s('تعديل PIN', 'Modifier le code PIN');
  static String get otpSecurityItem => _s('استرجاع الحساب (WhatsApp OTP)', 'Récupération (WhatsApp OTP)');
  static String get backupDataItem => _s('نسخ احتياطي للبيانات', 'Sauvegarder les données');
  static String get restoreDataItem => _s('استعادة البيانات', 'Restaurer les données');
  static String get langThemeItem => _s('اللغة والمظهر', 'Langue et apparence');
  static String get aboutAppItem => _s('حول التطبيق', 'À propos de l’application');
  static String get helpSupportItem => _s('مساعدة ودعم', 'Aide et support');
  static String get successModalTitle => _s('تمت العملية بنجاح!', 'Opération réussie !');
  static String get successModalSubtitle => _s('تم تحديث الحسابات تلقائياً', 'Les comptes ont été mis à jour automatiquement');
  static String get okAgreeBtn => _s('موافق', 'D’accord');
  static String get brandEasySubtitle => _s('إدارة مالية أسهل', 'Gestion financière simplifiée');

  // التقارير الشاملة الجديدة
  static String get comprehensiveTab => _s('الشامل', 'Global');
  static String get comprehensiveReportTitle => _s('التقارير المالية الشاملة', 'Rapports financiers complets');
  static String get comprehensiveSubtitle => _s('ملخص مالي شامل لجميع الحسابات في مكان واحد', 'Vue financière complète de tous les comptes');
  static String get periodCustom => _s('مخصصة', 'Personnalisée');
  static String get chooseCustomPeriod => _s('اختر الفترة من تاريخ إلى تاريخ', 'Choisir la période du — au');
  static String get fromDateLabel => _s('من تاريخ', 'Du');
  static String get toDateLabel => _s('إلى تاريخ', 'Au');
  static String get generalFinancialSummary => _s('الملخص المالي العام', 'Résumé financier général');
  static String get totalWealthAndBalances => _s('مجموع الأموال والأرصدة الحالية', 'Total des fonds et soldes actuels');
  static String get totalWealthExplain => _s('الرصيد الفعلي الحالي في المحل + البيت + البنك + المدخرات دون تكرار التحويلات', 'Solde actuel réel (Boutique + Maison + Banque + Épargne) sans doublon');
  static String get totalIncomesExplain => _s('عائدات المحل + مداخيل البيت الخارجية (لا تشمل التحويلات الداخلية)', 'Revenus boutique + revenus externes maison (hors virements internes)');
  static String get totalExpensesExplain => _s('مصاريف وسلع وأجور المحل + مصاريف ومشتريات البيت الفعلية', 'Charges boutique + dépenses et achats réels de la maison');
  static String get netProfitExplain => _s('مجموع المداخيل الفعلية ناقص مجموع المصاريف الفعلية للفترة', 'Total des revenus réels moins total des dépenses réelles');
  static String get accountsBreakdownTitle => _s('تفاصيل الأموال حسب الحساب', 'Détail des fonds par compte');
  static String get colAccount => _s('الحساب', 'Compte');
  static String get colInfo => _s('المعلومات', 'Détails');
  static String get colCurrentBalance => _s('الرصيد الحالي', 'Solde actuel');
  static String get grandTotalLabel => _s('المجموع العام', 'Total général');
  static String get sumOfBalancesInfo => _s('مجموع الأرصدة بدون تكرار التحويلات', 'Somme des soldes sans doublon');
  static String get currentBalanceInfo => _s('الرصيد الحالي', 'Solde actuel');
  static String get tapForAccountDetails => _s('اضغط على أي حساب لعرض تقريره التفصيلي', 'Appuyez sur un compte pour voir son détail');
  static String get chartSectionTitle => _s('الرسم البياني المالي (المداخيل مقابل المصاريف)', 'Graphique financier (Revenus vs Dépenses)');
  static String get chartIncomesLegend => _s('المداخيل', 'Revenus');
  static String get chartExpensesLegend => _s('المصاريف', 'Dépenses');
  static String get chartNetLegend => _s('النتيجة الصافية', 'Résultat net');
  static String get fullOpsLogTitle => _s('سجل العمليات الكامل', 'Journal complet des opérations');
  static String get filterAll => _s('الكل', 'Tout');
  static String get filterTransfers => _s('التحويلات', 'Virements');
  static String get searchOpsHint => _s('بحث في الوصف أو القسم أو النوع...', 'Rechercher une opération...');
  static String get internalTransferBadge => _s('تحويل داخلي', 'Virement interne');
  static String get realIncomeBadge => _s('مدخول حقيقي', 'Revenu réel');
  static String get shopCashToHomeLabel => _s('مجموع الكاش اليوم المحوّل للبيت', 'Total cash transféré à la maison');
  static String get shopSalesAndIncomesLabel => _s('المبيعات والمداخيل المحققة', 'Ventes et entrées réalisées');
  static String get shopNetProfitLabel => _s('دخل المحل (مبيعات)', 'Recettes de la boutique');
  static String get shopFormulaExplain => _s('(مجموع لاكيس اليوم + مجموع الكاش اليوم + أجرة العامل + مصاريف المحل + مشتريات السلع) − مجموع لاكيس البارحة', '(Caisse du jour + Cash transféré + Ouvrier + Dépenses + Marchandises) − Caisse d’hier');
  static String get homeRemainingBalanceLabel => _s('الرصيد المتبقي (صندوق البيت)', 'Solde restant (caisse maison)');
  static String get homeTransfersFromShopLabel => _s('التحويلات القادمة من المحل', 'Virements reçus de la boutique');
  static String get savingsReportHeader => _s('تقرير المدخرات المستقل', 'Rapport d’épargne indépendant');
  static String get savingsIndependentNote => _s('المدخرات حساب مستقل تماماً ولا تُخلط مع الحساب البنكي', 'L’épargne est un compte indépendant distinct de la banque');
  static String get savingsNetPeriodLabel => _s('حركة المدخرات خلال الفترة', 'Mouvement d’épargne sur la période');
  static String get savingsAdditionsLabel => _s('مجموع الإضافات', 'Total des ajouts');
  static String get savingsWithdrawalsLabel => _s('مجموع السحوبات', 'Total des retraits');
  static String get backToComprehensive => _s('العودة للتقرير الشامل', 'Retour au rapport global');

  // نظام التحديث المباشر الآمن داخل التطبيق (OTA بدون Play Store)
  static String get checkForUpdatesItem => _s('التحقق من وجود تحديث', 'Vérifier les mises à jour');
  static String get checkingForUpdates => _s('جاري التحقق من وجود إصدار جديد عبر HTTPS...', 'Vérification des mises à jour via HTTPS...');
  static String get updateAvailableTitle => _s('إصدار جديد متوفر من حساباتي', 'Nouvelle version disponible');
  static String get mandatoryUpdateBadge => _s('تحديث مطلوب للاستمرار بأمان', 'Mise à jour requise');
  static String get currentVersionLabel => _s('الإصدار الحالي', 'Version actuelle');
  static String get newVersionLabel => _s('الإصدار الجديد', 'Nouvelle version');
  static String get releaseDateLabel => _s('تاريخ الإصدار', 'Date de publication');
  static String get whatsNewHeader => _s('مميزات وتحسينات هذا التحديث', 'Nouveautés de cette mise à jour');
  static String get dataSafeUpdateNote => _s('جميع حساباتك وعملياتك المحلية تبقى محفوظة 100% بعد التحديث', 'Vos comptes et données locales restent 100% préservés');
  static String get securityVerifiedBadge => _s('محمي عبر HTTPS وبصمة SHA-256 وتطابق التوقيع الرقمي', 'Protégé par HTTPS, empreinte SHA-256 et signature vérifiée');
  static String get updateNowBtn => _s('تحديث الآن', 'Mettre à jour maintenant');
  static String get remindLaterBtn => _s('لاحقاً', 'Plus tard');
  static String get retryDownloadBtn => _s('إعادة المحاولة', 'Réessayer');
  static String get downloadingUpdateLabel => _s('جاري تحميل التحديث بأمان...', 'Téléchargement sécurisé de la mise à jour...');
  static String get verifyingUpdateLabel => _s('جاري التحقق من بصمة SHA-256 وتوافق التوقيع الرقمي...', 'Vérification SHA-256 et certificat de signature...');
  static String get grantInstallPermTitle => _s('مطلوب إذن تثبيت التحديثات', 'Autorisation d’installation requise');
  static String get grantInstallPermExplain => _s('يرجى تفعيل خيار «السماح من هذا المصدر» لتطبيق حساباتي مرة واحدة فقط ليتمكن من فتح مثبّت أندرويد الرسمي.', 'Veuillez autoriser l’installation depuis cette source pour Hesabati afin d’ouvrir l’installateur Android officiel.');
  static String get openPermSettingsBtn => _s('فتح إعدادات الإذن', 'Ouvrir les paramètres d’autorisation');
  static String get continueInstallBtn => _s('فتح مثبّت أندرويد الآن', 'Ouvrir l’installateur Android');
  static String get installerOpenedTitle => _s('تم فتح مثبّت أندرويد الرسمي', 'Installateur Android officiel ouvert');
  static String get installerOpenedExplain => _s('تم التحقق من سلامة الملف وتوقيعه الرقمي بنجاح. يرجى الضغط على «تحديث» في نافذة نظام أندرويد لإتمام التثبيت (لا يُعدّ التحديث مكتملاً إلا بعد تأكيد النظام).', 'Fichier et signature vérifiés. Confirmez « Mettre à jour » dans la fenêtre Android pour terminer l’installation.');
  static String get upToDateTitle => _s('أنت تستخدم أحدث إصدار', 'Vous utilisez la dernière version');
  static String get upToDateExplain => _s('تطبيق حساباتي محدّث إلى آخر إصدار متوفر، وجميع بياناتك في أمان.', 'Hesabati est à jour avec la dernière version disponible.');
  static String get updateOfflineMsg => _s('لا يوجد اتصال بالإنترنت حالياً. يرجى التحقق من الشبكة ثم المحاولة مجدداً.', 'Aucune connexion Internet. Vérifiez votre réseau puis réessayez.');
  static String get previewChannelUpdateNote => _s('هذه نسخة معاينة معزولة للاختبار. التحديثات المباشرة التلقائية مخصّصة للقناة الرسمية الموقّعة بمفتاح Release ثابت (ma.hesabati.app) لضمان عدم تعارض التوقيع.', 'Version d’aperçu isolée. Les mises à jour OTA sont réservées au canal officiel signé Release (ma.hesabati.app).');

  // حفظ ومشاركة النسخ الاحتياطية (SQLite الأصلية + JSON)
  static String get backupSheetSubtitle => _s('اختر حفظ النسخة الأصلية مباشرة في هاتفك أو مشاركتها — قابلة للاستعادة 100%', 'Enregistrez la sauvegarde originale sur votre téléphone ou partagez-la — 100% restaurable');
  static String get sqlitePrimaryGroupLabel => _s('نسخة قاعدة البيانات الأصلية الكاملة (.db)', 'Base SQLite originale complète (.db)');
  static String get saveDbToPhoneBtn => _s('حفظ النسخة في الهاتف (.db)', 'Enregistrer (.db) sur téléphone');
  static String get shareDbBtn => _s('مشاركة النسخة الاحتياطية (.db)', 'Partager la sauvegarde (.db)');
  static String get jsonSupportGroupLabel => _s('نسخة نصية مساندة (JSON)', 'Copie JSON complémentaire');
  static String get saveJsonToPhoneBtn => _s('حفظ JSON في الهاتف', 'Enregistrer JSON');
  static String get shareJsonBtn => _s('مشاركة JSON', 'Partager JSON');
  static String get backupSavedSuccessPrefix => _s('تم حفظ النسخة الاحتياطية بنجاح في الهاتف:', 'Sauvegarde enregistrée sur le téléphone :');

  // استعادة حساب قديم محمي (إثبات ملكية — بلا شبكة)
  static String get recoverAccountLink => _s('استعادة حساب محمي', 'Récupérer un compte protégé');
  static String get recoveryTitle => _s('تأكيد ملكية الحساب', 'Confirmer la propriété du compte');
  static String get recoveryIntro => _s('هذا الحساب أُنشئ بإصدار قديم لا يمكن التحقق من رمزه على الجهاز، لذلك هو محمي ومقفل حتى تأكيد الملكية. بياناتك ودفترك محفوظان كما هما ولم يُحذف شيء. اطلب «كود إثبات الملكية» من الدعم مع مرجع حسابك، ثم أدخل الكود ورمزاً جديداً.', 'Ce compte a été créé par une ancienne version dont le code ne peut pas être vérifié localement. Vos données sont intactes. Demandez un code de preuve de propriété au support avec la référence de votre compte.');
  static String get recoveryCodeLabel => _s('كود إثبات الملكية', 'Code de preuve de propriété');
  static String get recoverySubmit => _s('تأكيد الملكية وتعيين الرمز', 'Confirmer et définir le code');
  static String get recoveryShowRef => _s('عرض مرجع حسابي للدعم', 'Afficher la référence de mon compte');
  static String get recoveryRefTitle => _s('مرجع الحساب', 'Référence du compte');
  static String get recoveryRefBody => _s('أعطِ هذا المرجع للدعم فقط. لا يحتوي أي معلومة سرية، ولا يسمح بالدخول وحده.', 'Communiquez cette référence au support uniquement. Elle ne contient aucun secret et ne permet pas la connexion.');
  static String get claimSuccessTitle => _s('تم تأكيد الملكية ✓', 'Propriété confirmée ✓');
  static String get claimOk => _s('تم تأكيد ملكية الحساب وتعيين رمزك الجديد. سجّل الدخول الآن برمزك الجديد. دفترك المالي لم يتغيّر.', 'Propriété confirmée. Connectez-vous avec votre nouveau code. Votre registre est inchangé.');
  static String get claimNotNeeded => _s('هذا الحساب سليم ولا يحتاج استعادة — سجّل الدخول برمزك العادي.', 'Ce compte est sain : connectez-vous normalement.');
  static String get claimExpired => _s('انتهت صلاحية كود إثبات الملكية. اطلب كوداً جديداً من الدعم.', 'Le code a expiré. Demandez-en un nouveau au support.');
  static String get claimUsed => _s('هذا الكود استُعمل من قبل. كل كود يُستعمل مرة واحدة فقط.', 'Ce code a déjà été utilisé. Chaque code est à usage unique.');
  static String get claimInvalid => _s('كود إثبات الملكية غير صحيح أو لا يخصّ هذا الحساب.', 'Code invalide ou ne correspondant pas à ce compte.');
  static String get claimPinTooShort => _s('الرمز الجديد قصير جداً (4 أرقام على الأقل).', 'Nouveau code trop court (4 chiffres minimum).');
  static String get legacyAccountLockedMsg => _s('هذا حساب قديم محمي: رمزه لا يمكن التحقق منه على الجهاز. استخدم «استعادة حساب محمي» لتأكيد الملكية — بياناتك سليمة ولم يُحذف شيء.', 'Compte ancien protégé : son code ne peut pas être vérifié localement. Utilisez « Récupérer un compte protégé ». Vos données sont intactes.');
}

