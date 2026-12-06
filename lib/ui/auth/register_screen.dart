import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/auth_repository.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';

/// إنشاء حساب جديد — الاسم ورقم الهاتف والرمز السري
class RegisterScreen extends StatefulWidget {
  final AuthRepository auth;
  final Future<void> Function(HesabatiAccount account) onAuthenticated;
  const RegisterScreen({super.key, required this.auth, required this.onAuthenticated});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _pin = TextEditingController();
  final _confirm = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _pin.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    if (_pin.text != _confirm.text) {
      setState(() {
        _busy = false;
        _error = S.pinMismatch;
      });
      return;
    }
    try {
      final result = await widget.auth.register(
        name: _name.text,
        phone: _phone.text,
        pin: _pin.text,
        autoLogin: false,
      );
      if (!mounted) return;
      if (result.ok && result.account != null) {
        // العودة مباشرةً إلى صفحة تسجيل الدخول بعد التحقق الفعلي من حفظ الحساب
        Navigator.of(context).pop<HesabatiAccount>(result.account!);
        return;
      }
      setState(() {
        _busy = false;
        _error = switch (result.errorCode) {
          AuthErrorCode.nameRequired => S.nameRequired,
          AuthErrorCode.invalidPhone => S.invalidPhone,
          AuthErrorCode.phoneTaken => S.phoneTaken,
          AuthErrorCode.pinTooShort => S.pinTooShort,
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
      onBack: () => Navigator.of(context).pop(),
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
              S.registerTitle,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17, color: kEmeraldDark),
            ),
            const SizedBox(height: 4),
            Text(
              S.registerSubtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11.5, color: kMuted),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _name,
              textCapitalization: TextCapitalization.words,
              decoration: InputDecoration(
                labelText: S.nameLabel,
                hintText: S.nameHint,
                prefixIcon: const Icon(Icons.person_rounded, color: kEmerald),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _phone,
              inputFormatters: const [westernDigitsInputFormatter],
              keyboardType: TextInputType.phone,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: S.phoneLabel,
                hintText: S.phoneHint,
                prefixIcon: const Icon(Icons.phone_iphone_rounded, color: kEmerald),
              ),
            ),
            const SizedBox(height: 10),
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
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _confirm,
              inputFormatters: const [westernDigitsInputFormatter],
              obscureText: true,
              keyboardType: TextInputType.number,
              textDirection: TextDirection.ltr,
              maxLength: 12,
              decoration: InputDecoration(
                labelText: S.confirmPin,
                counterText: '',
                prefixIcon: const Icon(Icons.lock_outline_rounded, color: kEmerald),
              ),
              onSubmitted: (_) => _submit(),
            ),
            if (_error != null) ...[
              const SizedBox(height: 2),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: kBad, fontWeight: FontWeight.w700, fontSize: 12.5),
              ),
            ],
            const SizedBox(height: 8),
            PrimaryButton(label: S.register, icon: Icons.person_add_rounded, onPressed: _busy ? null : _submit),
          ],
        ),
      ),
    );
  }
}
