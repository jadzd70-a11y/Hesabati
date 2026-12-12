import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../sync/account_service.dart';

/// إنشاء حساب Hesabati برقم الهاتف + كلمة مرور (مثل فيسبوك).
///
/// - الهوية: رقم الهاتف (بريد تقني مشتق منه، لا يظهر للمستخدم).
/// - الدخول على أي هاتف جديد: الرقم + كلمة المرور — بلا مفتاح استرجاع.
/// - المفتاح الرئيسي (E2EE) يُغلَّف بكلمة المرور على الجهاز، ولا يصل للخادم.
/// - مفتاح الاسترجاع يبقى احتياطياً يُعرض مرة واحدة، وليس شرطاً للدخول.
class CloudPhoneAccountScreen extends StatefulWidget {
  const CloudPhoneAccountScreen({
    super.key,
    required this.account,
    required this.deviceName,
    this.firstSync,
  });

  final AccountService account;
  final String deviceName;

  /// لقطة أولى للمزامنة بعد التسجيل: «محمي» لا تُقال قبل أن تُرفع البيانات.
  final Future<String?> Function(AccountSession session)? firstSync;

  @override
  State<CloudPhoneAccountScreen> createState() => _CloudPhoneAccountScreenState();
}

class _CloudPhoneAccountScreenState extends State<CloudPhoneAccountScreen> {
  final TextEditingController _phone = TextEditingController();
  final TextEditingController _password = TextEditingController();
  final TextEditingController _password2 = TextEditingController();

  bool _busy = false;
  String? _error;
  String? _recoveryKey;
  AccountSession? _session;
  String? _syncState;

  @override
  void dispose() {
    _phone.dispose();
    _password.dispose();
    _password2.dispose();
    super.dispose();
  }

  String? _validate() {
    final digits = _phone.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length < 8) return 'رقم الهاتف غير مكتمل';
    if (_password.text.length < 8) return 'كلمة المرور 8 أحرف على الأقل';
    if (_password.text != _password2.text) return 'كلمتا المرور غير متطابقتين';
    return null;
  }

  Future<void> _create() async {
    final invalid = _validate();
    if (invalid != null) {
      setState(() => _error = invalid);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.account.registerWithPhonePassword(
        phone: _phone.text.trim(),
        password: _password.text,
        deviceName: widget.deviceName,
      );
      if (!mounted) return;
      setState(() {
        _session = result.session;
        _recoveryKey = result.recoveryKey;
        _busy = false;
        _syncState = 'جارٍ رفع بياناتك إلى السحابة…';
      });
      final syncMessage = await widget.firstSync?.call(result.session);
      if (!mounted) return;
      setState(() => _syncState = syncMessage ?? 'تم تسجيل جهازك في حسابك.');
    } on AccountException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'تعذّر إنشاء الحساب: $e';
        _busy = false;
      });
    }
  }

  Widget _keyCard(ThemeData theme) {
    final key = _recoveryKey!;
    return Card(
      color: theme.colorScheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text('مفتاح الاسترجاع — احفظه الآن',
                style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            const Text(
              'هذا المفتاح هو طريقك الوحيد لاستعادة بياناتك إذا ضاع الهاتف أو '
              'نسيت رمز PIN. لا يُخزَّن على أي خادم، ولا يمكن استخراجه لاحقاً.',
            ),
            const SizedBox(height: 12),
            SelectableText(
              key,
              textAlign: TextAlign.center,
              textDirection: TextDirection.ltr,
              style: theme.textTheme.titleLarge?.copyWith(
                fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                letterSpacing: 1.5,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: key));
                      if (!mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('نُسخ المفتاح')),
                      );
                    },
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('نسخ'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    onPressed: () {
                      if (!mounted) return;
                      Navigator.of(context).pop(_session);
                    },
                    child: const Text('حفظته، متابعة'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('حساب برقم الهاتف')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          if (_recoveryKey == null) ...<Widget>[
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const Text(
                      'حساب برقم الهاتف ورمز PIN يعطيك استرجاعاً مضموناً: '
                      'لو ضاع الهاتف أو نسيته، تستعيد كل شيء برقم الهاتف ومفتاح '
                      'الاسترجاع على أي هاتف جديد.',
                    ),
                    const SizedBox(height: 16),
                    TextField(
                      controller: _phone,
                      keyboardType: TextInputType.phone,
                      textDirection: TextDirection.ltr,
                      decoration: const InputDecoration(
                        labelText: 'رقم الهاتف',
                        hintText: '+2126XXXXXXXX',
                        helperText: 'لا يُرسل أي رمز SMS — الرقم مجرّد معرّف لحسابك',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _password,
                      obscureText: true,
                      textDirection: TextDirection.ltr,
                      decoration: const InputDecoration(
                        labelText: 'كلمة المرور (8 أحرف على الأقل)',
                        helperText: 'بها تدخل من أي هاتف جديد — لا تُرسل للخادم كبياناتك',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _password2,
                      obscureText: true,
                      textDirection: TextDirection.ltr,
                      decoration: const InputDecoration(labelText: 'تأكيد كلمة المرور'),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _busy ? null : _create,
                      child: Text(_busy ? '…' : 'إنشاء الحساب'),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'كلمة المرور تفتح مفاتيحك على جهازك فقط؛ الخادم لا يرى بياناتك. '
                      'بعد التسجيل ستظهر لك حالة «محمي» عند اكتمال أول رفع.',
                      style: theme.textTheme.bodySmall,
                    ),
                    if (_syncState != null) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(_syncState!, style: theme.textTheme.bodySmall),
                    ],
                  ],
                ),
              ),
            ),
          ],
          if (_recoveryKey != null) _keyCard(theme),
          if (_recoveryKey == null) ...[
            const SizedBox(height: 8),
            const Text(
              'ملاحظة أمان: لا يوجد تحقّق برسالة SMS بعد؛ ملكية الرقم تُثبت بكلمة '
              'المرور وحدها. اختر كلمة مرور قوية ولا تشاركها.',
              style: TextStyle(fontSize: 11, height: 1.6),
            ),
          ],
          if (_recoveryKey != null && _syncState != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_syncState!, style: theme.textTheme.bodyMedium),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!,
                  style: TextStyle(color: theme.colorScheme.error)),
            ),
        ],
      ),
    );
  }
}
