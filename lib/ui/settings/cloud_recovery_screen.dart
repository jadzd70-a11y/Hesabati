import 'package:flutter/material.dart';

import '../../crypto/keyring.dart';
import '../../sync/account_service.dart';

/// استرجاع الحساب على هاتف جديد أو بعد إزالة التطبيق.
///
/// المدخلات: رقم الهاتف + مفتاح الاسترجاع + رمز PIN جديد.
/// لا كلمة مرور، ولا بريد، ولا رمز SMS: الهوية مشتقّة من المفتاح نفسه،
/// والمفتاح الرئيسي يُفتح محلياً ثم يُعاد لفّه بـPIN الجديد. لا شيء من بياناتك
/// المالية يُرسل بصورة مقروءة.
class CloudRecoveryScreen extends StatefulWidget {
  const CloudRecoveryScreen({
    super.key,
    required this.account,
    required this.deviceName,
  });

  final AccountService account;
  final String deviceName;

  @override
  State<CloudRecoveryScreen> createState() => _CloudRecoveryScreenState();
}

class _CloudRecoveryScreenState extends State<CloudRecoveryScreen> {
  final TextEditingController _phone = TextEditingController();
  final TextEditingController _key = TextEditingController();
  final TextEditingController _pin = TextEditingController();
  final TextEditingController _pin2 = TextEditingController();

  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _phone.dispose();
    _key.dispose();
    _pin.dispose();
    _pin2.dispose();
    super.dispose();
  }

  String? _validate() {
    final digits = _phone.text.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.length < 8) return 'رقم الهاتف غير مكتمل';
    if (!Keyring.isValidRecoveryKey(_key.text)) {
      return 'مفتاح الاسترجاع غير صالح — راجع الحروف والأرقام';
    }
    if (_pin.text.length < 6) return 'رمز PIN يجب أن يكون 6 أرقام على الأقل';
    if (_pin.text != _pin2.text) return 'الرمزان غير متطابقين';
    return null;
  }

  Future<void> _recover() async {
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
      final session = await widget.account.recoverWithPhone(
        phone: _phone.text.trim(),
        pin: _pin.text,
        recoveryKeyText: _key.text,
        deviceName: widget.deviceName,
      );
      if (!mounted) return;
      Navigator.of(context).pop(session);
    } on AccountException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'تعذّر الاسترجاع: $e';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('استرجاع الحساب')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const Text(
                    'استعادة الحساب على هذا الهاتف',
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'أدخل رقم الهاتف ومفتاح الاسترجاع الذي حفظته عند إنشاء الحساب، '
                    'واختر رمز PIN جديداً. ستُستعاد بياناتك ومفاتيحك على هذا الجهاز، '
                    'ولن تُفقد بيانات الهاتف القديم.',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _phone,
                    keyboardType: TextInputType.phone,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                      labelText: 'رقم الهاتف',
                      hintText: '+2126XXXXXXXX',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _key,
                    textDirection: TextDirection.ltr,
                    textCapitalization: TextCapitalization.characters,
                    style: const TextStyle(fontFamily: 'monospace', letterSpacing: 1.2),
                    decoration: const InputDecoration(
                      labelText: 'مفتاح الاسترجاع',
                      hintText: 'XXXX-XXXX-XXXX-X',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _pin,
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'رمز PIN جديد (6 أرقام على الأقل)',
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
                    onPressed: _busy ? null : _recover,
                    child: Text(_busy ? '…' : 'استرجاع الآن'),
                  ),
                ],
              ),
            ),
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
