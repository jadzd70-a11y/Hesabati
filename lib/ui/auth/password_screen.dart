import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../crypto/keyring.dart';
import '../../data/opaque_account_service.dart';
import '../../data/password_flow.dart';

/// شاشة كلمة المرور: إنشاء (مع عرض مفتاح الاسترجاع مرة واحدة) أو فتح.
///
/// لا تُرسل كلمة المرور إلى أي مكان. مفتاح الاسترجاع يُعرض مرة واحدة فقط
/// ولا يُخزَّن نصاً في أي مكان.
class PasswordScreen extends StatefulWidget {
  final String userId;
  final WrappedKeySet? existing;

  /// عند الإنشاء الناجح تُمرَّر النتيجة للأب (للحفظ في keyrings محلياً/سحابياً).
  final void Function(WrappedKeySet keys, String recoveryKeyText)? onCreated;

  /// عند تمريره: التسجيل والدخول يمرّان عبر OPAQUE الحقيقي (Rust/FFI + الخادم)،
  /// ولا تُفتح MK إلا بعد أن يقبل الخادم KE3.
  final OpaqueAccountService? service;

  /// يُنادى فقط بعد فتح MK بنجاح (أي بعد مصادقة الخادم) — دليل للاختبارات.
  final void Function(Uint8List masterKey)? onUnlocked;

  const PasswordScreen({
    super.key,
    required this.userId,
    this.existing,
    this.onCreated,
    this.service,
    this.onUnlocked,
  });

  @override
  State<PasswordScreen> createState() => _PasswordScreenState();
}

class _PasswordScreenState extends State<PasswordScreen> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  bool get _isCreate => widget.existing == null;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() => _error = null);
    final password = _password.text;
    if (_isCreate && password != _confirm.text) {
      setState(() => _error = 'كلمتا المرور غير متطابقتين');
      return;
    }
    final rule = PasswordFlow.validatePassword(password);
    if (rule != null) {
      setState(() => _error = rule);
      return;
    }
    setState(() => _busy = true);
    try {
      if (widget.service != null) {
        await _submitRemote(password);
        return;
      }
      if (_isCreate) {
        final created = PasswordFlow.enroll(password: password, userId: widget.userId);
        widget.onCreated?.call(created.keys, created.recoveryKeyText);
        if (!mounted) return;
        await _showRecoveryKey(created.recoveryKeyText);
        if (!mounted) return;
        Navigator.of(context).pop(true);
      } else {
        final ok = PasswordFlow.tryOpen(
          keys: widget.existing!,
          password: password,
          userId: widget.userId,
        );
        if (!mounted) return;
        if (ok == null) {
          setState(() => _error = 'كلمة المرور غير صحيحة');
        } else {
          Navigator.of(context).pop(true);
        }
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'تعذّر إتمام العملية');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// المسار الحقيقي: OPAQUE أولاً، ثم MK. لا فتح قبل موافقة الخادم.
  Future<void> _submitRemote(String password) async {
    final service = widget.service!;
    try {
      if (_isCreate) {
        final created = await service.createAccount(user: widget.userId, password: password);
        widget.onCreated?.call(created.keys, created.recoveryKeyText);
        if (!mounted) return;
        await _showRecoveryKey(created.recoveryKeyText);
        if (!mounted) return;
        Navigator.of(context).pop(true);
      } else {
        final mk = await service.signIn(
          user: widget.userId,
          password: password,
          keys: widget.existing!,
        );
        widget.onUnlocked?.call(mk);
        if (!mounted) return;
        Navigator.of(context).pop(true);
      }
    } on OpaqueAuthError catch (e) {
      if (!mounted) return;
      setState(() => _error = switch (e.code) {
            'wrong_password' || 'credentials_rejected' || 'mk_unwrap_failed' =>
              'كلمة المرور غير صحيحة',
            'rate_limited' => 'محاولات كثيرة — انتظر قليلاً',
            'flow_used' => 'انتهت صلاحية المحاولة — أعد الدخول',
            _ => 'تعذّر إتمام العملية',
          });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showRecoveryKey(String text) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('مفتاح الاسترجاع — اكتبه الآن'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'هذا المفتاح يُعرض مرة واحدة فقط. بدونه، ومع نسيان كلمة المرور، '
              'لا يمكن استرجاع بياناتك المشفّرة. لا تشاركه مع أحد.',
              style: TextStyle(fontSize: 12.5, height: 1.5),
            ),
            const SizedBox(height: 12),
            SelectableText(
              text,
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.1,
                color: kEmeraldDark,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('كتبته في مكان آمن'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_isCreate ? 'تعيين كلمة مرور' : 'الدخول بكلمة المرور'),
        backgroundColor: kEmeraldDark,
        foregroundColor: Colors.white,
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _isCreate
                    ? 'كلمة مرور قوية تحمي مفتاح التشفير الرئيسي (MK). '
                        'تُستخدم للدخول من أي جهاز، ولا تُرسل إلى أي خادم.'
                    : 'أدخل كلمة المرور لفتح مفتاح التشفير الرئيسي على هذا الجهاز.',
                style: const TextStyle(fontSize: 13, height: 1.6, color: kMuted),
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _password,
                obscureText: _obscure,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: 'كلمة المرور',
                  prefixIcon: const Icon(Icons.lock_rounded, color: kEmerald),
                  suffixIcon: IconButton(
                    icon: Icon(_obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              if (_isCreate) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: _confirm,
                  obscureText: _obscure,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                    labelText: 'تأكيد كلمة المرور',
                    prefixIcon: Icon(Icons.lock_outline_rounded, color: kEmerald),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: kBad, fontWeight: FontWeight.w700, fontSize: 12.5),
                ),
              ],
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: _busy ? null : _submit,
                icon: const Icon(Icons.key_rounded),
                label: Text(_busy ? 'جارٍ العمل…' : (_isCreate ? 'إنشاء وحماية MK' : 'فتح')),
                style: ElevatedButton.styleFrom(
                  backgroundColor: kGold,
                  foregroundColor: kEmeraldDark,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
