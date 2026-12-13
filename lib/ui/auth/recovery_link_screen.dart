import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/auth_repository.dart';
import '../../sync/account_service.dart';
import '../../sync/http_transport.dart';
import '../../sync/sync_coordinator.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';

/// الشاشة التي تُفتح من رابط الاسترجاع (Deep Link): كود سري جديد فقط.
///
/// لا تُغيّر أي شيء قبل التأكد من القدرة على فتح المفتاح الرئيسي:
/// - على الجهاز نفسه: يُفتح بغلاف الجهاز بلا أي إدخال إضافي.
/// - على جهاز جديد: يلزم **مفتاح الاسترداد**، ويُوضَّح ذلك صراحةً.
/// أي فشل = لا تغيير في الكود ولا في المفاتيح ولا في البيانات.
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
  final _recovery = TextEditingController();

  bool _busy = false;
  bool _obscure = true;
  bool _needsRecoveryKey = false;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    _recovery.dispose();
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
    SyncCoordinator? coordinator;
    try {
      rest = SupabaseRestClient(config: widget.config);
      final email = widget.session.email.trim().toLowerCase();

      // ملف محلي (يعزل بيانات هذا الجهاز) بلا طلب PIN.
      var local = email.isEmpty ? null : await widget.auth.findByEmail(email);
      if (local == null && email.isNotEmpty) {
        final created = await widget.auth.registerWithEmail(
          name: email.split('@').first,
          email: email,
          pin: '${DateTime.now().microsecondsSinceEpoch % 900000 + 100000}',
        );
        local = created.account;
      }
      if (local == null) {
        throw const AccountException(
          'تعذّر تهيئة الملف المحلي على هذا الهاتف. لم يتغيّر شيء.',
        );
      }

      service = DatabaseService(widget.auth.ledgerPathFor(local.id));
      final cloud = AccountService(rest: rest, db: service);
      final session = await cloud.completeRecoveryWithSession(
        auth: widget.session,
        newPassword: password,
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
      try {
        await coordinator.syncNow();
      } catch (_) {
        // المزامنة تعود تلقائياً داخل التطبيق.
      }

      if (!mounted) return;
      await widget.onAuthenticated(local);
    } on AccountException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
        if (e.message.contains('مفتاح الاسترداد')) _needsRecoveryKey = true;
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
      coordinator?.dispose();
      await service?.close();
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
            const SizedBox(height: 12),
            TextField(
              controller: _recovery,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: _needsRecoveryKey
                    ? 'مفتاح الاسترداد (مطلوب على هذا الجهاز)'
                    : 'مفتاح الاسترداد (إن كنت على هاتف جديد)',
                helperText: _needsRecoveryKey
                    ? 'بدونه لا يمكن فتح بياناتك المشفّرة — لم يتغيّر شيء بعد'
                    : 'اختياري إن كان هذا هو هاتفك نفسه',
                helperMaxLines: 2,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'لن نغيّر كودك ولا نمسح أو نستبدل أي مفتاح قبل التأكد من فتح '
              'مفتاح التشفير الخاص بك. عند الفشل يبقى كل شيء كما هو.',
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
