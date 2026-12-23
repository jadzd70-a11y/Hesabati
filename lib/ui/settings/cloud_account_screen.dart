import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/i18n.dart';
import '../../crypto/keyring.dart';
import '../../data/app_database.dart';
import '../../data/owner_access.dart';
import '../../data/recovery_availability.dart';
import '../../sync/account_service.dart';
import '../../sync/oauth_channel.dart';
import '../../sync/oauth_link.dart';
import '../../sync/http_transport.dart';
import '../../sync/cloud_sync_service.dart';
import '../../sync/sync_coordinator.dart';
import 'financial_reset_dialog.dart';
import 'totp_screen.dart';
import 'activity_screen.dart';
import 'cloud_phone_account_screen.dart';
import 'cloud_recovery_screen.dart';

/// شاشة الحساب السحابي: تسجيل، دخول، استرجاع، أجهزة، تدوير مفاتيح، مزامنة.
///
/// شاشة **إضافية** لا تغيّر أي شاشة مالية. إن لم يُضبط المشروع (URL + anon key)
/// تعرض الحالة بوضوح وتترك كل الوظائف المحلية تعمل كما هي.

/// نص ثنائي اللغة خاص بهذه الشاشة (العربية مصدر، والفرنسية ترجمة).
String ct(String ar, String fr) =>
    AppLanguage.instance.value == AppLang.ar ? ar : fr;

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
  String? _ownerNote;
  String? _freshRecoveryKey;
  String? _storedPhone;
  List<Map<String, Object?>> _devices = const <Map<String, Object?>>[];

  /// الربط المحلي لهوية المالك (تشخيصي — يُقرأ من `_sync_state`).
  String? _boundOwner;
  bool _ownerBusy = false;

  String get _deviceName {
    final host = Platform.operatingSystem;
    return host == 'android' ? ct('هاتف أندرويد', 'Téléphone Android') : ct('جهاز', 'Appareil');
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
    WidgetsBinding.instance.addPostFrameCallback((_) => _reloadOwnerBinding());
  }

  /// يقرأ الهوية المرتبطة محلياً (لعرض الفرق بين `auth.uid` والربط المحلي).
  Future<void> _reloadOwnerBinding() async {
    try {
      final db = await widget.service.database;
      final bound = await OwnerAccess.boundOwner(db);
      if (!mounted) return;
      setState(() => _boundOwner = bound);
    } catch (_) {
      // قراءة تشخيصية فقط — لا تُفشل الشاشة.
    }
  }

  /// تحقق صريح من صلاحية المالك بضغطة واحدة، ويُظهر النتيجة/الخطأ الحقيقي.
  Future<void> _recheckOwner() async {
    final cloud = widget.cloud;
    if (cloud == null || _ownerBusy) return;
    setState(() {
      _ownerBusy = true;
      _ownerNote = null;
    });
    try {
      final status = await cloud.refreshOwner();
      await _reloadOwnerBinding();
      if (!mounted) return;
      final reason = status.error ?? ct('لا صف للمالك في owner_identities', 'aucune ligne propriétaire');
      setState(() {
        _ownerBusy = false;
        _ownerNote = status.isOwner
            ? ct('تم التأكيد: هذا الحساب مالك — الصفحتان مفعّلتان الآن.',
                'Confirmé : ce compte est propriétaire — les deux pages sont activées.')
            : ct('لم يؤكّد الخادم صلاحية المالك. السبب: $reason',
                'Le serveur n’a pas confirmé le propriétaire. Cause : $reason');
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _ownerBusy = false;
        _ownerNote = ct('فشل التحقق: $e', 'Échec de la vérification : $e');
      });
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
  Future<void> _linkGoogle() => _guard(ct('ربط Gmail', 'Lier Gmail'), () async {
        final current = _session;
        if (current == null) {
          setState(() => _error = ct('سجّل الدخول أولاً ثم اربط Gmail.', 'Connectez-vous d’abord, puis liez Gmail.'));
          return;
        }
        final before = current.userId;
        final pkce = OAuthLink.generatePkce();
        final url = OAuthLink.authorizeUri(
          supabaseUrl: widget.config.url,
          pkce: pkce,
        ).toString();

        if (!await OAuthChannel.open(url)) {
          setState(() => _error = ct('تعذّر فتح المتصفح.', 'Impossible d’ouvrir le navigateur.'));
          return;
        }
        final callback = await OAuthChannel.awaitCallback(const Duration(minutes: 3));
        if (callback == null) {
          setState(() => _error = ct('انتهت مهلة الربط. حسابك وبياناتك كما هي.', 'Délai de liaison dépassé. Votre compte et vos données sont intacts.'));
          return;
        }
        final code = OAuthLink.codeFrom(callback);
        if (code == null) {
          setState(() => _error = ct('أُلغي الربط أو رُفض. لم يتغيّر شيء.', 'Liaison annulée ou refusée. Rien n’a changé.'));
          return;
        }

        final SupabaseSession linked;
        try {
          linked = await _rest.exchangePkceCode(
            authCode: code,
            codeVerifier: pkce.verifier,
          );
        } on HttpTransportException catch (e) {
          setState(() => _error = ct('تعذّر إتمام الربط (${e.statusCode}). لم يُنشأ حساب.', 'Échec de la liaison (${e.statusCode}). Aucun compte n’a été créé.'));
          return;
        }

        if (linked.userId != before) {
          setState(() => _error = ct('هذا البريد مرتبط بحساب آخر — لم يُغيَّر شيء.', 'Cet e-mail est lié à un autre compte — rien n’a changé.'));
          return;
        }
        setState(() => _info = ct('تم ربط Gmail بنفس الحساب.', 'Gmail a été lié au même compte.'));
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
          ? ct('لا يوجد اتصال بالإنترنت. كل بياناتك محفوظة على الجهاز، وسيعاد المحاولة.', 'Pas de connexion Internet. Vos données restent sur l’appareil ; nouvelle tentative automatique.')
          : e.message);
    } on AccountException catch (e) {
      setState(() => _error = e.message);
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busyLabel = null);
    }
  }

  Future<void> _register() => _guard(ct('إنشاء الحساب', 'Créer le compte'), () async {
        final result = await _account!.registerIdempotent(
          email: _email.text.trim(),
          password: _password.text,
          deviceName: _deviceName,
        );
        setState(() {
          _session = result.session;
          _freshRecoveryKey = result.recoveryKeyText;
          if (result.outcome == RegistrationOutcome.recoveredAfterRetry) {
            _info = ct('كان الحساب قد أُنشئ في محاولة سابقة ضاع ردّها — استُعيد '
                'ولم يُنشأ حساب ثانٍ. مفتاح الاسترجاع القديم لم يُعرض؛ '
                'أصدر مفتاحاً جديداً من الأسفل.', 'Le compte avait été créé lors d’une tentative dont la réponse a été perdue — il a été récupéré et aucun second compte n’a été créé. L’ancienne clé de récupération n’a pas été affichée ; générez une nouvelle clé ci-dessous.');
          } else if (result.reusedExistingKeys) {
            _info = ct('استُخدمت حزمة المفاتيح الموجودة على الخادم (نفس المفتاح الرئيسي).', 'Le trousseau existant sur le serveur a été utilisé (même clé maîtresse).');
          }
        });
        _startSync(result.session);
      });

  Future<void> _login() => _guard(ct('تسجيل الدخول', 'Se connecter'), () async {
        final session = await _account!.login(
          email: _email.text.trim(),
          password: _password.text,
          deviceName: _deviceName,
        );
        setState(() => _session = session);
        _startSync(session);
      });

  /// إنشاء حساب برقم الهاتف — المسار الذي يضمن استرجاعاً حقيقياً لاحقاً.
  Future<void> _registerWithPhone() => _guard(ct('إنشاء حساب بالهاتف', 'Créer un compte par téléphone'), () async {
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
  Future<void> _recover() => _guard(ct('استرجاع الحساب', 'Récupérer le compte'), () async {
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
          _info = ct('تم استرجاع الحساب على هذا الجهاز. ستبدأ المزامنة الآن.', 'Compte récupéré. La synchronisation démarre.');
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
        return ct('تمت حماية حسابك: البيانات مرفوعة ومتزامنة.', 'Compte protégé : les données sont envoyées et synchronisées.');
      }
      return ct(
        'تم إنشاء الحساب، لكن الرفع لم يكتمل (${status.label}). '
            'ستُكمل المزامنة تلقائياً عند توفر الشبكة.',
        'Compte créé, mais l’envoi est incomplet (${status.label}). '
            'La synchronisation se terminera automatiquement dès le retour du réseau.',
      );
    } finally {
      coordinator.dispose();
    }
  }

  /// التحقق بخطوتين — الشاشة كانت موجودة لكن بلا مدخل؛ نُعيد ربطها.
  Future<void> _openTotp() async {
    final account = _account;
    final session = _session;
    if (account == null || session == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => TotpScreen(account: account, session: session),
      ),
    );
    if (mounted) setState(() => _info = ct('تم تحديث إعداد التحقق بخطوتين', 'Réglage de la double authentification mis à jour'));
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
  Future<void> _changePassword() => _guard(ct('تغيير كلمة المرور', 'Changer le mot de passe'), () async {
        final session = _session;
        if (session == null) return;
        final current = _password.text;
        if (current.isEmpty) {
          setState(() => _error = ct('أدخل كلمة المرور الحالية في الحقل أعلاه أولاً.', 'Saisissez d’abord le mot de passe actuel ci-dessus.'));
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
          _info = ct('تغيّرت كلمة المرور. بياناتك ومفاتيحك لم تتغيّر، والقديمة لم تعد تعمل.', 'Mot de passe modifié. Données et clés inchangées ; l’ancien ne fonctionne plus.');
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
          title: Text(ct('كلمة مرور جديدة', 'Nouveau mot de passe')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: controller,
                obscureText: true,
                decoration: InputDecoration(labelText: ct('كلمة المرور الجديدة', 'Le nouveau mot de passe')),
              ),
              TextField(
                controller: confirm,
                obscureText: true,
                decoration: InputDecoration(labelText: ct('تأكيد الكلمة', 'Confirmer le mot de passe')),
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
              child: Text(ct('إلغاء', 'Annuler')),
            ),
            FilledButton(
              onPressed: () {
                final value = controller.text;
                if (value.length < 8) {
                  setDialogState(() => error = ct('8 محارف على الأقل', '8 caractères minimum'));
                  return;
                }
                if (value != confirm.text) {
                  setDialogState(() => error = ct('الكلمتان غير متطابقتين', 'Les mots de passe ne correspondent pas'));
                  return;
                }
                Navigator.of(context).pop(value);
              },
              child: Text(ct('تغيير', 'Changer')),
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
  Future<void> _disconnect() => _guard(ct('قطع الاتصال', 'Dissocier'), () async {
        final ok = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(ct('قطع الاتصال بالسحابة؟', 'Dissocier du cloud ?')),
            content: Text(
              ct('سيتوقف هذا الجهاز عن المزامنة ويُمسح رمز الجلسة من الجهاز. '
              'كل أرقامك وسجلاتك تبقى كما هي، ويمكنك إعادة الربط بكلمة المرور في أي وقت.', 'Cet appareil cessera de se synchroniser et le jeton de session sera effacé. Tous vos chiffres et registres restent intacts ; vous pouvez vous relier à tout moment avec le mot de passe.'),
            ),
            actions: <Widget>[
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: Text(ct('إلغاء', 'Annuler')),
              ),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(true),
                child: Text(ct('قطع الاتصال', 'Dissocier')),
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
          _info = ct('تم قطع الاتصال. بياناتك على هذا الجهاز سليمة كما هي.', 'Dissocié. Vos données sur cet appareil restent intactes.');
        });
      });

  Future<void> _loadDevices() => _guard(ct('تحديث الأجهزة', 'Actualiser les appareils'), () async {
        final session = _session!;
        final list = await _account!.devices(SupabaseSession(
          accessToken: session.accessToken,
          refreshToken: '',
          userId: session.userId,
          email: session.email,
        ));
        setState(() => _devices = list);
      });

  Future<void> _revoke(String deviceId) => _guard(ct('إلغاء الجهاز', 'Révoquer l’appareil'), () async {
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
              ? ct('تم إلغاء الجهاز. تنبيه: لديك $pending عملية غير مرفوعة على هذا الجهاز.', 'Appareil révoqué. Attention : $pending opération(s) non envoyée(s) depuis cet appareil.')
              : ct('تم إلغاء الجهاز.', 'Appareil révoqué.');
        });
        await _loadDevices();
      });

  /// إصدار مفتاح استرجاع جديد — معطّل حتى يُثبت مسار الاسترجاع.
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final configured = widget.config.isConfigured;

    return Scaffold(
      appBar: AppBar(title: Text(ct('الحساب والمزامنة', 'Compte et synchronisation'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          if (!configured) _notConfigured(theme),
          if (configured && _session != null && (widget.cloud?.scopeBlocked ?? false))
            _scopeBanner(theme),
          if (configured && _session == null) ..._authForm(theme),
          if (configured && _session != null) ..._accountPanel(theme),
          if (_error != null) _banner(_error!, Colors.red.shade700),
          if (_info != null) _banner(_info!, Colors.green.shade700),
          if (_freshRecoveryKey != null) _recoveryKeyCard(theme),
        ],
      ),
    );
  }

  /// لافتة النطاق: البيانات المحلية تخصّ حساباً سابقاً ⇒ المزامنة محجوبة.
  Widget _scopeBanner(ThemeData theme) => Card(
        color: Colors.amber.shade50,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(ct('بيانات مالية على هذا الجهاز تخصّ حساباً سابقاً',
                      'Des données financières proviennent d’un compte précédent'),
                  style: theme.textTheme.titleSmall),
              const SizedBox(height: 6),
              Text(ct('المزامنة متوقفة عمداً: لا رفع ولا سحب قبل حسم النطاق، '
                      'فلا تنتقل بيانات الحساب القديم إلى هذا الحساب.',
                      'La synchronisation est suspendue : aucun envoi ni réception avant '
                      'd’avoir tranché, pour ne pas mêler les données de l’ancien compte.'),
                  style: theme.textTheme.bodySmall),
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilledButton.icon(
                  onPressed: _busyLabel == null ? _openScopeDialog : null,
                  icon: const Icon(Icons.cleaning_services_rounded, size: 18),
                  label: Text(ct('عرض المصادر وتصفير البيانات القديمة',
                      'Voir les sources et effacer les anciennes données')),
                ),
              ),
            ],
          ),
        ),
      );

  Future<void> _openScopeDialog() async {
    final cloud = widget.cloud;
    if (cloud == null) return;
    final decision = await showFinancialResetDialog(context, service: widget.service);
    if (!mounted) return;
    switch (decision) {
      case ScopeDecision.wipe:
        await cloud.resetLocalFinancialData();
        if (mounted) {
          setState(() => _info = ct('صُفّرت البيانات المالية القديمة. الأرصدة الآن 0.00.',
              'Anciennes données effacées. Soldes à 0,00.'));
        }
        break;
      case ScopeDecision.keep:
        await cloud.keepLocalDataForScope();
        if (mounted) {
          setState(() => _info = ct('ربطت البيانات المحلية بهذا الحساب (بلا حذف).',
              'Données locales rattachées à ce compte (sans effacement).'));
        }
        break;
      case ScopeDecision.cancel:
        break;
    }
    if (mounted) setState(() {});
  }

  Widget _notConfigured(ThemeData theme) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(ct('المزامنة السحابية غير مهيأة في هذه النسخة', 'Synchronisation cloud non configurée dans cette version'),
                  style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              Text(
                ct('التطبيق يعمل بالكامل على جهازك: كل الأرصدة والتقارير والنسخ الاحتياطي '
                'تعمل الآن. لتفعيل الحساب والمزامنة، تُبنى النسخة بعنوان المشروع '
                'ومفتاحه العام (SUPABASE_URL و SUPABASE_ANON_KEY) عبر إعدادات البناء الآمنة.', 'L’application fonctionne entièrement sur votre appareil : soldes, rapports et sauvegardes fonctionnent déjà. Pour activer le compte et la synchronisation, la version doit être compilée avec l’URL et la clé publique du projet (SUPABASE_URL et SUPABASE_ANON_KEY) via les réglages de build sécurisés.'),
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
            title: Text(ct('اربط Gmail بالحساب الحالي', 'Lier Gmail au compte actuel')),
            subtitle: Text(ct('للمصادقة فقط — البيانات تبقى مشفّرة', 'Authentification uniquement — les données restent chiffrées')),
            onTap: _busyLabel == null ? _linkGoogle : null,
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(ct('الحساب', 'Compte'), style: theme.textTheme.titleMedium),
                const SizedBox(height: 12),
                TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(labelText: ct('البريد الإلكتروني', 'E-mail')),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _password,
                  obscureText: true,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(labelText: ct('كلمة المرور', 'Mot de passe')),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: _busyLabel == null ? _register : null,
                  child: Text(_busyLabel == ct('إنشاء الحساب', 'Créer le compte') ? '…' : ct('إنشاء حساب جديد', 'Créer un nouveau compte')),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: _busyLabel == null ? _login : null,
                  child: Text(ct('تسجيل الدخول', 'Se connecter')),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _busyLabel == null ? _registerWithPhone : null,
                  icon: const Icon(Icons.phone_iphone, size: 18),
                  label: Text(ct('إنشاء حساب برقم الهاتف (دخول سهل)', 'Créer un compte par téléphone (connexion facile)')),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _busyLabel == null ? _recover : null,
                  icon: const Icon(Icons.key_outlined, size: 18),
                  label: Text(ct('استرجاع حساب على هذا الجهاز', 'Récupérer un compte sur cet appareil')),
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
              Text(ct('الاسترجاع', 'Récupération'), style: theme.textTheme.titleSmall),
              const Spacer(),
              Chip(
                label: Text(
                  hasPhone
                      ? ct('متاح بالهاتف', 'Disponible par téléphone')
                      : RecoveryPath.isAvailable
                          ? ct('بالبريد فقط', 'Par e-mail uniquement')
                          : ct('غير متاح', 'Non disponible'),
                ),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            hasPhone
                ? ct('حسابك مرتبط بالرقم $masked. لو ضاع هذا الهاتف أو نسيت الرمز، '
                    'استعده من «تحميل/تثبيت جديد» ← «استرجاع حساب على هذا الجهاز» '
                    'برقم الهاتف ومفتاح الاسترجاع الذي حفظته.', 'Votre compte est lié au numéro $masked. En cas de perte du téléphone ou d’oubli du code, récupérez-le via « Télécharger/Installer à nouveau » → « Récupérer un compte sur cet appareil » avec le numéro de téléphone et la clé de récupération que vous avez conservée.')
                : RecoveryPath.disabledReason,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }

  /// بطاقة تشخيص المالك — تجيب داخل التطبيق عن: هل الحساب مرتبط في
  /// `owner_identities`؟ وهل `owner_uid` = `auth.uid()`؟ وما الخطأ الحقيقي؟
  Widget _ownerCard(ThemeData theme) {
    final cloud = widget.cloud;
    final session = _session;
    if (cloud == null) {
      return Card(
        child: ListTile(
          leading: const Icon(Icons.info_outline),
          title: Text(ct('خدمة المزامنة غير مهيّأة', 'Synchronisation non configurée')),
          subtitle: Text(
            ct('لا يمكن التحقق من صلاحية المالك في هذه النسخة.',
                'Impossible de vérifier le propriétaire dans cette version.'),
            style: theme.textTheme.bodySmall,
          ),
        ),
      );
    }
    String sourceLabel(OwnerCheckSource s) {
      switch (s) {
        case OwnerCheckSource.rpc:
          return ct('الخادم — دالة is_owner', 'Serveur — fonction is_owner');
        case OwnerCheckSource.table:
          return ct('الخادم — جدول owner_identities', 'Serveur — table owner_identities');
        case OwnerCheckSource.cache:
          return ct('تحقق محفوظ محلياً (بلا إنترنت)', 'Vérification en cache (hors ligne)');
        case OwnerCheckSource.none:
          return ct('لم يتم التحقق بعد', 'Pas encore vérifié');
      }
    }

    String short(String? id) =>
        (id == null || id.length < 8) ? (id ?? '—') : '${id.substring(0, 8)}…';

    return ValueListenableBuilder<OwnerStatus>(
      valueListenable: cloud.owner,
      builder: (context, status, _) {
        final matches = session != null && status.userId == session.userId;
        final ok = status.isOwner && matches;
        final boundMismatch =
            _boundOwner != null && session != null && _boundOwner != session.userId;
        final color = ok ? const Color(0xFF2E7D32) : const Color(0xFFB71C1C);
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      ok ? Icons.verified_user_rounded : Icons.gpp_maybe_rounded,
                      color: color,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        ct('حساب المالك — لوحة الترقيم والسلع',
                            'Compte propriétaire — Pages véhicules et marchandises'),
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  ok
                      ? ct('مؤكَّد من الخادم ✔ — التبويبان ظاهران الآن.',
                          'Confirmé par le serveur ✔ — les deux onglets sont visibles.')
                      : ct('غير مؤكَّد — التبويبان مخفيان.',
                          'Non confirmé — les deux onglets sont masqués.'),
                  style: theme.textTheme.bodyMedium?.copyWith(color: color),
                ),
                const SizedBox(height: 8),
                Text(
                  '${ct('auth.uid', 'auth.uid')}: ${short(session?.userId)}'
                  '\n${ct('الموثَّق', 'Vérifié')}: ${short(status.userId)}'
                  '\n${ct('الربط المحلي', 'Liaison locale')}: ${short(_boundOwner)}',
                  style: theme.textTheme.bodySmall,
                  textDirection: TextDirection.ltr,
                ),
                Text(
                  '${ct('المصدر', 'Source')}: ${sourceLabel(status.source)}',
                  style: theme.textTheme.bodySmall,
                ),
                if (status.verifiedAt != null)
                  Text(
                    '${ct('آخر تحقق', 'Dernière vérification')}: '
                    '${status.verifiedAt!.toLocal().toString().substring(0, 19)}',
                    style: theme.textTheme.bodySmall,
                    textDirection: TextDirection.ltr,
                  ),
                if (boundMismatch) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    ct('الربط المحلي يخصّ حساباً آخر — لن تُفتح الصفحتان.',
                        'La liaison locale appartient à un autre compte — pages fermées.'),
                    style: theme.textTheme.bodySmall?.copyWith(color: const Color(0xFFB71C1C)),
                  ),
                ],
                if (status.error != null) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    status.error!,
                    style: theme.textTheme.bodySmall?.copyWith(color: const Color(0xFFB71C1C)),
                  ),
                ],
                if (_ownerNote != null) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(_ownerNote!, style: theme.textTheme.bodySmall),
                ],
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: _ownerBusy ? null : _recheckOwner,
                  icon: _ownerBusy
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(ct('إعادة التحقق من صلاحية المالك', 'Revérifier le propriétaire')),
                ),
              ],
            ),
          ),
        );
      },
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
              Text(ct('الجهاز: ${session.deviceId}', 'Appareil : ${session.deviceId}'),
                  style: theme.textTheme.bodySmall, textDirection: TextDirection.ltr),
              Text(ct('إصدار المفتاح: ${session.keyVersion}', 'Version de clé : ${session.keyVersion}')),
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
                        child: Text(ct('مزامنة الآن', 'Synchroniser maintenant')),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busyLabel == null ? _loadDevices : null,
                      child: Text(ct('أجهزتي', 'Mes appareils')),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busyLabel == null ? _changePassword : null,
                      child: Text(ct('تغيير كلمة المرور', 'Changer le mot de passe')),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: (_account == null || _busyLabel != null) ? null : _openTotp,
                icon: const Icon(Icons.security_rounded, size: 18),
                label: Text(ct('التحقق بخطوتين (TOTP)', 'Double authentification (TOTP)')),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _openActivity,
                icon: const Icon(Icons.history, size: 18),
                label: Text(ct('سجل التعديلات والتعارضات', 'Journal des modifications et conflits')),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busyLabel == null ? _disconnect : null,
                icon: const Icon(Icons.link_off_rounded, size: 18),
                label: Text(ct('قطع الاتصال بالسحابة (بياناتك تبقى)', 'Dissocier du cloud (données conservées)')),
              ),
            ],
          ),
        ),
      ),
      _ownerCard(theme),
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
                subtitle: Text(current ? ct('هذا الجهاز', 'Cet appareil') : id,
                    textDirection: TextDirection.ltr),
                trailing: revoked
                    ? Text(ct('ملغى', 'Révoqué'))
                    : current
                        ? null
                        : TextButton(
                            onPressed: () => _revoke(id),
                            child: Text(ct('إلغاء', 'Annuler')),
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
              Text(ct('مفتاح الاسترجاع — احفظه الآن', 'Clé de récupération — conservez-la'),
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              const SizedBox(height: 8),
              SelectableText(
                _freshRecoveryKey!,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 15),
              ),
              const SizedBox(height: 8),
              Text(
                ct('هذا مفتاح استرجاع المفاتيح: يفتح بياناتك المشفّرة، ولا يُرسل إلى أي خادم. '
                'لكنه في حساب البريد لا يكفي وحده للدخول — الدخول يحتاج بريدك وكلمة مرورك. '
                'إن أردت استرجاعاً بلا بريد، أنشئ حساباً برقم الهاتف من الشاشة نفسها.', 'C’est la clé de récupération du trousseau : elle ouvre vos données chiffrées et n’est envoyée à aucun serveur. Mais avec un compte e-mail, elle ne suffit pas pour se connecter — il faut votre e-mail et votre mot de passe. Pour une récupération sans e-mail, créez un compte par téléphone depuis le même écran.'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: _freshRecoveryKey!));
                  if (mounted) setState(() => _info = ct('نُسخ المفتاح. الصقه في مكان آمن واحذفه من الحافظة.', 'Clé copiée. Collez-la en lieu sûr puis videz le presse-papiers.'));
                },
                icon: const Icon(Icons.copy_rounded, size: 18),
                label: Text(ct('نسخ', 'Copier')),
              ),
              Text(
                ct('إصدار التشفير: ${Keyring.defaultIterations ~/ 1000}k', 'Chiffrement : ${Keyring.defaultIterations ~/ 1000}k'),
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
        ),
      );
}
