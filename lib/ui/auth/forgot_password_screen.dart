import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../data/auth_repository.dart';
import '../../sync/account_service.dart';
import '../../sync/http_transport.dart';
import '../../sync/recovery_link.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';

/// «نسيت الكود السري؟» — خطوة واحدة: نرسل رابط الاسترجاع إلى البريد.
///
/// لا رمز رقمي (OTP) ولا Magic Link: المستخدم يفتح رسالة Supabase ويضغط
/// **Reset password**، فيعود إلى التطبيق عبر Deep Link حيث يعيّن كوده الجديد.
class ForgotPasswordScreen extends StatefulWidget {
  const ForgotPasswordScreen({
    super.key,
    required this.auth,
    required this.onAuthenticated,
    this.onRecoverySession,
    this.config = SupabaseConfig.fromEnvironment,
  });

  final AuthRepository auth;
  final Future<void> Function(HesabatiAccount account) onAuthenticated;

  /// يُنادى عند الحصول على جلسة استرجاع صالحة (من الرابط أو من لصق الرابط)،
  /// فتفتح بوابة التطبيق شاشة «كود سري جديد» (كلمة المرور + التأكيد + الحفظ).
  final void Function(SupabaseSession session)? onRecoverySession;
  final SupabaseConfig config;

  @override
  State<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends State<ForgotPasswordScreen> {
  final _email = TextEditingController();
  final _link = TextEditingController();

  bool _busy = false;
  bool _sent = false;
  String? _error;

  /// مهلة بين الإرسالات — حدّ لطيف يمنع إغراق الخادم.
  static const int _cooldownSeconds = 60;
  Timer? _timer;
  int _cooldown = 0;

  @override
  void dispose() {
    _timer?.cancel();
    _email.dispose();
    _link.dispose();
    super.dispose();
  }

  void _startCooldown() {
    _timer?.cancel();
    setState(() => _cooldown = _cooldownSeconds);
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      setState(() {
        _cooldown -= 1;
        if (_cooldown <= 0) {
          timer.cancel();
          _cooldown = 0;
        }
      });
    });
  }

  Future<void> _send() async {
    if (_busy) return;
    final email = _email.text.trim().toLowerCase();
    if (!email.contains('@') || email.length < 5) {
      setState(() => _error = 'أدخل بريدك الإلكتروني كاملاً');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    SupabaseRestClient? rest;
    try {
      rest = SupabaseRestClient(config: widget.config);
      await rest.sendPasswordRecovery(
        email: email,
        redirectTo: 'ma.hesabati.preview://auth-callback',
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _sent = true;
      });
      _startCooldown();
    } on HttpTransportException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.isOffline
            ? 'لا يوجد اتصال بالإنترنت. تحقّق من الشبكة.'
            : friendlyAuthError(e);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'تعذّر إرسال الرابط: $e';
      });
    }
  }

  /// يقرأ الرابط الملصوق ويحوّله إلى جلسة، ثم يفتح شاشة الكود الجديد.
  Future<void> _continueWithLink() async {
    if (_busy) return;
    final raw = _link.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = 'الصق رابط الرسالة أولاً');
      return;
    }
    final uri = Uri.tryParse(raw);
    if (uri == null) {
      setState(() => _error = 'الرابط غير صالح');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    SupabaseRestClient? rest;
    try {
      rest = SupabaseRestClient(config: widget.config);
      SupabaseSession session;
      if (RecoveryLink.isRecovery(uri)) {
        // رابط يعود للتطبيق مباشرة: الرموز في الـfragment.
        session = RecoveryLink.sessionFrom(uri);
      } else {
        final token = RecoveryLink.verifyToken(uri);
        if (token == null) {
          throw const AccountException(
            'هذا ليس رابط استرجاع من رسالة «Reset password». انسخ الرابط '
            'كاملاً من الرسالة والصقه هنا.',
          );
        }
        // رابط رسالة Supabase: نستبدل رمزه بجلسة استرجاع.
        session = await rest.verifyTokenHash(tokenHash: token, type: 'recovery');
      }
      if (!mounted) return;
      final onSession = widget.onRecoverySession;
      if (onSession == null) {
        throw const AccountException('تعذّر فتح شاشة الكود الجديد');
      }
      setState(() => _busy = false);
      onSession(session);
      // نغلق هذه الشاشة لتظهر شاشة «كود سري جديد» من بوابة التطبيق.
      if (mounted && Navigator.of(context).canPop()) {
        Navigator.of(context).pop();
      }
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
            ? 'لا يوجد اتصال بالإنترنت.'
            : 'الرابط منتهٍ أو استُخدم سابقاً — اطلب رابطاً جديداً.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'تعذّر قراءة الرابط: $e';
      });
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
              'نسيت الكود السري؟',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 18,
                color: kEmeraldDark,
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'نرسل رابطاً إلى بريدك. اضغط الرابط، سيعود بك إلى التطبيق '
              'لتضع كوداً سرياً جديداً.',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, height: 1.7, color: kMuted),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              textDirection: TextDirection.ltr,
              enabled: !_sent,
              decoration: const InputDecoration(
                labelText: 'البريد الإلكتروني',
                hintText: 'name@example.com',
              ),
            ),
            const SizedBox(height: 16),
            if (_error != null) ...<Widget>[
              Text(_error!, style: const TextStyle(color: Colors.red, height: 1.6)),
              const SizedBox(height: 10),
            ],
            if (!_sent)
              PrimaryButton(
                label: _busy ? '…' : 'إرسال رابط الاستعادة',
                icon: Icons.mail_outline_rounded,
                onPressed: _busy ? null : _send,
              )
            else ...<Widget>[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F8E9),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFC5E1A5)),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      'أرسلنا الرابط إلى بريدك',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: kEmeraldDark,
                      ),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'افتح الرسالة واضغط «Reset password» — إن فتح التطبيق '
                      'تلقائياً فستجد شاشة الكود الجديد مباشرة.',
                      style: TextStyle(fontSize: 11.5, height: 1.7),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'لم يُفتح التطبيق؟ في Gmail اضغط مطوّلاً على زر '
                      '«Reset password» ثم «نسخ عنوان الرابط»، والصقه في '
                      'الحقل أسفله.',
                      style: TextStyle(fontSize: 11.5, height: 1.7),
                    ),
                    SizedBox(height: 6),
                    Text(
                      'الرابط صالح لمدة ساعة ويُستخدم مرة واحدة.',
                      style: TextStyle(fontSize: 11, height: 1.6, color: kMuted),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _link,
                textDirection: TextDirection.ltr,
                maxLines: 2,
                minLines: 1,
                decoration: const InputDecoration(
                  labelText: 'الصق رابط الرسالة هنا',
                  hintText: 'https://…/auth/v1/verify?token=…',
                ),
              ),
              const SizedBox(height: 10),
              PrimaryButton(
                label: _busy ? '…' : 'متابعة إلى شاشة الكود الجديد',
                icon: Icons.vpn_key_rounded,
                onPressed: _busy ? null : _continueWithLink,
              ),
              const SizedBox(height: 6),
              TextButton(
                onPressed: _busy ? null : () => setState(() => _sent = false),
                child: const Text('تغيير البريد'),
              ),
              if (_cooldown > 0)
                Text(
                  'إعادة الإرسال بعد ${_cooldown}ث',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11, color: kMuted),
                )
              else
                TextButton(
                  onPressed: _busy ? null : _send,
                  child: const Text('إعادة إرسال الرابط'),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
