import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/auth_repository.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';

/// استعادة حساب قديم محمي — بلا شبكة وبلا OTP.
///
/// لا تُغيّر أي رمز تلقائياً: تكتب تجزئة جديدة فقط بعد كود إثبات ملكية
/// موقَّع ومقيَّد بالحساب والوقت ويُستعمل مرة واحدة.
class RecoverScreen extends StatefulWidget {
  final AuthRepository auth;
  final String? initialPhone;
  const RecoverScreen({super.key, required this.auth, this.initialPhone});

  @override
  State<RecoverScreen> createState() => _RecoverScreenState();
}

class _RecoverScreenState extends State<RecoverScreen> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  final _newPin = TextEditingController();
  final _confirmPin = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.initialPhone != null && widget.initialPhone!.isNotEmpty) {
      _phone.text = widget.initialPhone!;
    }
  }

  @override
  void dispose() {
    _phone.dispose();
    _code.dispose();
    _newPin.dispose();
    _confirmPin.dispose();
    super.dispose();
  }

  /// يعرض تقريراً محلياً للقراءة فقط: لا يفتح الحساب ولا يكتب شيئاً.
  Future<void> _showDiagnostics() async {
    final report = await widget.auth.localDiagnosticReport();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تقرير تشخيصي محلي'),
        content: SingleChildScrollView(
          child: SelectableText(
            report,
            style: const TextStyle(fontSize: 12.5, height: 1.6),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(S.close)),
        ],
      ),
    );
  }

  String _messageFor(ClaimStatus status) {
    switch (status) {
      case ClaimStatus.ok:
        return S.claimOk;
      case ClaimStatus.notFound:
        return S.accountNotFound;
      case ClaimStatus.notLegacy:
        return S.claimNotNeeded;
      case ClaimStatus.expired:
        return S.claimExpired;
      case ClaimStatus.proofUsed:
        return S.claimUsed;
      case ClaimStatus.pinTooShort:
        return S.claimPinTooShort;
      case ClaimStatus.invalidProof:
        return S.claimInvalid;
      case ClaimStatus.generic:
        return S.errorGeneric;
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_newPin.text != _confirmPin.text) {
        setState(() {
          _busy = false;
          _error = S.pinMismatch;
        });
        return;
      }
      final result = await widget.auth.claimLegacyAccount(
        phone: _phone.text,
        proofCode: _code.text,
        newPin: _newPin.text,
      );
      if (!mounted) return;
      if (result.ok) {
        await showHesabatiSuccessDialog(
          context,
          title: S.claimSuccessTitle,
          subtitle: S.claimOk,
        );
        if (!mounted) return;
        Navigator.of(context).pop();
        return;
      }
      setState(() {
        _busy = false;
        _error = _messageFor(result.status);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = S.errorGeneric;
      });
    }
  }

  Future<void> _showAccountRef() async {
    final ref = await widget.auth.accountRefForPhone(_phone.text);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(S.recoveryRefTitle, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
        content: Text(
          ref == null ? S.accountNotFound : '${S.recoveryRefBody}\n\n$ref',
          style: const TextStyle(fontSize: 13.5, height: 1.6),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: Text(S.close)),
        ],
      ),
    );
  }

  Widget _field(TextEditingController controller, String label, {bool obscure = false, TextInputType? type, int? maxLength}) {
    return TextField(
      controller: controller,
      obscureText: obscure,
      keyboardType: type ?? TextInputType.text,
      textDirection: type == null ? null : TextDirection.ltr,
      maxLength: maxLength,
      inputFormatters: type == null ? null : const [westernDigitsInputFormatter],
      decoration: InputDecoration(
        labelText: label,
        counterText: '',
        isDense: true,
      ),
    );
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
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.verified_user_rounded, color: kEmerald, size: 34),
              const SizedBox(height: 8),
              Text(
                S.recoveryTitle,
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17, color: kEmeraldDark),
              ),
              const SizedBox(height: 4),
              Center(
                child: TextButton.icon(
                  onPressed: _busy ? null : _showDiagnostics,
                  icon: const Icon(Icons.fact_check_outlined, size: 18, color: kEmerald),
                  label: const Text(
                    'تقرير تشخيصي (قراءة فقط)',
                    style: TextStyle(color: kEmerald, fontWeight: FontWeight.w700, fontSize: 12.5),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                S.recoveryIntro,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12.5, height: 1.6, color: kMuted),
              ),
              const SizedBox(height: 16),
              _field(_phone, S.phoneLabel, type: TextInputType.phone, maxLength: 15),
              const SizedBox(height: 10),
              _field(_code, S.recoveryCodeLabel),
              const SizedBox(height: 10),
              _field(_newPin, S.newPinLabel, obscure: true, type: TextInputType.number, maxLength: 12),
              const SizedBox(height: 10),
              _field(_confirmPin, S.confirmPin, obscure: true, type: TextInputType.number, maxLength: 12),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: kBad, fontWeight: FontWeight.w700, fontSize: 12.5, height: 1.5),
                ),
              ],
              const SizedBox(height: 14),
              PrimaryButton(
                label: S.recoverySubmit,
                icon: Icons.lock_open_rounded,
                gold: true,
                onPressed: _busy ? null : _submit,
              ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: _busy ? null : _showAccountRef,
                child: Text(
                  S.recoveryShowRef,
                  style: const TextStyle(color: kEmerald, fontWeight: FontWeight.w700, fontSize: 12.5),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
