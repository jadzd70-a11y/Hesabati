import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/auth_repository.dart';
import '../../sync/account_service.dart';
import '../../sync/http_transport.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';

/// الشاشة التي تُفتح من رابط الاسترجاع (Deep Link): كود سري جديد فقط.
///
/// الشاشة ثلاثة عناصر فقط: كلمة مرور جديدة، تأكيدها، وزر الحفظ.
/// لا حقل مفتاح استرداد هنا إطلاقاً.
///
/// يُفتح المفتاح الرئيسي بغلاف **هذا الجهاز** (سرّ الجهاز داخل قاعدة مشفّرة
/// بمفتاح Android Keystore)، ثم يُعاد لفّه بالكود الجديد. أي فشل ⇒ توقف كامل:
/// لا تغيير في الكود، ولا مفتاح جديد، ولا مساس بأي بيان.
class RecoveryLinkScreen extends StatefulWidget {
  const RecoveryLinkScreen({
    super.key,
    required this.auth,
    required this.session,
    required this.onAuthenticated,
    required this.onCancel,
    this.config = SupabaseConfig.fromEnvironment,
  });

  final AuthRepository auth;
  final SupabaseSession session;
  final Future<void> Function(HesabatiAccount account) onAuthenticated;
  final VoidCallback onCancel;
  final SupabaseConfig config;

  @override
  State<RecoveryLinkScreen> createState() => _RecoveryLinkScreenState();
}

class _RecoveryLinkScreenState extends State<RecoveryLinkScreen> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();

  bool _busy = false;
  bool _obscure = true;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    final password = _password.text;
    String? invalid;
    if (password.length < 8) {
      invalid = 'الكود السري الجديد 8 أحرف على الأقل';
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
    });

    SupabaseRestClient? rest;
    DatabaseService? service;
    var ok = false;
    try {
      rest = SupabaseRestClient(config: widget.config);
      final email = widget.session.email.trim().toLowerCase();

      // لا إنشاء أي ملف/حساب جديد: نستعمل الملف المحلي القائم نفسه (نفس
      // قاعدة البيانات = نفس بيانات المحل/البيت/البنك/المدخرات).
      final local = email.isEmpty ? null : await widget.auth.findByEmail(email);
      if (local == null) {
        throw const AccountException(
          'لا يوجد على هذا الهاتف ملف محلي بهذا البريد، لذلك لم نغيّر كودك '
          'ولم نمسّ أي بيانات. أكمل من الهاتف الذي تستعمله عادةً (بياناتك '
          'محفوظة عليه)، أو استعد نسختك الاحتياطية أولاً.',
        );
      }

      service = DatabaseService(widget.auth.ledgerPathFor(local.id));
      final cloud = AccountService(rest: rest, db: service);

      // الفتح بغلاف هذا الجهاز ثم إعادة لفّ **نفس** المفتاح بالكود الجديد.
      final session = await cloud.completeRecoveryWithSession(
        auth: widget.session,
        newPassword: password,
        deviceName: 'هاتف',
      );

      await widget.auth.openSessionFor(local.id);
      await widget.auth.bindCloudLink(
        accountId: local.id,
        cloudUserId: session.userId,
        cloudLoginEmail: session.email,
      );

      if (!mounted) return;
      ok = true;
      // _AuthGate يفتح نفس القاعدة ويبدأ المزامنة تلقائياً.
      await widget.onAuthenticated(local);
    } on AccountException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    } on HttpTransportException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.isOffline
            ? 'لا يوجد اتصال بالإنترنت. لم يتغيّر شيء.'
            : friendlyAuthError(e);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'تعذّر إتمام الاسترجاع: $e';
      });
    } finally {
      // لا نُغلق القاعدة بعد النجاح: التطبيق صار يستعملها.
      if (!ok) await service?.close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final email = widget.session.email;
    return AuthScaffold(
      onBack: widget.onCancel,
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
              'كود سري جديد',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 18,
                color: kEmeraldDark,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              email.isEmpty ? 'تم التحقق من رابطك' : 'تم التحقق من رابط $email',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11.5, color: kMuted),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _password,
              obscureText: _obscure,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: 'كلمة المرور الجديدة',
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
              decoration: const InputDecoration(
                labelText: 'تأكيد كلمة المرور الجديدة',
              ),
            ),
            const SizedBox(height: 10),
            const Text(
              'سنستعمل مفتاح التشفير المحفوظ على هذا الهاتف لإعادة لفّ نفس '
              'المفتاح بكودك الجديد. لا نُنشئ مفتاحاً جديداً ولا نمسح أي بيانات، '
              'وإن تعذّر الفتح يتوقف كل شيء ويبقى كودك القديم صالحاً.',
              style: TextStyle(fontSize: 11, height: 1.6, color: kMuted),
            ),
            const SizedBox(height: 14),
            if (_error != null) ...<Widget>[
              Text(_error!, style: const TextStyle(color: Colors.red, height: 1.6)),
              const SizedBox(height: 10),
            ],
            PrimaryButton(
              label: _busy ? '…' : 'حفظ كلمة المرور',
              icon: Icons.lock_reset_rounded,
              onPressed: _busy ? null : _save,
            ),
            TextButton(
              onPressed: _busy ? null : widget.onCancel,
              child: const Text('رجوع لتسجيل الدخول'),
            ),
          ],
        ),
      ),
    );
  }
}
