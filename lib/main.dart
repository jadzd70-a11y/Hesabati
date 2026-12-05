import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/formatters.dart';
import 'core/i18n.dart';
import 'core/theme.dart';
import 'data/app_database.dart';
import 'data/auth_repository.dart';
import 'ui/auth/login_screen.dart';
import 'ui/main_shell.dart';
import 'ui/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final dir = await DatabaseService.appDatabasesDirectory();
  final auth = AuthRepository(dir);
  final savedLang = await auth.getLang();
  AppLanguage.instance.setLang(savedLang == 'fr' ? AppLang.fr : AppLang.ar);
  AppThemeMode.instance.setMode(ThemeMode.light);
  runApp(HesabatiApp(auth: auth));
}

class HesabatiApp extends StatefulWidget {
  final AuthRepository auth;
  final DatabaseService? serviceOverride; // حقن قاعدة بيانات للاختبارات
  const HesabatiApp({super.key, required this.auth, this.serviceOverride});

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
              darkTheme: buildHesabatiTheme(),
              themeMode: ThemeMode.light,
              home: _AuthGate(auth: widget.auth, serviceOverride: widget.serviceOverride),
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
  const _AuthGate({required this.auth, this.serviceOverride});

  @override
  State<_AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<_AuthGate> {
  bool _checking = true;
  HesabatiAccount? _account;
  DatabaseService? _service;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    final account = await widget.auth.currentAccount();
    if (account != null) {
      _service = widget.serviceOverride ?? DatabaseService(widget.auth.ledgerPathFor(account.id));
      await _service!.database;
    }
    if (!mounted) return;
    setState(() {
      _account = account;
      _checking = false;
    });
  }

  Future<void> _onAuthenticated(HesabatiAccount account) async {
    final service = widget.serviceOverride ?? DatabaseService(widget.auth.ledgerPathFor(account.id));
    await service.database;
    if (!mounted) return;
    setState(() {
      _service = service;
      _account = account;
    });
  }

  Future<void> _onLoggedOut() async {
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
    if (_account == null) {
      return LoginScreen(auth: widget.auth, onAuthenticated: _onAuthenticated);
    }
    return MainShell(
      service: _service!,
      auth: widget.auth,
      account: _account!,
      onLoggedOut: _onLoggedOut,
    );
  }
}
