import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/auth_repository.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';
import 'cloud_restore_screen.dart';
import 'recover_screen.dart';
import 'password_screen.dart';
import 'register_screen.dart';

/// تسجيل الدخول — رقم الهاتف + الرمز السري
class LoginScreen extends StatefulWidget {
  final AuthRepository auth;
  final Future<void> Function(HesabatiAccount account) onAuthenticated;
  const LoginScreen({super.key, required this.auth, required this.onAuthenticated});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  static const String _kRegisterSuccessMsg = 'تم إنشاء حسابك بنجاح، يمكنك الآن تسجيل الدخول';

  final _phone = TextEditingController();
  final _pin = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;
  String? _successMessage;

  @override
  void dispose() {
    _phone.dispose();
    _pin.dispose();
    super.dispose();
  }

  Future<void> _openRegister() async {
    final created = await Navigator.of(context).push<HesabatiAccount>(
      MaterialPageRoute(
        builder: (_) => RegisterScreen(
          auth: widget.auth,
          onAuthenticated: widget.onAuthenticated,
        ),
      ),
    );
    if (created != null && mounted) {
      setState(() {
        _phone.text = created.phone;
        _pin.clear();
        _error = null;
        _successMessage = _kRegisterSuccessMsg;
      });
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.auth.login(phone: _phone.text, pin: _pin.text);
      if (!mounted) return;
      if (result.ok && result.account != null) {
        await widget.onAuthenticated(result.account!);
        return;
      }
      setState(() {
        _busy = false;
        _error = switch (result.errorCode) {
          AuthErrorCode.invalidPhone => S.invalidPhone,
          AuthErrorCode.notFound => S.accountNotFoundLocal,
          AuthErrorCode.wrongPin => S.wrongPinRetry,
          AuthErrorCode.locked => S.lockedOut,
          AuthErrorCode.legacyAccountLocked => S.legacyAccountLockedMsg,
          _ => S.errorGeneric,
        };
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = S.errorGeneric;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AuthScaffold(
      card: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: kWhite,
          borderRadius: BorderRadius.circular(24),
          boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 30, offset: Offset(0, 14))],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              S.welcomeBack,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17, color: kEmeraldDark),
            ),
            if (_successMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: kEmerald.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: kEmerald.withValues(alpha: 0.40)),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.check_circle_rounded, color: kEmerald, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _successMessage!,
                        style: const TextStyle(
                          color: kEmeraldDark,
                          fontWeight: FontWeight.w700,
                          fontSize: 12.5,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 16),
            TextField(
              controller: _phone,
              inputFormatters: const [westernDigitsInputFormatter],
              keyboardType: TextInputType.phone,
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.start,
              decoration: InputDecoration(
                labelText: S.phoneLabel,
                hintText: S.phoneHint,
                prefixIcon: const Icon(Icons.phone_iphone_rounded, color: kEmerald),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pin,
              inputFormatters: const [westernDigitsInputFormatter],
              obscureText: _obscure,
              keyboardType: TextInputType.number,
              textDirection: TextDirection.ltr,
              maxLength: 12,
              decoration: InputDecoration(
                labelText: S.pinLabel,
                hintText: S.pinHint,
                counterText: '',
                prefixIcon: const Icon(Icons.lock_rounded, color: kEmerald),
                suffixIcon: IconButton(
                  icon: Icon(_obscure ? Icons.visibility_off_rounded : Icons.visibility_rounded, color: kMuted),
                  onPressed: () => setState(() => _obscure = !_obscure),
                ),
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 4),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: kBad, fontWeight: FontWeight.w700, fontSize: 12.5),
              ),
            ],
            const SizedBox(height: 10),
            PrimaryButton(
              label: S.login,
              icon: Icons.login_rounded,
              gold: true,
              onPressed: _busy ? null : _submit,
            ),
            const SizedBox(height: 4),
            const SizedBox(height: 6),
            // المسار البسيط: حساب Hesabati برقم الهاتف وكلمة المرور (هاتف جديد).
            SecondaryButton(
              label: 'لدي حساب Hesabati — دخول برقم الهاتف',
              icon: Icons.cloud_sync_rounded,
              onPressed: _busy
                  ? null
                  : () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => CloudRestoreScreen(
                            auth: widget.auth,
                            onAuthenticated: widget.onAuthenticated,
                          ),
                        ),
                      ),
            ),
            const SizedBox(height: 6),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => RecoverScreen(auth: widget.auth, initialPhone: _phone.text),
                    ),
                  ),
                  child: Text(S.recoverAccountLink, style: const TextStyle(color: kEmerald, fontWeight: FontWeight.w700, fontSize: 12.5)),
                ),
                TextButton(
                  onPressed: _openRegister,
                  child: Text(S.createAccount, style: const TextStyle(color: kEmerald, fontWeight: FontWeight.w700, fontSize: 12.5)),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => PasswordScreen(
                        userId: _phone.text.trim().isEmpty ? 'local' : 'phone-${_phone.text.trim()}',
                      ),
                    ),
                  ),
                  child: const Text(
                    'تعيين كلمة مرور',
                    style: TextStyle(color: kEmerald, fontWeight: FontWeight.w700, fontSize: 12.5),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
