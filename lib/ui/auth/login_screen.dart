import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/auth_repository.dart';
import '../../sync/account_service.dart';
import '../../sync/http_transport.dart';
import '../../sync/sync_coordinator.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';
import 'email_register_screen.dart';
import 'forgot_password_screen.dart';

/// تسجيل الدخول — واجهة واحدة بسيطة: البريد + الكود السري.
///
/// - الحساب مرتبط بالسحابة؛ الجهاز مجرّد بوابة.
/// - لا مفتاح استرداد ولا رموز إضافية في الدخول العادي.
/// - بعد نجاح الدخول تُفتح جلسة محلية فلا يُطلب الكود عند كل فتح للتطبيق.
/// - من كان له حساب قديم بالهاتف (محلي فقط) يدخل برقمه ورمزه كما كان؛
///   لا شيء من بياناته يُحذف أو يُغيَّر.
class LoginScreen extends StatefulWidget {
  final AuthRepository auth;
  final Future<void> Function(HesabatiAccount account) onAuthenticated;

  /// تمرير جلسة الاسترجاع إلى بوابة التطبيق لتفتح شاشة الكود الجديد.
  final void Function(SupabaseSession session)? onRecoverySession;
  final SupabaseConfig config;

  const LoginScreen({
    super.key,
    required this.auth,
    required this.onAuthenticated,
    this.onRecoverySession,
    this.config = SupabaseConfig.fromEnvironment,
  });

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _identity = TextEditingController();
  final _password = TextEditingController();

  bool _busy = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _identity.dispose();
    _password.dispose();
    super.dispose();
  }

  String get _identityText => _identity.text.trim();
  String get _email => _identityText.toLowerCase();
  bool get _isEmail => _email.contains('@');

  Future<void> _submit() async {
    if (_busy) return;
    if (_identityText.isEmpty || _password.text.isEmpty) {
      setState(() => _error = 'أدخل البريد والكود السري');
      return;
    }
    if (!_isEmail) {
      // حساب قديم محلي (هاتف + رمز): يبقى يعمل كما هو، بلا أي تغيير في بياناته.
      await _legacyLocalLogin();
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    SupabaseRestClient? rest;
    DatabaseService? service;
    SyncCoordinator? coordinator;
    try {
      rest = SupabaseRestClient(config: widget.config);

      // 1) تحقق سحابي أولاً — لا شيء محلي قبل التأكد من بيانات الحساب.
      final pre = await rest.signIn(email: _email, password: _password.text);

      if (!mounted) return;

      // 2) ملف محلي بسيط (يحفظ مسار قاعدة البيانات) بلا طلب PIN.
      var local = await widget.auth.findByEmail(_email);
      if (local == null) {
        final created = await widget.auth.registerWithEmail(
          name: _displayName(pre.email),
          email: _email,
          pin: _randomPin(),
        );
        local = created.account;
      }
      if (local == null) {
        throw const AccountException('تعذّر إنشاء الملف المحلي على هذا الهاتف');
      }

      // 3) الدخول الكامل: فتح المفتاح الرئيسي محلياً بكلمة المرور.
      //    نُمرّر جلسة التحقق المسبق كي لا يُنشئ الدخول جلسة ثانية يتيمة.
      service = DatabaseService(widget.auth.ledgerPathFor(local.id));
      final cloud = AccountService(rest: rest, db: service);
      final session = await cloud.loginWithEmailPassword(
        email: _email,
        password: _password.text,
        deviceName: 'هاتف',
        preAuth: pre,
      );
      await widget.auth.openSessionFor(local.id);
      await widget.auth.bindCloudLink(
        accountId: local.id,
        cloudUserId: session.userId,
        cloudLoginEmail: session.email,
      );

      // 4) أول دخول بعد تأكيد البريد: مفتاح استرداد جديد يُعرض مرة واحدة.
      final freshKey = session.freshRecoveryKey;
      if (freshKey != null && mounted) {
        await _showFreshRecoveryKey(freshKey);
      }

      // 5) جولة سحب واحدة قبل فتح التطبيق — فشلها لا يمنع الدخول
      //    (المزامنة تعود تلقائياً داخل التطبيق).
      coordinator = SyncCoordinator(service: service, account: session, rest: rest);
      try {
        await coordinator.syncNow();
      } catch (_) {
        // البيانات محلية والجلسة سليمة؛ المزامنة ستُعاد من شاشة التطبيق.
      }

      if (!mounted) return;
      await widget.onAuthenticated(local);
    } on AccountException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on HttpTransportException catch (e) {
      if (mounted) {
        setState(() => _error = e.isOffline
            ? 'لا يوجد اتصال بالإنترنت. تحقّق من الشبكة وأعد المحاولة.'
            : friendlyAuthError(e));
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذّر الدخول: $e');
    } finally {
      coordinator?.dispose();
      await service?.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  /// يعرض مفتاح الاسترداد الجديد مرة واحدة (أول دخول بعد تأكيد البريد).
  Future<void> _showFreshRecoveryKey(String key) async {
    await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('مفتاح الاسترداد — يُعرض مرة واحدة'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Text(
              'احفظ هذا المفتاح في مكان آمن. هو وسيلتك الوحيدة لاستعادة بياناتك '
              'المشفّرة إن نسيت الكود السري على هاتف جديد. لن يُعرض مرة أخرى.',
              style: TextStyle(height: 1.6, fontSize: 12.5),
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F8E9),
                borderRadius: BorderRadius.circular(10),
              ),
              child: SelectableText(
                key,
                textDirection: TextDirection.ltr,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        actions: <Widget>[
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: key));
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('نسخ'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('حفظته — متابعة'),
          ),
        ],
      ),
    );
  }

  Future<void> _legacyLocalLogin() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.auth.login(
        phone: _identityText,
        pin: _password.text,
      );
      if (!mounted) return;
      if (result.ok && result.account != null) {
        await widget.onAuthenticated(result.account!);
        return;
      }
      setState(() {
        _busy = false;
        _error = switch (result.errorCode) {
          AuthErrorCode.invalidPhone => 'رقم الهاتف غير صالح',
          AuthErrorCode.notFound => 'لا يوجد حساب بهذا الرقم على هذا الهاتف',
          AuthErrorCode.wrongPin => 'الرمز غير صحيح. حاول مرة أخرى.',
          AuthErrorCode.locked =>
            'الحساب مقفل مؤقتاً بعد محاولات خاطئة. انتظر ثم أعد المحاولة.',
          _ => 'تعذّر فتح الحساب. لم يتغيّر شيء.',
        };
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'تعذّر فتح الحساب. لم يتغيّر شيء.';
      });
    }
  }

  static String _displayName(String email) {
    final local = email.split('@').first;
    return local.isEmpty ? 'حسابي' : local;
  }

  static String _randomPin() =>
      (DateTime.now().microsecondsSinceEpoch % 900000 + 100000).toString();

  void _openRegister() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => EmailRegisterScreen(
          auth: widget.auth,
          config: widget.config,
          onAuthenticated: widget.onAuthenticated,
        ),
      ),
    );
  }

  void _openForgot() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ForgotPasswordScreen(
          auth: widget.auth,
          config: widget.config,
          onAuthenticated: widget.onAuthenticated,
          onRecoverySession: widget.onRecoverySession,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AuthScaffold(
      card: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: kWhite,
          borderRadius: BorderRadius.circular(24),
          boxShadow: const <BoxShadow>[
            BoxShadow(color: Color(0x55000000), blurRadius: 30, offset: Offset(0, 14)),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Text(
              'تسجيل الدخول',
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18, color: kEmeraldDark),
            ),
            const SizedBox(height: 4),
            const Text(
              'حسابك في السحابة — ادخل من أي هاتف',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: kMuted),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _identity,
              keyboardType: TextInputType.emailAddress,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(
                labelText: 'البريد الإلكتروني',
                hintText: 'name@example.com',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: _obscure,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: 'الكود السري',
                suffixIcon: IconButton(
                  icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
            ),
            const SizedBox(height: 16),
            if (_error != null) ...<Widget>[
              Text(_error!, style: const TextStyle(color: Colors.red, height: 1.6)),
              const SizedBox(height: 10),
            ],
            PrimaryButton(
              label: _busy ? '…' : 'تسجيل الدخول',
              icon: Icons.login_rounded,
              onPressed: _busy ? null : _submit,
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: _busy ? null : _openForgot,
              child: const Text('نسيت الكود السري؟'),
            ),
            TextButton(
              onPressed: _busy ? null : _openRegister,
              child: const Text('إنشاء حساب جديد'),
            ),
            const SizedBox(height: 4),
            const Text(
              'حساب قديم بالهاتف؟ اكتب رقمك بدل البريد ورمزه القديم — بياناتك تبقى كما هي.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 10.5, color: kMuted, height: 1.6),
            ),
          ],
        ),
      ),
    );
  }
}
