import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../sync/account_service.dart';

/// إنشاء حساب برقم الهاتف + رمز PIN.
///
/// لماذا هذا المسار؟ لأنه المسار الوحيد الذي يمنح المستخدم **استرجاعاً حقيقياً**
/// لو نسي كلمة المرور أو غيّر هاتفه: الدخول لاحقاً ممكن برقم الهاتف + مفتاح
/// الاسترجاع وحدهما، بلا بريد ولا خادم بريد. المفتاح الرئيسي (E2EE) لا يغادر
/// الجهاز، والسحابة ترى مغلّفات مشفّرة فقط.
class CloudPhoneAccountScreen extends StatefulWidget {
  const CloudPhoneAccountScreen({
    super.key,
    required this.account,
    required this.deviceName,
  });

  final AccountService account;
  final String deviceName;

  @override
  State<CloudPhoneAccountScreen> createState() => _CloudPhoneAccountScreenState();
}

class _CloudPhoneAccountScreenState extends State<CloudPhoneAccountScreen> {
  final TextEditingController _phone = TextEditingController();
  final TextEditingController _pin = TextEditingController();
  final TextEditingController _pin2 = TextEditingController();

  bool _busy = false;
  String? _error;
  String? _recoveryKey;
  AccountSession? _session;
  bool _keySaved = false;

  @override
  void dispose() {
    _phone.dispose();
    _pin.dispose();
    _pin2.dispose();
    super.dispose();
  }

  String? _validate() {
    final digits = _phone.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length < 8) return 'رقم الهاتف غير مكتمل';
    if (_pin.text.length < 6) return 'رمز PIN يجب أن يكون 6 أرقام على الأقل';
    if (_pin.text != _pin2.text) return 'الرمزان غير متطابقين';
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
      final result = await widget.account.registerWithPhone(
        phone: _phone.text.trim(),
        pin: _pin.text,
        deviceName: widget.deviceName,
      );
      if (!mounted) return;
      setState(() {
        _session = result.session;
        _recoveryKey = result.recoveryKey;
        _busy = false;
      });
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
                      controller: _pin,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'رمز PIN (6 أرقام على الأقل)',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _pin2,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'تأكيد الرمز'),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _busy ? null : _create,
                      child: Text(_busy ? '…' : 'إنشاء الحساب'),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'رمز PIN يفتح بياناتك على هذا الجهاز، ولا يُرسل للخادم.',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ),
          ],
          if (_recoveryKey != null) _keyCard(theme),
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
