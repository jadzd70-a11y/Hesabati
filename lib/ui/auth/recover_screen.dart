import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/auth_repository.dart';
import '../../data/otp_service.dart';
import '../widgets.dart';
import 'auth_scaffold.dart';

/// استرجاع الحساب عبر WhatsApp — OTP حقيقي، ولا يُعرض «تم الإرسال» إلا عند نجاح الخادم
class RecoverScreen extends StatefulWidget {
  final AuthRepository auth;
  const RecoverScreen({super.key, required this.auth});

  @override
  State<RecoverScreen> createState() => _RecoverScreenState();
}

class _RecoverScreenState extends State<RecoverScreen> {
  final _phone = TextEditingController();
  final _token = TextEditingController();
  final _newPin = TextEditingController();
  final _confirmPin = TextEditingController();
  final _url = TextEditingController();
  final _anonKey = TextEditingController();

  late final OtpService _otp;
  bool _configured = false;
  bool _busy = false;
  bool _sent = false;
  String? _error;
  String? _info;

  @override
  void initState() {
    super.initState();
    _otp = OtpService(widget.auth);
    _loadConfig();
  }

  Future<void> _loadConfig() async {
    final cfg = await widget.auth.getOtpConfig();
    final configured = await widget.auth.isOtpConfigured();
    if (!mounted) return;
    setState(() {
      _configured = configured;
      _url.text = cfg.url;
      _anonKey.text = cfg.anonKey;
    });
  }

  @override
  void dispose() {
    _phone.dispose();
    _token.dispose();
    _newPin.dispose();
    _confirmPin.dispose();
    _url.dispose();
    _anonKey.dispose();
    super.dispose();
  }

  Future<void> _saveConfig() async {
    await widget.auth.setOtpConfig(url: _url.text, anonKey: _anonKey.text);
    final configured = await widget.auth.isOtpConfigured();
    if (!mounted) return;
    setState(() {
      _configured = configured;
      _info = S.otpSetupSaved;
      _error = null;
    });
  }

  Future<void> _send() async {
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    final result = await _otp.sendOtp(_phone.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (result.ok) {
        _sent = true;
        _info = S.otpSent; // لا تظهر إلا عند نجاح الخادم فعلاً
      } else {
        _error = result.error == 'not_configured'
            ? S.otpNotConfiguredTitle
            : '${S.otpSendFailed}\n(${result.error ?? result.statusCode ?? ''})';
      }
    });
  }

  Future<void> _reset() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    if (_newPin.text != _confirmPin.text) {
      setState(() {
        _busy = false;
        _error = S.pinMismatch;
      });
      return;
    }
    final verify = await _otp.verifyOtp(_phone.text, _token.text);
    if (!verify.ok) {
      setState(() {
        _busy = false;
        _error = '${S.otpVerifyFailed}${verify.error != null ? '\n(${verify.error})' : ''}';
      });
      return;
    }
    final ok = await widget.auth.resetPinAfterOtp(phone: _phone.text, newPin: _newPin.text);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(S.otpResetOk)));
    } else {
      setState(() {
        _busy = false;
        _error = S.accountNotFound;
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
          boxShadow: const [BoxShadow(color: Color(0x55000000), blurRadius: 30, offset: Offset(0, 14))],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(color: const Color(0xFF25D366).withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)),
                  child: const Icon(Icons.message_rounded, color: Color(0xFF1FA855)),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    S.recoverTitle,
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5, color: kEmeraldDark),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(S.recoverHint, style: const TextStyle(fontSize: 12, color: kMuted)),
            const SizedBox(height: 12),
            TextField(
              controller: _phone,
              inputFormatters: const [westernDigitsInputFormatter],
              keyboardType: TextInputType.phone,
              textDirection: TextDirection.ltr,
              enabled: !_sent,
              decoration: InputDecoration(
                labelText: S.phoneLabel,
                hintText: S.phoneHint,
                prefixIcon: const Icon(Icons.phone_iphone_rounded, color: kEmerald),
              ),
            ),
            const SizedBox(height: 10),

            if (!_configured)
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: kGoldSoft.withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: kGold),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.warning_amber_rounded, color: Color(0xFF8A6D1B)),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            S.otpNotConfiguredTitle,
                            style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF6B5410), fontSize: 12.5),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(S.otpNotConfiguredBody, style: const TextStyle(fontSize: 11, color: Color(0xFF6B5410), height: 1.5)),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _url,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: S.supabaseUrl,
                        hintText: 'https://xxxx.supabase.co',
                        prefixIcon: const Icon(Icons.link_rounded, color: kEmerald),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _anonKey,
                      textDirection: TextDirection.ltr,
                      decoration: InputDecoration(
                        labelText: S.anonKey,
                        hintText: 'eyJhbGciOi...',
                        prefixIcon: const Icon(Icons.key_rounded, color: kEmerald),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SecondaryButton(label: S.saveOtpSetup, icon: Icons.save_rounded, onPressed: _saveConfig),
                  ],
                ),
              ),

            if (_sent) ...[
              TextField(
                controller: _token,
                inputFormatters: const [westernDigitsInputFormatter],
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                maxLength: 8,
                decoration: InputDecoration(
                  labelText: S.otpCode,
                  counterText: '',
                  prefixIcon: const Icon(Icons.password_rounded, color: kEmerald),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _newPin,
                inputFormatters: const [westernDigitsInputFormatter],
                obscureText: true,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                maxLength: 12,
                decoration: InputDecoration(
                  labelText: S.newPin,
                  counterText: '',
                  prefixIcon: const Icon(Icons.lock_rounded, color: kEmerald),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _confirmPin,
                inputFormatters: const [westernDigitsInputFormatter],
                obscureText: true,
                keyboardType: TextInputType.number,
                textDirection: TextDirection.ltr,
                maxLength: 12,
                decoration: InputDecoration(
                  labelText: S.confirmPin,
                  counterText: '',
                  prefixIcon: const Icon(Icons.lock_outline_rounded, color: kEmerald),
                ),
              ),
            ],

            if (_error != null) ...[
              const SizedBox(height: 6),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: kBad, fontWeight: FontWeight.w700, fontSize: 12),
              ),
            ],
            if (_info != null) ...[
              const SizedBox(height: 6),
              Text(
                _info!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: kGood, fontWeight: FontWeight.w700, fontSize: 12),
              ),
            ],
            const SizedBox(height: 10),
            if (!_sent)
              PrimaryButton(
                label: _configured ? S.sendOtp : S.otpNotConfiguredTitle,
                icon: Icons.send_rounded,
                onPressed: (_busy || !_configured) ? null : _send,
              )
            else ...[
              PrimaryButton(label: S.resetPin, icon: Icons.lock_open_rounded, onPressed: _busy ? null : _reset),
              const SizedBox(height: 6),
              TextButton(onPressed: _busy ? null : _send, child: Text(S.resendOtp, style: const TextStyle(color: kEmerald, fontWeight: FontWeight.w700))),
            ],
          ],
        ),
      ),
    );
  }
}
