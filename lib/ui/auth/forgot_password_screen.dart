import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/auth_repository.dart';
import '../../sync/account_service.dart';
import '../../sync/http_transport.dart';
import '../../sync/sync_coordinator.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';

/// نسيت الكود السري: بريد ← رمز تحقق ← كود سري جديد.
///
/// إن كان الجهاز جديداً ولا يملك مفتاح التشفير محلياً، يُطلب **مفتاح الاسترداد**
/// مرة واحدة هنا فقط (لأن فكّ التشفير لا يمكن أن يأتي من البريد وحده).
class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({
    super.key,
    required this.auth,
    required this.onAuthenticated,
    this.config = SupabaseConfig.fromEnvironment,
  });

  final AuthRepository auth;
  final Future<void> Function(HesabatiAccount account) onAuthenticated;
  final SupabaseConfig config;

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  final _email = TextEditingController();
  final _code = TextEditingController();
  final _password = TextEditingController();
  final _recovery = TextEditingController();

  bool _sent = false;
  bool _busy = false;
  bool _obscure = true;
  String? _error;
  String? _info;

  /// حدود منع الإساءة: مهلة بين الطلبات + سقف محاولات خاطئة للرمز نفسه.
  static const int _resendCooldownSeconds = 60;
  static const int _maxWrongAttempts = 5;
  Timer? _cooldownTimer;
  int _cooldown = 0;
  int _wrongAttempts = 0;

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _email.dispose();
    _code.dispose();
    _password.dispose();
    _recovery.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    if (_busy) return;
    final email = _email.text.trim().toLowerCase();
    if (!email.contains('@')) {
      setState(() => _error = 'بريد إلكتروني غير صالح');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    SupabaseRestClient? rest;
    try {
      rest = SupabaseRestClient(config: widget.config);
      await rest.sendPasswordRecovery(
        email: email,
        redirectTo: 'ma.hesabati.preview://auth-callback',
      );
      if (!mounted) return;
      setState(() {
        _sent = true;
        _busy = false;
        _wrongAttempts = 0;
        _info = 'أُرسلت رسالة استرجاع إلى $email. إن كان القالب يحتوي '
            '{{ .Token }} فسيصلك رمز رقمي؛ وإلا فالصق رابط الرسالة كاملاً.';
      });
      _startCooldown();
    } on AccountException catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = e.message;
      });
    } on HttpTransportException catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = e.isOffline
            ? 'لا يوجد اتصال بالإنترنت.'
            : friendlyAuthError(e);
      });
    } catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = 'تعذّر إرسال الرمز: $e';
      });
    }
  }

  void _startCooldown() {
    _cooldownTimer?.cancel();
    setState(() => _cooldown = _resendCooldownSeconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _cooldown -= 1;
        if (_cooldown <= 0) {
          timer.cancel();
          _cooldown = 0;
        }
      });
    });
  }

  Future<void> _reset() async {
    if (_busy) return;
    final email = _email.text.trim().toLowerCase();
    final code = _code.text.trim();
    if (_wrongAttempts >= _maxWrongAttempts) {
      setState(() => _error = 'تجاوزت $_maxWrongAttempts محاولات خاطئة. '
          'اطلب رمزاً جديداً ثم أعد المحاولة.');
      return;
    }
    if (code.isEmpty || _password.text.length < 8) {
      setState(() => _error = 'أدخل الرمز وكوداً سرياً من 8 أحرف على الأقل');
      return;
    }
    if (parseRecoveryInput(code).token == null &&
        parseRecoveryInput(code).tokenHash == null) {
      setState(() => _error = 'أدخل الرمز الرقمي من الرسالة أو الصق رابطها كاملاً.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });

    SupabaseRestClient? rest;
    DatabaseService? service;
    SyncCoordinator? coordinator;
    try {
      rest = SupabaseRestClient(config: widget.config);

      var local = await widget.auth.findByEmail(email);
      if (local == null) {
        final created = await widget.auth.registerWithEmail(
          name: email.split('@').first,
          email: email,
          pin: '${DateTime.now().microsecondsSinceEpoch % 900000 + 100000}',
        );
        local = created.account;
      }
      if (local == null) {
        throw const AccountException('تعذّر تهيئة الملف المحلي');
      }

      service = DatabaseService(widget.auth.ledgerPathFor(local.id));
      final cloud = AccountService(rest: rest, db: service);
      final session = await cloud.resetPasswordWithEmailCode(
        email: email,
        code: code,
        newPassword: _password.text,
        deviceName: 'هاتف',
        recoveryKey: _recovery.text.trim().isEmpty ? null : _recovery.text.trim(),
      );

      await widget.auth.openSessionFor(local.id);
      await widget.auth.bindCloudLink(
        accountId: local.id,
        cloudUserId: session.userId,
        cloudLoginEmail: session.email,
      );

      coordinator = SyncCoordinator(service: service, account: session, rest: rest);
      await coordinator.syncNow();

      if (!mounted) return;
      await widget.onAuthenticated(local);
    } on AccountException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          if (e.message.startsWith('فشل التحقق من الرمز')) {
            _wrongAttempts += 1;
          }
          _error = _wrongAttempts >= _maxWrongAttempts
              ? '${e.message}\nتجاوزت $_maxWrongAttempts محاولات. اطلب رمزاً جديداً.'
              : e.message;
        });
      }
    } on HttpTransportException catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = e.isOffline
            ? 'لا يوجد اتصال بالإنترنت.'
            : friendlyAuthError(e);
      });
    } catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = 'تعذّر الاسترجاع: $e';
      });
    } finally {
      coordinator?.dispose();
      await service?.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    return AuthScaffold(
      onBack: () => Navigator.of(context).pop(),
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
              'استرجاع الكود السري',
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18, color: kEmeraldDark),
            ),
            const SizedBox(height: 4),
            const Text(
              'رمز إلى بريدك، ثم كود سري جديد',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: kMuted),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              textDirection: TextDirection.ltr,
              enabled: !_sent,
              decoration: const InputDecoration(labelText: 'البريد الإلكتروني'),
            ),
            const SizedBox(height: 12),
            if (!_sent)
              PrimaryButton(
                label: _busy ? '…' : 'إرسال رمز التحقق',
                icon: Icons.mail_outline_rounded,
                onPressed: _busy ? null : _sendCode,
              )
            else ...<Widget>[
              TextField(
                controller: _code,
                keyboardType: TextInputType.visiblePassword,
                maxLines: 1,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'رمز التحقق (أو الصق رابط الرسالة)',
                  hintText: '12345678',
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'الرمز صالح لمدة ساعة ويُستخدم مرة واحدة، ولا يُقبل رمز مستعمل. '
                'إن كانت الرسالة رابطاً فقط، الصق الرابط كاملاً هنا.',
                style: TextStyle(fontSize: 11, height: 1.6),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _password,
                obscureText: _obscure,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: 'الكود السري الجديد (8 أحرف على الأقل)',
                  suffixIcon: IconButton(
                    icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _recovery,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'مفتاح الاسترداد (إن كنت على جهاز جديد)',
                ),
              ),
              const SizedBox(height: 6),
              const Text(
                'لا تحتاجه إن كان هذا هاتفك نفسه. على جهاز جديد يلزم لفتح '
                'بياناتك المشفّرة — البريد وحده يعيد الحساب لا المفتاح.',
                style: TextStyle(fontSize: 11, height: 1.6),
              ),
              const SizedBox(height: 14),
              PrimaryButton(
                label: _busy ? '…' : 'تعيين الكود والدخول',
                icon: Icons.lock_reset_rounded,
                onPressed: _busy ? null : _reset,
              ),
              TextButton(
                onPressed: (_busy || _cooldown > 0) ? null : _sendCode,
                child: Text(
                  _cooldown > 0
                      ? 'إعادة الإرسال بعد ${_cooldown}ث'
                      : 'إعادة إرسال الرمز',
                ),
              ),
              TextButton(
                onPressed: _busy ? null : () => setState(() => _sent = false),
                child: const Text('تغيير البريد'),
              ),
            ],
            if (_error != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(_error!, style: const TextStyle(color: Colors.red, height: 1.6)),
            ],
            if (_info != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(_info!, style: const TextStyle(height: 1.6)),
            ],
          ],
        ),
      ),
    );
  }
}
