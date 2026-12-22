import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../sync/account_service.dart';
import '../../sync/http_transport.dart';
import '../widgets_qr.dart';

/// التحقق الثنائي (TOTP) — اختياري، ولا يُطلب عند كل فتح للتطبيق.
///
/// - التفعيل: يُعرض رمز QR + المفتاح السري (إدخال يدوي)، ثم رمز التأكيد.
/// - التعطيل: يتطلب رمزاً صحيحاً (يرفع الجلسة إلى AAL2 على الخادم).
/// - لا يُمسّ أي مفتاح تشفير هنا: عملية حسابية على الخادم فقط.
class TotpScreen extends StatefulWidget {
  const TotpScreen({
    super.key,
    required this.account,
    required this.session,
  });

  final AccountService account;
  final AccountSession session;

  @override
  State<TotpScreen> createState() => _TotpScreenState();
}

class _TotpScreenState extends State<TotpScreen> {
  final _code = TextEditingController();

  bool _busy = true;
  String? _error;
  String? _info;
  List<Map<String, Object?>> _factors = const <Map<String, Object?>>[];
  TotpEnrollment? _pending;
  late AccountSession _session = widget.session;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final factors = await widget.account.verifiedTotpFactors(
        SupabaseSession(
          accessToken: _session.accessToken,
          refreshToken: '',
          userId: _session.userId,
          email: _session.email,
        ),
      );
      if (!mounted) return;
      setState(() {
        _factors = factors;
        _busy = false;
      });
    } on HttpTransportException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.isOffline
            ? 'لا يوجد اتصال — لم يتغيّر شيء.'
            : 'تعذّر قراءة حالة التحقق (${e.statusCode}).';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'تعذّر قراءة حالة التحقق: $e';
      });
    }
  }

  bool get _enabled => _factors.isNotEmpty;

  Future<void> _startEnroll() async {
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      final enrollment = await widget.account.enrollTotp(
        _session,
        friendlyName: 'هاتف Hesabati',
      );
      if (!mounted) return;
      setState(() {
        _pending = enrollment;
        _busy = false;
      });
    } on HttpTransportException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.isOffline
            ? 'لا يوجد اتصال — لم يتغيّر شيء.'
            : 'تعذّر بدء التفعيل (${e.statusCode}).';
      });
    } on AccountException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  Future<void> _confirm() async {
    final pending = _pending;
    if (pending == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final updated = await widget.account.confirmTotp(
        _session,
        factorId: pending.factorId,
        code: _code.text,
      );
      if (!mounted) return;
      setState(() {
        _session = updated;
        _pending = null;
        _info = 'تم تفعيل التحقق الثنائي على هذا الحساب. هذا الجهاز موثوق '
            'ولن يُطلب الرمز عند فتح التطبيق.';
        _busy = false;
        _code.clear();
      });
      await _load();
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
            ? 'لا يوجد اتصال — لم يتغيّر شيء.'
            : 'تعذّر تأكيد الرمز (${e.statusCode}).';
      });
    }
  }

  Future<void> _disable() async {
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      final updated = await widget.account.disableTotp(
        _session,
        code: _code.text,
      );
      if (!mounted) return;
      setState(() {
        _session = updated;
        _factors = const <Map<String, Object?>>[];
        _info = 'تم تعطيل التحقق الثنائي. مفتاح الاستعادة يبقى كما هو.';
        _busy = false;
        _code.clear();
      });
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
            ? 'لا يوجد اتصال — لم يتغيّر شيء.'
            : 'تعذّر تعطيل التحقق (${e.statusCode}).';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope<AccountSession>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) Navigator.of(context).pop(_session);
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('التحقق الثنائي (TOTP)')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: <Widget>[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      _enabled
                          ? 'الحالة: مفعّل ✓'
                          : 'الحالة: غير مفعّل',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: _enabled ? Colors.green.shade700 : null,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _enabled
                          ? 'عند الدخول من جهاز جديد يُطلب رمز من تطبيق المصادقة. '
                              'على هذا الجهاز لن يُطلب الرمز عند كل فتح.'
                          : 'التحقق الثنائي اختياري: يمنع الدخول من جهاز جديد '
                              'لمن يعرف رقمك وكلمة مرورك فقط. لا يُطلب عند كل فتح للتطبيق.',
                      style: theme.textTheme.bodySmall,
                    ),
                    if (_busy) ...<Widget>[
                      const SizedBox(height: 12),
                      const LinearProgressIndicator(),
                    ],
                    if (_error != null) ...<Widget>[
                      const SizedBox(height: 12),
                      Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                    ],
                    if (_info != null) ...<Widget>[
                      const SizedBox(height: 12),
                      Text(_info!, style: const TextStyle(height: 1.6)),
                    ],
                  ],
                ),
              ),
            ),
            if (_pending != null) _enrollCard(theme),
            if (!_enabled && _pending == null) ...<Widget>[
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _startEnroll,
                icon: const Icon(Icons.shield_outlined),
                label: const Text('تفعيل التحقق الثنائي'),
              ),
            ],
            if (_enabled && _pending == null) ...<Widget>[
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      const Text(
                        'لتعطيل التحقق: أدخل الرمز الحالي من تطبيق المصادقة.',
                        style: TextStyle(fontSize: 12.5, height: 1.6),
                      ),
                      const SizedBox(height: 8),
                      _codeField(),
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _disable,
                        icon: const Icon(Icons.lock_open_rounded),
                        label: const Text('تعطيل التحقق الثنائي'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            const Text(
              'مسار الطوارئ: إن فقدت تطبيق المصادقة، يمكنك الدخول من شاشة '
              '«لدي حساب Hesabati» باستخدام رقمك + كلمة المرور + مفتاح الاستعادة. '
              'ثم من هنا: فعّل مصادقة جديدة على تطبيق جديد وأزل القديمة.',
              style: TextStyle(fontSize: 12, height: 1.7),
            ),
          ],
        ),
      ),
    );
  }

  Widget _codeField() {
    return TextField(
      controller: _code,
      keyboardType: TextInputType.number,
      inputFormatters: <TextInputFormatter>[
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(6),
      ],
      textDirection: TextDirection.ltr,
      decoration: const InputDecoration(
        labelText: 'الرمز (6 أرقام)',
        counterText: '',
      ),
    );
  }

  Widget _enrollCard(ThemeData theme) {
    final pending = _pending!;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Text(
              '1) امسح الرمز بتطبيق المصادقة (Google Authenticator / Aegis…)',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 12),
            Center(child: QrView(data: pending.uri, size: 210)),
            const SizedBox(height: 12),
            const Text(
              'أو أدخل هذا المفتاح يدوياً (احتياطي):',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 6),
            SelectableText(
              _grouped(pending.secret),
              textDirection: TextDirection.ltr,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 15,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 6),
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: pending.secret));
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('تم نسخ المفتاح')),
                );
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('نسخ المفتاح'),
            ),
            const Divider(height: 24),
            const Text(
              '2) بعد إضافة الحساب في التطبيق، أدخل الرمز الظاهر الآن:',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            _codeField(),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: _busy ? null : _confirm,
              child: const Text('تأكيد وتفعيل'),
            ),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                        _pending = null;
                        _code.clear();
                        _error = null;
                      }),
              child: const Text('إلغاء'),
            ),
          ],
        ),
      ),
    );
  }

  /// تجميع المفتاح في مجموعات من 4 لتسهيل الكتابة اليدوية.
  static String _grouped(String secret) {
    final buffer = StringBuffer();
    for (var i = 0; i < secret.length; i += 4) {
      if (i > 0) buffer.write(' ');
      buffer.write(secret.substring(i, (i + 4).clamp(0, secret.length)));
    }
    return buffer.toString();
  }
}
