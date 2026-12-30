import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/error_boundary.dart';
import 'core/formatters.dart';
import 'core/i18n.dart';
import 'core/preview.dart';
import 'core/theme.dart';
import 'data/app_database.dart';
import 'data/db_key_store.dart';
import 'data/auth_repository.dart';
import 'data/preview_session.dart';
import 'sync/account_service.dart';
import 'sync/cloud_sync_service.dart';
import 'sync/http_transport.dart';
import 'sync/oauth_channel.dart';
import 'sync/recovery_gateway.dart';
import 'sync/recovery_link.dart';
import 'sync/recovery_redirect.dart';
import 'ui/auth/login_screen.dart';
import 'ui/settings/financial_reset_dialog.dart';
import 'ui/auth/recovery_link_screen.dart';
import 'ui/main_shell.dart';
import 'ui/preview/preview_entry_screen.dart';
import 'ui/widgets.dart';

void main() {
  runZonedGuarded<void>(
    () {
      // الإقلاع في منطقة محروسة: أي خطأ غير ملتقط يُسجَّل ولا يُسقط التطبيق صامتاً.
      bootHesabati();
    },
    (error, stack) => ErrorBoundary.record(error, stack, context: 'zone'),
  );
}

/// إقلاع التطبيق. يفصل عن `main` كي يبقى الاختبار قادراً على بناء `HesabatiApp`
/// مباشرة، وكي يُعرض خطأ مفهوم إن فشل الإقلاع نفسه.
Future<void> bootHesabati() async {
  WidgetsFlutterBinding.ensureInitialized();
  // نسخة المعاينة: لا شبكة إطلاقاً (لا يمكن لمس الإنتاج ولو بالخطأ).
  if (kPreviewBuild) installPreviewNetworkGuard();
  await ErrorBoundary.install();
  try {
    final dir = await DatabaseService.appDatabasesDirectory();
    // تشفير القاعدة على الجهاز: المفتاح مغلّف بـKeystore، ولا يُخزَّن صريحاً.
    // أي فشل هنا لا يمنع التشغيل: يعمل التطبيق بقاعدة عادية ويُسجَّل السبب.
    try {
      DatabaseService.encryptionPassword =
          await DbKeyStore(directory: dir).obtain();
    } catch (_) {
      DatabaseService.encryptionPassword = null;
    }
    final auth = AuthRepository(dir, dbPassword: DatabaseService.encryptionPassword);
    final savedLang = await auth.getLang();
    AppLanguage.instance.setLang(savedLang == 'fr' ? AppLang.fr : AppLang.ar);
    AppThemeMode.instance.setFromString(await auth.getThemeMode());
    runApp(HesabatiApp(auth: auth));
  } catch (error, stack) {
    await ErrorBoundary.record(error, stack, context: 'boot');
    runApp(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: AppErrorScreen(message: '$error'),
      ),
    );
  }
}

/// يتحقق من جلسة الاستعادة لدى Supabase **قبل** عرض شاشة الكود الجديد.
typedef RecoverySessionVerifier = Future<void> Function(SupabaseSession session);

class HesabatiApp extends StatefulWidget {
  final AuthRepository auth;
  final DatabaseService? serviceOverride; // حقن قاعدة بيانات للاختبارات

  /// قابل للحقن في الاختبارات؛ الافتراضي يتحقق من الخادم الحقيقي.
  final RecoverySessionVerifier? recoveryVerifier;

  /// عميل REST بديل لخدمة المزامنة (اختبارات المسار السحابي على خادم وهمي).
  final SupabaseRestClient? cloudRest;

  const HesabatiApp({
    super.key,
    required this.auth,
    this.serviceOverride,
    this.recoveryVerifier,
    this.cloudRest,
  });

  @override
  State<HesabatiApp> createState() => _HesabatiAppState();
}

class _HesabatiAppState extends State<HesabatiApp> {
  late final VoidCallback _persistLang;

  @override
  void initState() {
    super.initState();
    _persistLang = () => widget.auth.setLang(AppLanguage.instance.code);
    AppLanguage.instance.addListener(_persistLang);
  }

  @override
  void dispose() {
    AppLanguage.instance.removeListener(_persistLang);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppLang>(
      valueListenable: AppLanguage.instance,
      builder: (context, lang, _) {
        return ValueListenableBuilder<ThemeMode>(
          valueListenable: AppThemeMode.instance,
          builder: (context, themeMode, _) {
            return MaterialApp(
              title: 'Hesabati',
              debugShowCheckedModeBanner: false,
              locale: lang == AppLang.ar ? const Locale('ar', 'MA') : const Locale('fr'),
              supportedLocales: const [Locale('ar', 'MA'), Locale('ar'), Locale('fr')],
              localizationsDelegates: const [
                WesternDigitsMaterialLocalizationsDelegate(),
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              theme: buildHesabatiTheme(),
              darkTheme: buildHesabatiDarkTheme(),
              themeMode: themeMode,
              home: _AuthGate(
                auth: widget.auth,
                serviceOverride: widget.serviceOverride,
                recoveryVerifier: widget.recoveryVerifier,
                cloudRest: widget.cloudRest,
              ),
            );
          },
        );
      },
    );
  }
}

/// بوابة الدخول — جلسة مذكورة؟ → لوحة القيادة : تسجيل الدخول
class _AuthGate extends StatefulWidget {
  final AuthRepository auth;
  final DatabaseService? serviceOverride;
  final RecoverySessionVerifier? recoveryVerifier;

  /// عميل REST بديل لخدمة المزامنة (خادم وهمي في الاختبارات).
  final SupabaseRestClient? cloudRest;
  const _AuthGate({
    required this.auth,
    this.serviceOverride,
    this.recoveryVerifier,
    this.cloudRest,
  });

  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> {
  bool _checking = true;
  HesabatiAccount? _account;
  DatabaseService? _service;

  /// مزامنة السحابة على مستوى التطبيق: تبدأ بعد فتح الحساب المحلي وتستمر
  /// في كل الشاشات، لا فقط داخل شاشة «الحساب والمزامنة».
  CloudSyncService? _cloud;

  /// الخدمة التي بُنيت لها `_cloud` — لتفادي إقلاع مزدوج لنفس قاعدة البيانات.
  DatabaseService? _cloudService;

  /// يزداد عند تغيير البيانات المالية من خارج الواجهة (تصفير النطاق) كي
  /// تُعاد بناءً كل تبويبات الدفتر من القرص بأرقام جديدة.
  int _dataEpoch = 0;

  /// جلسة استرجاع قادمة من رابط البريد (Deep Link) — تعرض شاشة الكود الجديد.
  SupabaseSession? _recoverySession;
  String? _linkError;
  Timer? _linkTimer;

  @override
  void initState() {
    super.initState();
    if (kPreviewBuild) {
      // المعاينة: لا استرجاع جلسة ولا مستمع روابط (لا شبكة ولا OAuth).
      _checking = false;
    } else {
      _restore();
      _startLinkWatcher();
    }
  }

  /// فتح جلسة المعاينة المحلية: حساب محلي + قاعدة محلية، بلا أي شبكة.
  Future<void> _enterPreview() async {
    final session = await openPreviewLocalSession(widget.auth);
    if (!mounted) return;
    setState(() {
      _account = session.account;
      _service = session.service;
      _checking = false;
    });
  }

  @override
  void dispose() {
    _linkTimer?.cancel();
    // إيقاف مؤقّتات المزامنة والتحقق عند إنهاء الواجهة (لا حذف بيانات).
    _cloud?.dispose();
    _cloud = null;
    super.dispose();
  }

  /// يستمع لرابط الاسترجاع العائد من بريد Supabase: صفحة التسليم على HTTPS
  /// أو المخطط المخصّص (توافق).
  void _startLinkWatcher() {
    _linkTimer =
        Timer.periodic(const Duration(milliseconds: 800), (_) => _pollLink());
    unawaited(_pollLink());
  }

  Future<void> _pollLink() async {
    if (!mounted || _account != null || _recoverySession != null) return;
    final raw = await OAuthChannel.consume();
    if (raw == null || raw.isEmpty) return;
    final uri = Uri.tryParse(raw);
    if (uri == null) return;
    if (!RecoveryRedirect.accepts(uri)) return;
    if (!RecoveryLink.isRecovery(uri)) return;
    try {
      final session = RecoveryLink.sessionFrom(uri);
      // لا نعرض شاشة تغيير الكود قبل أن يؤكد الخادم أن الجلسة حقيقية.
      final verifier = widget.recoveryVerifier ??
          (SupabaseSession s) => RecoveryGateway(
                config: SupabaseConfig.fromEnvironment,
              ).verifyRecoverySession(s);
      await verifier(session);
      if (!mounted) return;
      setState(() {
        _recoverySession = session;
        _linkError = null;
      });
    } on AccountException catch (e) {
      if (!mounted) return;
      setState(() => _linkError = e.message);
    }
  }

  Future<void> _restore() async {
    // S3: صف الجلسة في قاعدة البيانات ليس دليلاً على الهوية — لا يُفتح الدفتر إلا
    // إذا وُجد حساب مفتوح صراحةً في هذه العملية التشغيلية (بعد إدخال الرمز).
    // إعادة تشغيل التطبيق تُفرغ هذه الحالة، فيُطلب الرمز من جديد دون حذف الحساب أو الجلسة.
    var account = widget.auth.unlockedAccount;
    // بعد إعادة تشغيل التطبيق: الحساب السحابي المرتبط بهذا الجهاز يُفتح محلياً
    // حتى بلا إنترنت (الجلسة والمفتاح محفوظان من آخر دخول ناجح على هذا الجهاز).
    // جهاز جديد أو حساب محلي قديم يبقى يطلب التحقق كالمعتاد.
    account ??= await widget.auth.openOfflineCloudAccount();
    DatabaseService? service;
    if (account != null) {
      service = widget.serviceOverride ?? DatabaseService(widget.auth.ledgerPathFor(account.id));
      await service.database;
    }
    if (!mounted) return;
    setState(() {
      _account = account;
      _service = service;
      _checking = false;
    });
    // إصلاح 1.2.5 (سبب اختفاء تبويبي «السلع» و«لوحة ترقيم السيارات»):
    // كانت السحابة تُقلع **فقط** بعد دخول يدوي من شاشة الحساب (`_onAuthenticated`)،
    // أما فتح التطبيق مع حساب محفوظ (`_restore`) فكان يبني الشاشة الرئيسية بـ
    // `cloud == null`، فلا يُسأل الخادم عن المالك أبداً وتبقى التبويبات مخفية.
    if (account != null && service != null) {
      await _bootCloud(service);
    }
  }

  Future<void> _bootCloud(DatabaseService service) async {
    if (_cloud != null && identical(_cloudService, service)) {
      // نفس القاعدة: الخدمة موجودة أصلاً، نكتفي بضمان بدء الجلسة.
      await _cloud!.boot();
      return;
    }
    final previous = _cloud;
    if (previous != null) {
      previous.dispose();
    }
    final rest = widget.cloudRest;
    final cloud = rest == null
        ? CloudSyncService(service: service)
        : CloudSyncService(service: service, config: rest.config, rest: rest);
    _cloudService = service;
    // إصلاح 1.2.5: كانت الخدمة تُسنَد إلى الحقل **بلا setState**، فلا تعيد
    // الشاشة الرئيسية البناء بـ`cloud` جديد، وتظل `ownerMode = false` للأبد
    // حتى بعد نجاح التحقق من الخادم.
    if (mounted) {
      setState(() => _cloud = cloud);
    } else {
      _cloud = cloud;
    }
    if (!cloud.isConfigured) {
      return;
    }
    // لا نُعطّل فتح الدفتر إن فشلت السحابة: كل شيء محلي يعمل.
    await cloud.boot();
    if (!mounted) return;
    // الحساب الحالي لا يملك البيانات المحلية (لأنها من حساب سابق): نسأل صراحةً.
    // المزامنة محجوبة حتى يُحسم النطاق، فلا يُرفع شيء من بيانات حساب آخر.
    if (cloud.scopeBlocked) {
      await _resolveScopePrompt(cloud, service);
    }
  }

  /// عرض مصادر الأرقام ثم قرار المستخدم: تصفير المالي فقط، أو ربطه بالحساب.
  Future<void> _resolveScopePrompt(CloudSyncService cloud, DatabaseService service) async {
    final decision = await showFinancialResetDialog(
      context,
      service: service,
    );
    if (!mounted) return;
    switch (decision) {
      case ScopeDecision.wipe:
        await cloud.resetLocalFinancialData();
        _dataEpoch++;
        break;
      case ScopeDecision.keep:
        await cloud.keepLocalDataForScope();
        break;
      case ScopeDecision.cancel:
        break;
    }
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _onAuthenticated(HesabatiAccount account) async {
    final service = widget.serviceOverride ?? DatabaseService(widget.auth.ledgerPathFor(account.id));
    await service.database;
    if (!mounted) return;
    setState(() {
      _service = service;
      _account = account;
      _recoverySession = null;
      _linkError = null;
    });
    await _bootCloud(service);
  }

  Future<void> _onLoggedOut() async {
    _cloud?.dispose();
    _cloud = null;
    _cloudService = null;
    final service = _service;
    _service = null;
    if (widget.serviceOverride == null) {
      await service?.close();
    }
    if (!mounted) return;
    setState(() => _account = null);
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return Scaffold(
        body: DecoratedBox(
          decoration: BoxDecoration(gradient: kBrandGradientDeep),
          child: Center(child: AppLogo(size: 110)),
        ),
      );
    }
    if (_account == null && _recoverySession != null) {
      return RecoveryLinkScreen(
        auth: widget.auth,
        session: _recoverySession!,
        onAuthenticated: _onAuthenticated,
        onCancel: () => setState(() => _recoverySession = null),
      );
    }
    if (_account == null && kPreviewBuild) {
      // المعاينة لا تعرض شاشة الدخول السحابية إطلاقاً.
      return PreviewEntryScreen(onEnter: _enterPreview);
    }
    if (_account == null) {
      final login = LoginScreen(
        auth: widget.auth,
        onAuthenticated: _onAuthenticated,
        onRecoverySession: (session) => setState(() => _recoverySession = session),
      );
      final error = _linkError;
      if (error == null) return login;
      return Column(
        children: <Widget>[
          Material(
            color: const Color(0xFFFFEBEE),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  error,
                  style: const TextStyle(color: Color(0xFFB71C1C), height: 1.6),
                ),
              ),
            ),
          ),
          Expanded(child: login),
        ],
      );
    }
    return MainShell(
      key: ValueKey<String>('shell-$_dataEpoch'),
      service: _service!,
      auth: widget.auth,
      account: _account!,
      onLoggedOut: _onLoggedOut,
      cloud: _cloud,
    );
  }
}
