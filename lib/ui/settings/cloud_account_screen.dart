import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../crypto/keyring.dart';
import '../../data/app_database.dart';
import '../../data/recovery_availability.dart';
import '../../sync/account_service.dart';
import '../../sync/oauth_channel.dart';
import '../../sync/oauth_link.dart';
import '../../sync/http_transport.dart';
import '../../sync/cloud_sync_service.dart';
import '../../sync/sync_coordinator.dart';
import 'activity_screen.dart';
import 'cloud_phone_account_screen.dart';
import 'totp_screen.dart';
import 'cloud_recovery_screen.dart';

/// شاشة الحساب السحابي: تسجيل، دخول، استرجاع، أجهزة، تدوير مفاتيح، مزامنة.
///
/// شاشة **إضافية** لا تغيّر أي شاشة مالية. إن لم يُضبط المشروع (URL + anon key)
/// تعرض الحالة بوضوح وتترك كل الوظائف المحلية تعمل كما هي.
class CloudAccountScreen extends StatefulWidget {
  const CloudAccountScreen({
    super.key,
    required this.service,
    this.config = SupabaseConfig.fromEnvironment,
    this.cloud,
  });

  final DatabaseService service;
  final SupabaseConfig config;

  /// خدمة المزامنة على مستوى التطبيق (تُمرَّر من الإعدادات). عند وجودها
  /// تُستخدم جلستها ومؤقّتها بدل إنشاء منسّق خاص بالشاشة، فتبقى المزامنة
  /// تعمل بعد مغادرة الشاشة.
  final CloudSyncService? cloud;

  @override
  State<CloudAccountScreen> createState() => _CloudAccountScreenState();
}

class _CloudAccountScreenState extends State<CloudAccountScreen> {
  final TextEditingController _email = TextEditingController();
  final TextEditingController _password = TextEditingController();

  late final SupabaseRestClient _rest;
  AccountService? _account;
  AccountSession? _session;
  SyncCoordinator? _coordinator;

  String? _busyLabel;
  String? _error;
  String? _info;
  String? _freshRecoveryKey;
  String? _storedPhone;
  List<Map<String, Object?>> _devices = const <Map<String, Object?>>[];

  String get _deviceName {
    final host = Platform.operatingSystem;
    return host == 'android' ? 'هاتف أندرويد' : 'جهاز';
  }

  @override
  void initState() {
    super.initState();
    final cloud = widget.cloud;
    if (cloud != null) {
      _rest = cloud.rest;
      _account = cloud.account;
      _session = cloud.session;
    } else {
      _rest = SupabaseRestClient(config: widget.config);
      if (widget.config.isConfigured) {
        _account = AccountService(rest: _rest, db: widget.service);
      }
    }
  }

  @override
  void dispose() {
    _coordinator?.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }


  /// ربط Gmail عبر المتصفح (OAuth + PKCE). **لا يُنشئ حساباً** ولا يغيّر الحساب.
  Future<void> _linkGoogle() => _guard('ربط Gmail', () async {
        final current = _session;
        if (current == null) {
          setState(() => _error = 'سجّل الدخول أولاً ثم اربط Gmail.');
          return;
        }
        final before = current.userId;
        final pkce = OAuthLink.generatePkce();
        final url = OAuthLink.authorizeUri(
          supabaseUrl: widget.config.url,
          pkce: pkce,
        ).toString();

        if (!await OAuthChannel.open(url)) {
          setState(() => _error = 'تعذّر فتح المتصفح.');
          return;
        }
        final callback = await OAuthChannel.awaitCallback(const Duration(minutes: 3));
        if (callback == null) {
          setState(() => _error = 'انتهت مهلة الربط. حسابك وبياناتك كما هي.');
          return;
        }
        final code = OAuthLink.codeFrom(callback);
        if (code == null) {
          setState(() => _error = 'أُلغي الربط أو رُفض. لم يتغيّر شيء.');
          return;
        }

        final SupabaseSession linked;
        try {
          linked = await _rest.exchangePkceCode(
            authCode: code,
            codeVerifier: pkce.verifier,
          );
        } on HttpTransportException catch (e) {
          setState(() => _error = 'تعذّر إتمام الربط (${e.statusCode}). لم يُنشأ حساب.');
          return;
        }

        if (linked.userId != before) {
          setState(() => _error = 'هذا البريد مرتبط بحساب آخر — لم يُغيَّر شيء.');
          return;
        }
        setState(() => _info = 'تم ربط Gmail بنفس الحساب.');
      });

  Future<void> _guard(String label, Future<void> Function() action) async {
    if (_busyLabel != null) return;
    setState(() {
      _busyLabel = label;
      _error = null;
      _info = null;
    });
    try {
      await action();
    } on HttpTransportException catch (e) {
      setState(() => _error = e.isOffline
          ? 'لا يوجد اتصال بالإنترنت. كل بياناتك محفوظة على الجهاز، وسيعاد المحاولة.'
          : e.message);
    } on AccountException catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busyLabel = null);
    }
  }

  Future<void> _register() => _guard('إنشاء الحساب', () async {
        final result = await _account!.registerIdempotent(
          email: _email.text.trim(),
          password: _password.text,
          deviceName: _deviceName,
        );
        setState(() {
          _session = result.session;
          _freshRecoveryKey = result.recoveryKeyText;
          if (result.outcome == RegistrationOutcome.recoveredAfterRetry) {
            _info = 'كان الحساب قد أُنشئ في محاولة سابقة ضاع ردّها — استُعيد '
                'ولم يُنشأ حساب ثانٍ. مفتاح الاسترجاع القديم لم يُعرض؛ '
                'أصدر مفتاحاً جديداً من الأسفل.';
          } else if (result.reusedExistingKeys) {
            _info = 'استُخدمت حزمة المفاتيح الموجودة على الخادم (نفس المفتاح الرئيسي).';
          }
        });
        _startSync(result.session);
      });

  Future<void> _login() => _guard('تسجيل الدخول', () async {
        final session = await _account!.login(
          email: _email.text.trim(),
          password: _password.text,
          deviceName: _deviceName,
        );
        setState(() => _session = session);
        _startSync(session);
      });

  /// إنشاء حساب برقم الهاتف — المسار الذي يضمن استرجاعاً حقيقياً لاحقاً.
  Future<void> _registerWithPhone() => _guard('إنشاء حساب بالهاتف', () async {
        final session = await Navigator.of(context).push<AccountSession>(
          MaterialPageRoute<AccountSession>(
            builder: (_) => CloudPhoneAccountScreen(
              account: _account!,
              deviceName: _deviceName,
              firstSync: _firstSyncReport,
            ),
          ),
        );
        if (session == null) return;
        setState(() => _session = session);
        _startSync(session);
      });

  /// استرجاع الحساب على هذا الجهاز برقم الهاتف + مفتاح الاسترجاع.
  Future<void> _recover() => _guard('استرجاع الحساب', () async {
        final session = await Navigator.of(context).push<AccountSession>(
          MaterialPageRoute<AccountSession>(
            builder: (_) => CloudRecoveryScreen(
              account: _account!,
              deviceName: _deviceName,
            ),
          ),
        );
        if (session == null) return;
        setState(() {
          _session = session;
          _info = 'تم استرجاع الحساب على هذا الجهاز. ستبدأ المزامنة الآن.';
        });
        _startSync(session);
      });

  /// أول جولة مزامنة بعد التسجيل: «محمي» لا تُقال قبل نجاحها فعلاً.
  Future<String?> _firstSyncReport(AccountSession session) async {
    final coordinator = SyncCoordinator(
      service: widget.service,
      account: session,
      rest: _rest,
    );
    try {
      final status = await coordinator.syncNow();
      if (status.phase == SyncPhase.done) {
        return 'تمت حماية حسابك: البيانات مرفوعة ومتزامنة.';
      }
      return 'تم إنشاء الحساب، لكن الرفع لم يكتمل (${status.label}). '
          'ستُكمل المزامنة تلقائياً عند توفر الشبكة.';
    } finally {
      coordinator.dispose();
    }
  }

  Future<void> _openActivity() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ActivityScreen(service: widget.service),
      ),
    );
  }

  Future<void> _loadStoredPhone() async {
    final account = _account;
    if (account == null) return;
    final phone = await account.storedPhone();
    if (!mounted) return;
    setState(() => _storedPhone = phone);
  }

  void _startSync(AccountSession session) {
    _loadStoredPhone();
    final shared = widget.cloud;
    if (shared != null) {
      // مزامنة مشتركة تبقى بعد مغادرة الشاشة.
      shared.attach(session);
      return;
    }
    _coordinator?.dispose();
    final coordinator = SyncCoordinator(
      service: widget.service,
      account: session,
      rest: _rest,
    );
    setState(() => _coordinator = coordinator);
    coordinator.start();
  }

  /// تغيير كلمة مرور الحساب السحابي — المفتاح الرئيسي يبقى كما هو.
  Future<void> _changePassword() => _guard('تغيير كلمة المرور', () async {
        final session = _session;
        if (session == null) return;
        final current = _password.text;
        if (current.isEmpty) {
          setState(() => _error = 'أدخل كلمة المرور الحالية في الحقل أعلاه أولاً.');
          return;
        }
        final next = await _askNewPassword();
        if (next == null) return;
        final updated = await _account!.changePassword(
          session: session,
          currentPassword: current,
          newPassword: next,
          deviceName: _deviceName,
        );
        setState(() {
          _session = updated;
          _password.text = next;
          _info = 'تغيّرت كلمة المرور. بياناتك ومفاتيحك لم تتغيّر، والقديمة لم تعد تعمل.';
        });
      });

  Future<String?> _askNewPassword() async {
    final controller = TextEditingController();
    final confirm = TextEditingController();
    String? error;
    final result = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('كلمة مرور جديدة'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: controller,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'كلمة المرور الجديدة'),
              ),
              TextField(
                controller: confirm,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'تأكيد الكلمة'),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(error!, style: const TextStyle(color: Colors.red)),
                ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                final value = controller.text;
                if (value.length < 8) {
                  setDialogState(() => error = '8 محارف على الأقل');
                  return;
                }
                if (value != confirm.text) {
                  setDialogState(() => error = 'الكلمتان غير متطابقتين');
                  return;
                }
                Navigator.of(context).pop(value);
              },
              child: const Text('تغيير'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    confirm.dispose();
    return result;
  }

  /// قطع الاتصال بالسحابة على هذا الجهاز — بلا حذف أي بيانات محلية.
  Future<void> _disconnect() => _guard('قطع الاتصال', () async {
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('قطع الاتصال بالسحابة؟'),
            content: const Text(
              'سيتوقف هذا الجهاز عن المزامنة ويُمسح رمز الجلسة من الجهاز. '
              'كل أرقامك وسجلاتك تبقى كما هي، ويمكنك إعادة الربط بكلمة المرور في أي وقت.',
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('قطع الاتصال'),
              ),
            ],
          ),
        );
        if (ok != true) return;
        final shared = widget.cloud;
        if (shared != null) {
          await shared.detach();
        } else {
          final own = _coordinator;
          if (own != null) {
            own.stop();
            own.dispose();
          }
          _coordinator = null;
          await _account!.signOut();
        }
        setState(() {
          _session = null;
          _devices = const <Map<String, Object?>>[];
          _info = 'تم قطع الاتصال. بياناتك على هذا الجهاز سليمة كما هي.';
        });
      });

  Future<void> _loadDevices() => _guard('تحديث الأجهزة', () async {
        final session = _session!;
        final list = await _account!.devices(SupabaseSession(
          accessToken: session.accessToken,
          refreshToken: '',
          userId: session.userId,
          email: session.email,
        ));
        setState(() => _devices = list);
      });

  Future<void> _revoke(String deviceId) => _guard('إلغاء الجهاز', () async {
        final session = _session!;
        final pending = await _account!.revokeDevice(
          auth: SupabaseSession(
            accessToken: session.accessToken,
            refreshToken: '',
            userId: session.userId,
            email: session.email,
          ),
          deviceId: deviceId,
        );
        setState(() {
          _info = pending > 0
              ? 'تم إلغاء الجهاز. تنبيه: لديك $pending عملية غير مرفوعة على هذا الجهاز.'
              : 'تم إلغاء الجهاز.';
        });
        await _loadDevices();
      });

  /// إصدار مفتاح استرجاع جديد — معطّل حتى يُثبت مسار الاسترجاع.
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final configured = widget.config.isConfigured;

    return Scaffold(
      appBar: AppBar(title: const Text('الحساب والمزامنة')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          if (!configured) _notConfigured(theme),
          if (configured && _session == null) ..._authForm(theme),
          if (configured && _session != null) ..._accountPanel(theme),
          if (_error != null) _banner(_error!, Colors.red.shade700),
          if (_info != null) _banner(_info!, Colors.green.shade700),
          if (_freshRecoveryKey != null) _recoveryKeyCard(theme),
        ],
      ),
    );
  }

  Widget _notConfigured(ThemeData theme) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('المزامنة السحابية غير مهيأة في هذه النسخة',
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              const Text(
                'التطبيق يعمل بالكامل على جهازك: كل الأرصدة والتقارير والنسخ الاحتياطي '
                'تعمل الآن. لتفعيل الحساب والمزامنة، تُبنى النسخة بعنوان المشروع '
                'ومفتاحه العام (SUPABASE_URL و SUPABASE_ANON_KEY) عبر إعدادات البناء الآمنة.',
              ),
            ],
          ),
        ),
      );

  List<Widget> _authForm(ThemeData theme) => <Widget>[
        Card(
          elevation: 0,
          child: ListTile(
            leading: const Icon(Icons.account_circle_outlined),
            title: const Text('اربط Gmail بالحساب الحالي'),
            subtitle: const Text('للمصادقة فقط — البيانات تبقى مشفّرة'),
            onTap: _busyLabel == null ? _linkGoogle : null,
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text('الحساب', style: theme.textTheme.titleMedium),
                const SizedBox(height: 12),
                TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(labelText: 'البريد الإلكتروني'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _password,
                  obscureText: true,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(labelText: 'كلمة المرور'),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: _busyLabel == null ? _register : null,
                  child: Text(_busyLabel == 'إنشاء الحساب' ? '…' : 'إنشاء حساب جديد'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: _busyLabel == null ? _login : null,
                  child: const Text('تسجيل الدخول'),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _busyLabel == null ? _registerWithPhone : null,
                  icon: const Icon(Icons.phone_iphone, size: 18),
                  label: const Text('إنشاء حساب برقم الهاتف (دخول سهل)'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busyLabel == null ? _recover : null,
                  icon: const Icon(Icons.key_outlined, size: 18),
                  label: const Text('استرجاع حساب على هذا الجهاز'),
                ),
                const SizedBox(height: 12),
                _recoveryGate(theme),
              ],
            ),
          ),
        ),
      ];

  /// حالة الاسترجاع الحقيقية لهذا الحساب — لا وعد عام ولا تعطيل مبهم.
  Widget _recoveryGate(ThemeData theme) {
    final phone = _storedPhone;
    final hasPhone = phone != null && phone.isNotEmpty;
    final masked = hasPhone && phone.length >= 4
        ? '••••${phone.substring(phone.length - 4)}'
        : '';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(Icons.lock_clock_outlined, size: 18),
              const SizedBox(width: 6),
              Text('الاسترجاع', style: theme.textTheme.titleSmall),
              const Spacer(),
              Chip(
                label: Text(
                  hasPhone
                      ? 'متاح بالهاتف'
                      : RecoveryPath.isAvailable
                          ? 'بالبريد فقط'
                          : 'غير متاح',
                ),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            hasPhone
                ? 'حسابك مرتبط بالرقم $masked. لو ضاع هذا الهاتف أو نسيت الرمز، '
                    'استعده من «تحميل/تثبيت جديد» ← «استرجاع حساب على هذا الجهاز» '
                    'برقم الهاتف ومفتاح الاسترجاع الذي حفظته.'
                : RecoveryPath.disabledReason,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  List<Widget> _accountPanel(ThemeData theme) {
    final session = _session!;
    final coordinator = _coordinator;
    // الحالة المعروضة: المشتركة إن وُجدت، وإلا الخاصة بالشاشة.
    final ValueListenable<SyncStatus>? statusSrc =
        widget.cloud?.status ?? coordinator?.status;
    return <Widget>[
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(session.email, style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text('الجهاز: ${session.deviceId}',
                  style: theme.textTheme.bodySmall, textDirection: TextDirection.ltr),
              Text('إصدار المفتاح: ${session.keyVersion}'),
              const SizedBox(height: 12),
              if (statusSrc != null)
                ValueListenableBuilder<SyncStatus>(
                  valueListenable: statusSrc,
                  builder: (context, status, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            status.phase == SyncPhase.done
                                ? Icons.cloud_done_rounded
                                : status.phase == SyncPhase.offline
                                    ? Icons.cloud_off_rounded
                                    : status.phase == SyncPhase.syncing
                                        ? Icons.sync_rounded
                                        : Icons.cloud_queue_rounded,
                            size: 18,
                          ),
                          const SizedBox(width: 6),
                          Expanded(child: Text(status.label)),
                        ],
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton(
                        onPressed: status.isBusy
                            ? null
                            : () => widget.cloud?.syncNow() ?? coordinator?.syncNow(),
                        child: const Text('مزامنة الآن'),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.verified_user_outlined),
                title: const Text('التحقق الثنائي (TOTP)'),
                subtitle: const Text(
                  'اختياري — رمز من تطبيق المصادقة عند الدخول من جهاز جديد فقط',
                ),
                trailing: const Icon(Icons.chevron_left),
                onTap: () async {
                  final updated = await Navigator.of(context).push<AccountSession>(
                    MaterialPageRoute<AccountSession>(
                      builder: (_) => TotpScreen(
                        account: _account!,
                        session: _session!,
                      ),
                    ),
                  );
                  if (updated != null && mounted) {
                    setState(() => _session = updated);
                  }
                },
              ),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busyLabel == null ? _loadDevices : null,
                      child: const Text('أجهزتي'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busyLabel == null ? _changePassword : null,
                      child: const Text('تغيير كلمة المرور'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _openActivity,
                icon: const Icon(Icons.history, size: 18),
                label: const Text('سجل التعديلات والتعارضات'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busyLabel == null ? _disconnect : null,
                icon: const Icon(Icons.link_off_rounded, size: 18),
                label: const Text('قطع الاتصال بالسحابة (بياناتك تبقى)'),
              ),
            ],
          ),
        ),
      ),
      if (_devices.isNotEmpty)
        Card(
          child: Column(
            children: _devices.map((d) {
              final id = '${d['device_id']}';
              final revoked = d['revoked'] == true;
              final current = id == session.deviceId;
              return ListTile(
                leading: Icon(revoked ? Icons.block : Icons.smartphone),
                title: Text('${d['device_name'] ?? id}'),
                subtitle: Text(current ? 'هذا الجهاز' : id,
                    textDirection: TextDirection.ltr),
                trailing: revoked
                    ? const Text('ملغى')
                    : current
                        ? null
                        : TextButton(
                            onPressed: () => _revoke(id),
                            child: const Text('إلغاء'),
                          ),
              );
            }).toList(),
          ),
        ),
    ];
  }

  Widget _banner(String text, Color color) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: color.withValues(alpha: 0.4)),
          ),
          child: Text(text, style: TextStyle(color: color)),
        ),
      );

  Widget _recoveryKeyCard(ThemeData theme) => Card(
        color: theme.colorScheme.secondaryContainer,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text('مفتاح الاسترجاع — احفظه الآن',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              const SizedBox(height: 8),
              SelectableText(
                _freshRecoveryKey!,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 15),
              ),
              const SizedBox(height: 8),
              const Text(
                'هذا مفتاح استرجاع المفاتيح: يفتح بياناتك المشفّرة، ولا يُرسل إلى أي خادم. '
                'لكنه في حساب البريد لا يكفي وحده للدخول — الدخول يحتاج بريدك وكلمة مرورك. '
                'إن أردت استرجاعاً بلا بريد، أنشئ حساباً برقم الهاتف من الشاشة نفسها.',
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: _freshRecoveryKey!));
                  if (mounted) setState(() => _info = 'نُسخ المفتاح. الصقه في مكان آمن واحذفه من الحافظة.');
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: const Text('نسخ'),
              ),
              Text(
                'إصدار التشفير: ${Keyring.defaultIterations ~/ 1000}k',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      );
}
