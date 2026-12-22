import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/auth_repository.dart';
import '../../sync/account_service.dart';
import '../../sync/auth_callback.dart';
import '../../sync/http_transport.dart';
import '../../sync/sync_coordinator.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';

/// إنشاء حساب جديد: الاسم + البريد + الكود السري (وتأكيده).
///
/// لا PIN ولا مفتاح استرداد في الواجهة؛ مفتاح الاسترداد يُعرض **مرة واحدة**
/// بعد نجاح الإنشاء كضمانة لاستعادة البيانات لو نُسي الكود السري.
class EmailRegisterScreen extends StatefulWidget {
  const EmailRegisterScreen({
    super.key,
    required this.auth,
    required this.onAuthenticated,
    this.config = SupabaseConfig.fromEnvironment,
  });

  final AuthRepository auth;
  final Future<void> Function(HesabatiAccount account) onAuthenticated;
  final SupabaseConfig config;

  @override
  State<EmailRegisterScreen> createState() => _EmailRegisterScreenState();
}

class _EmailRegisterScreenState extends State<EmailRegisterScreen> {
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  bool _busy = false;
  bool _obscure = true;
  String? _error;
  String? _recoveryKey;
  String? _info;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final name = _name.text.trim();
    final email = _email.text.trim().toLowerCase();
    final password = _password.text;

    String? invalid;
    if (name.isEmpty) {
      invalid = 'الاسم الكامل مطلوب';
    } else if (!email.contains('@') || email.length < 5) {
      invalid = 'بريد إلكتروني غير صالح';
    } else if (password.length < 8) {
      invalid = 'الكود السري 8 أحرف على الأقل';
    } else if (password != _confirm.text) {
      invalid = 'الكودان غير متطابقين';
    }
    if (invalid != null) {
      setState(() => _error = invalid);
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

      // ملف محلي بسيط لمسار البيانات (لا PIN في الواجهة).
      var local = await widget.auth.findByEmail(email);
      if (local == null) {
        final created = await widget.auth.registerWithEmail(
          name: name,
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
      final result = await cloud.registerWithEmailPassword(
        email: email,
        password: password,
        fullName: name,
        deviceName: 'هاتف',
        emailRedirectTo: kAuthCallbackUri,
      );

      if (result.needsEmailConfirmation) {
        if (!mounted) return;
        setState(() {
          _busy = false;
          _info = 'تم إنشاء الحساب. افتح بريدك واضغط رابط التأكيد، ثم سجّل '
              'الدخول بالبريد والكود السري.';
        });
        return;
      }

      final session = result.session!;
      await widget.auth.openSessionFor(local.id);
      await widget.auth.bindCloudLink(
        accountId: local.id,
        cloudUserId: session.userId,
        cloudLoginEmail: session.email,
      );

      coordinator = SyncCoordinator(service: service, account: session, rest: rest);
      await coordinator.syncNow();

      if (!mounted) return;
      setState(() {
        _busy = false;
        _recoveryKey = result.recoveryKey;
        _info = 'تم إنشاء حسابك. البيانات تبدأ بالمزامنة الآن.';
      });
    } on AccountException catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = e.message;
      });
    } on HttpTransportException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.isOffline
              ? 'لا يوجد اتصال بالإنترنت. لم يتغيّر شيء.'
              : friendlyAuthError(e);
        });
      }
    } catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = 'تعذّر إنشاء الحساب: $e';
      });
    } finally {
      coordinator?.dispose();
      await service?.close();
    }
  }

  /// إعادة إرسال رابط تأكيد البريد — للحالة التي يطلب فيها المشروع التأكيد.
  Future<void> _resendConfirmation() async {
    final email = _email.text.trim().toLowerCase();
    if (!email.contains('@')) {
      setState(() => _error = 'بريد إلكتروني غير صالح');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final rest = SupabaseRestClient(config: widget.config);
    try {
      await rest.resendConfirmation(email: email);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _info = 'أُعيد إرسال رابط التأكيد إلى $email. تحقّق من بريدك.';
      });
    } on HttpTransportException catch (e) {
      if (mounted) setState(() {
        _busy = false;
        _error = friendlyAuthError(e);
      });
    }
  }

  Future<void> _continue() async {
    final local = await widget.auth.findByEmail(_email.text.trim());
    if (local == null) return;
    if (!mounted) return;
    await widget.onAuthenticated(local);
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
              'إنشاء حساب جديد',
              textAlign: TextAlign.center,
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 18, color: kEmeraldDark),
            ),
            const SizedBox(height: 4),
            const Text(
              'حساب واحد يعمل على كل هواتفك',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, color: kMuted),
            ),
            const SizedBox(height: 16),
            if (_recoveryKey == null) ...<Widget>[
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'الاسم الكامل'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'البريد الإلكتروني'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _password,
                obscureText: _obscure,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: 'الكود السري (8 أحرف على الأقل)',
                  suffixIcon: IconButton(
                    icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _confirm,
                obscureText: true,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(labelText: 'تأكيد الكود السري'),
              ),
              const SizedBox(height: 16),
              if (_error != null) ...<Widget>[
                Text(_error!, style: const TextStyle(color: Colors.red, height: 1.6)),
                const SizedBox(height: 10),
              ],
              PrimaryButton(
                label: _busy ? '…' : 'إنشاء الحساب',
                icon: Icons.person_add_alt_1_rounded,
                onPressed: _busy ? null : _submit,
              ),
            ] else ...<Widget>[
              const Text(
                'احفظ مفتاح الاسترداد — يُعرض مرة واحدة فقط',
                style: TextStyle(fontWeight: FontWeight.w800, color: kEmeraldDark),
              ),
              const SizedBox(height: 6),
              const Text(
                'هو ضمانتك الوحيدة لاستعادة بياناتك المشفّرة لو نسيت الكود السري '
                'على جهاز جديد. لا يُطلب منك في الدخول العادي.',
                style: TextStyle(fontSize: 12, height: 1.6),
              ),
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F8E9),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFC5E1A5)),
                ),
                child: SelectableText(
                  _recoveryKey!,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: _recoveryKey!));
                  if (!mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('تم نسخ مفتاح الاسترداد')),
                  );
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('نسخ المفتاح'),
              ),
              const SizedBox(height: 8),
              PrimaryButton(
                label: 'حفظته — متابعة',
                icon: Icons.check_rounded,
                onPressed: _continue,
              ),
            ],
            if (_info != null) ...<Widget>[
              const SizedBox(height: 12),
              Text(_info!, style: const TextStyle(height: 1.6)),
              if (_recoveryKey == null) ...<Widget>[
                TextButton(
                  onPressed: _busy ? null : _resendConfirmation,
                  child: const Text('إعادة إرسال رابط التأكيد'),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('رجوع إلى تسجيل الدخول'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
