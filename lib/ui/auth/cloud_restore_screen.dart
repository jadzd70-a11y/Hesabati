import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/auth_repository.dart';
import '../../sync/account_service.dart';
import '../../sync/http_transport.dart';
import '../../sync/identity.dart';
import '../../sync/sync_coordinator.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';

/// «لدي حساب Hesabati» — دخول على هاتف جديد برقم الهاتف وكلمة المرور.
///
/// هذا هو المسار الذي يجعل الحساب مثل فيسبوك: لا مفتاح استرجاع، لا قاعدة
/// بيانات قديمة، لا شيء من الجهاز السابق. بعد التحقق السحابي يُنشأ ملف محلي
/// (اسم + PIN اختياري لقفل الجهاز) ثم تُسحب كل البيانات.
class CloudRestoreScreen extends StatefulWidget {
  const CloudRestoreScreen({
    super.key,
    required this.auth,
    required this.onAuthenticated,
    this.config = SupabaseConfig.fromEnvironment,
  });

  final AuthRepository auth;
  final Future<void> Function(HesabatiAccount account) onAuthenticated;
  final SupabaseConfig config;

  @override
  State<CloudRestoreScreen> createState() => _CloudRestoreScreenState();
}

class _CloudRestoreScreenState extends State<CloudRestoreScreen> {
  final _phone = TextEditingController();
  final _password = TextEditingController();
  final _name = TextEditingController();
  final _pin = TextEditingController();
  final _pin2 = TextEditingController();

  bool _busy = false;
  bool _obscure = true;
  String? _error;
  String? _stage;
  final _totpCode = TextEditingController();
  final _totpRecovery = TextEditingController();
  bool _totpStep = false;
  bool _showTotpRecovery = false;

  @override
  void dispose() {
    _phone.dispose();
    _password.dispose();
    _name.dispose();
    _pin.dispose();
    _pin2.dispose();
    _totpCode.dispose();
    _totpRecovery.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    final phone = _phone.text.trim();
    final password = _password.text;
    final name = _name.text.trim();
    final pin = _pin.text;

    String? invalid;
    if (phone.replaceAll(RegExp(r'[^0-9]'), '').length < 8) {
      invalid = 'رقم الهاتف غير مكتمل';
    } else if (password.length < 8) {
      invalid = 'كلمة المرور 8 أحرف على الأقل';
    } else if (name.isEmpty) {
      invalid = 'الاسم مطلوب';
    } else if (pin.length < 4) {
      invalid = 'رمز PIN يجب أن يكون 4 أرقام على الأقل';
    } else if (pin != _pin2.text) {
      invalid = 'الرمزان غير متطابقين';
    }
    if (invalid != null) {
      setState(() => _error = invalid);
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
      _stage = 'جارٍ التحقق من الحساب…';
    });

    SupabaseRestClient? rest;
    DatabaseService? service;
    SyncCoordinator? coordinator;
    try {
      rest = SupabaseRestClient(config: widget.config);

      // 1) تحقّق مسبق من بيانات الحساب قبل إنشاء أي شيء محلياً.
      final preAuth = await rest.signIn(
        email: CloudIdentity.phoneAccountEmail(phone),
        password: password,
      );

      if (!mounted) return;

      // بوابة التحقق الثنائي: تظهر قبل إنشاء أي ملف محلي أو سحب أي بيانات.
      final preUser = await rest.fetchUser(session: preAuth);
      final preFactors = (((preUser['factors'] as List?) ?? const <Object?>[])
          .whereType<Map>()
          .map((m) => m.cast<String, Object?>())
          .where((f) =>
              f['factor_type'] == 'totp' && f['status'] == 'verified')
          .toList());
      if (preFactors.isNotEmpty &&
          _totpCode.text.trim().isEmpty &&
          !(_showTotpRecovery && _totpRecovery.text.trim().isNotEmpty)) {
        setState(() {
          _totpStep = true;
          _stage = null;
          _busy = false;
        });
        return;
      }

      if (!mounted) return;
      setState(() => _stage = 'إنشاء الملف على هذا الهاتف…');

      // 2) الملف المحلي (قفل الجهاز + اسم الحساب). لا يمسّ السحابة.
      //    إن كان على الجهاز ملف بنفس الرقم (بيانات لم تُمسح) نتحقق من PIN
      //    بدل محاولة إنشاء ملف ثانٍ يفشل بـ«الرقم مستعمل».
      HesabatiAccount? account = await widget.auth.findByPhone(phone);
      if (account == null) {
        final created =
            await widget.auth.register(name: name, phone: phone, pin: pin);
        account = created.account;
        if (account == null) {
          throw const AccountException(
              'تعذّر إنشاء الملف المحلي على هذا الهاتف. لم يتغيّر شيء.');
        }
      } else {
        final local = await widget.auth.login(phone: phone, pin: pin);
        if (local.account == null) {
          throw const AccountException(
              'هذا الجهاز فيه ملف بنفس الرقم برمز PIN مختلف. أدخل رمز PIN '
              'القديم، أو أزل بيانات التطبيق ثم أعد الدخول. لم يتغيّر شيء.');
        }
        account = local.account!;
      }

      if (!mounted) return;
      setState(() => _stage = 'فتح مفاتيحك وسحب بياناتك…');

      // 3) الدخول الكامل: يفكّ المفتاح الرئيسي محلياً ويسجّل الجهاز.
      //    نُمرّر جلسة التحقق المسبق: تُستخدم للتحقق الثنائي إن لزم، ثم تُستبدل
      //    بجلسة AAL2 العائدة من `factors/verify` — فلا نداء `token` ثانياً.
      final localAccount = account;
      service = DatabaseService(widget.auth.ledgerPathFor(localAccount.id));
      final cloud = AccountService(rest: rest, db: service);
      final session = await cloud.loginWithPhonePassword(
        phone: phone,
        password: password,
        deviceName: 'هاتف',
        totpCode: _totpCode.text.trim().isEmpty ? null : _totpCode.text.trim(),
        totpRecoveryKey: (_showTotpRecovery && _totpRecovery.text.trim().isNotEmpty)
            ? _totpRecovery.text.trim()
            : null,
        preAuth: preAuth,
      );
      await widget.auth.bindCloudLink(
        accountId: localAccount.id,
        cloudUserId: session.userId,
        cloudLoginEmail: session.email,
      );

      // 4) جولة مزامنة واحدة كي تصل البيانات قبل إعلان النجاح.
      coordinator = SyncCoordinator(service: service, account: session, rest: rest);
      final status = await coordinator.syncNow();

      if (!mounted) return;
      if (status.phase == SyncPhase.done) {
        await showHesabatiSuccessDialog(
          context,
          subtitle: 'تم استرجاع حسابك وبياناتك على هذا الهاتف.',
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'تم الدخول، لكن سحب البيانات لم يكتمل (${status.label}). '
              'بياناتك محفوظة في السحابة وستُكمل تلقائياً.',
            ),
          ),
        );
      }
      await widget.onAuthenticated(localAccount);
    } on TotpRequiredException {
      if (mounted) {
        setState(() {
          _totpStep = true;
          _stage = null;
          _error = null;
        });
      }
    } on AccountException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on HttpTransportException catch (e) {
      if (mounted) {
        setState(() => _error = e.isOffline
            ? 'لا يوجد اتصال بالإنترنت. تحقّق من الشبكة وأعد المحاولة.'
            : 'تعذّر التحقق من الحساب (${e.statusCode}). لم يتغيّر شيء.');
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'تعذّر الاسترجاع: $e');
    } finally {
      coordinator?.dispose();
      await service?.close();
      if (mounted) {
        setState(() {
          _busy = false;
          _stage = null;
        });
      }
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
          boxShadow: const <BoxShadow>[
            BoxShadow(color: Color(0x55000000), blurRadius: 30, offset: Offset(0, 14)),
          ],
        ),
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const Text(
            'لدي حساب Hesabati',
            textAlign: TextAlign.center,
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17, color: kEmeraldDark),
          ),
          const SizedBox(height: 4),
          const Text(
            'ادخل برقم هاتفك وكلمة المرور — لا حاجة لمفتاح استرجاع',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, color: kMuted),
          ),
          const SizedBox(height: 14),
          if (_totpStep) ...<Widget>[
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFF1F8E9),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFC5E1A5)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  const Text(
                    'التحقق الثنائي مفعّل على هذا الحساب',
                    style: TextStyle(fontWeight: FontWeight.w800, color: kEmeraldDark),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'أدخل الرمز الحالي من تطبيق المصادقة للمتابعة.',
                    style: TextStyle(fontSize: 12, color: kMuted),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _totpCode,
                    keyboardType: TextInputType.number,
                    inputFormatters: <TextInputFormatter>[
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6),
                    ],
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                      labelText: 'رمز TOTP (6 أرقام)',
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 6),
                  TextButton(
                    onPressed: () => setState(
                        () => _showTotpRecovery = !_showTotpRecovery),
                    child: Text(
                      _showTotpRecovery
                          ? 'إخفاء مسار مفتاح الاستعادة'
                          : 'فقدت تطبيق المصادقة؟ استخدم مفتاح الاستعادة',
                    ),
                  ),
                  if (_showTotpRecovery) ...<Widget>[
                    const Text(
                      'يُقبل مفتاح الاستعادة بدل الرمز — يُتحقق منه بأنه يفتح '
                      'مفاتيحك فعلاً، ولا يُضعف التشفير.',
                      style: TextStyle(fontSize: 11.5, height: 1.6),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _totpRecovery,
                      textDirection: TextDirection.ltr,
                      decoration: const InputDecoration(
                        labelText: 'مفتاح الاستعادة',
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
          TextField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(labelText: 'رقم الهاتف'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _password,
            obscureText: _obscure,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: 'كلمة المرور',
              suffixIcon: IconButton(
                icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            'ملف هذا الهاتف (يُطلب عند فتح التطبيق فقط)',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _name,
            decoration: const InputDecoration(labelText: 'اسمك'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pin,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'رمز PIN الجديد (4 أرقام)'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pin2,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'تأكيد الرمز'),
          ),
          const SizedBox(height: 20),
          if (_error != null) ...<Widget>[
            Text(_error!, style: const TextStyle(color: Colors.red, height: 1.6)),
            const SizedBox(height: 10),
          ],
          PrimaryButton(
            label: _busy ? '…' : (_totpStep ? 'متابعة مع رمز التحقق' : 'استرجاع حسابي'),
            icon: Icons.cloud_download_rounded,
            onPressed: _busy ? null : _submit,
          ),
          if (_stage != null) ...<Widget>[
            const SizedBox(height: 12),
            Text(_stage!, style: const TextStyle(fontSize: 12.5)),
          ],
          const SizedBox(height: 16),
          const Text(
            'بياناتك مشفّرة على جهازك، ومفتاحها يُفتح بكلمة مرورك هنا فقط — '
            'لا يراه الخادم ولا يمكنه قراءته.',
            style: TextStyle(fontSize: 12, height: 1.6),
          ),
          const SizedBox(height: 6),
          const Text(
            'ملاحظة أمان: لا يوجد تحقّق برسالة SMS بعد؛ من يعرف رقمك وكلمة مرورك '
            'يستطيع الدخول. اختر كلمة مرور قوية ولا تشاركها.',
            style: TextStyle(fontSize: 11, height: 1.6, color: kMuted),
          ),
        ],
        ),
      ),
    );
  }
}
