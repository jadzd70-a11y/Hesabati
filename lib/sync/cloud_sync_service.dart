import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/app_database.dart';
import '../data/financial_scope.dart';
import '../data/owner_access.dart';
import 'account_service.dart';
import 'http_transport.dart';
import 'owner_service.dart';
import 'sync_coordinator.dart';

/// المزامنة السحابية على **مستوى التطبيق** لا على مستوى شاشة.
///
/// قبل هذا الملف كانت المزامنة تبدأ فقط بعد تسجيل دخول يدوي داخل شاشة
/// «الحساب والمزامنة»، وتتوقف بمجرّد مغادرتها. الآن:
///
///  * عند فتح التطبيق وفكّ قفل الحساب المحلي: تُستأنف الجلسة السحابية المحفوظة
///    (`resumeLocal` → تجديد الرمز → المفتاح الرئيسي من غلاف الجهاز) بلا كلمة مرور.
///  * يبدأ مؤقّت مزامنة دوري يبقى يعمل أثناء استعمال التطبيق في أي شاشة.
///  * كل فشل يتحوّل إلى حالة معروضة (بلا إنترنت / خطأ) ولا يفقد أي عملية.
///  * قطع الاتصال يوقف كل شيء ويُبقي البيانات.
class CloudSyncService {
  CloudSyncService({
    required this.service,
    this.config = SupabaseConfig.fromEnvironment,
    SupabaseRestClient? rest,
  }) : _rest = rest ?? SupabaseRestClient(config: config);

  final DatabaseService service;
  final SupabaseConfig config;
  final SupabaseRestClient _rest;

  CloudSyncService._withRest({
    required this.service,
    required this.config,
    required SupabaseRestClient rest,
  }) : _rest = rest;

  SyncCoordinator? _coordinator;
  AccountSession? _session;
  AccountService? _account;
  bool _booting = false;
  bool _disposed = false;

  /// حالة المزامنة الحيّة — تقرأها شاشة الحساب ويمكن لأي شاشة أخرى قراءتها.
  final ValueNotifier<SyncStatus> status =
      ValueNotifier<SyncStatus>(const SyncStatus.initial());

  /// حالة المالك — مصدرها الخادم. الشاشة الرئيسية تقرأها لإظهار الصفحتين.
  final ValueNotifier<OwnerStatus> owner =
      ValueNotifier<OwnerStatus>(const OwnerStatus());

  OwnerService? _ownerService;

  OwnerService get ownerService => _ownerService ??=
      OwnerService(rest: _rest, service: service);

  /// هوية المالك الموثّقة (فارغة ⇒ لا وصول لصفحتي الترقيم والسلع).
  String? get ownerUid {
    final status = owner.value;
    final current = _session;
    if (!status.isOwner) return null;
    if (current == null || status.userId != current.userId) return null;
    return status.userId;
  }

  /// إعادة التحقق من صلاحية المالك (زر في الإعدادات / بعد الدخول).
  Future<OwnerStatus> refreshOwner() async {
    final s = _session;
    if (s == null) {
      owner.value = const OwnerStatus(isOwner: false);
      return owner.value;
    }
    final result = await ownerService.verify(userId: s.userId, accessToken: s.accessToken);
    if (!_disposed) owner.value = result;
    return result;
  }

  bool get isLinked => _session != null;

  /// المزامنة موقوفة لأن البيانات المحلية تخصّ حساباً سابقاً (لا رفع ولا سحب).
  bool get scopeBlocked => _coordinator?.scopeBlocked ?? false;

  /// تصفير **البيانات المالية المحلية فقط** ثم بدء المزامنة.
  /// لا يمسّ: الحساب السحابي، الجلسة، المفاتيح، أو إعدادات اللغة/المظهر.
  Future<void> resetLocalFinancialData() async {
    final s = _session;
    if (s == null) return;
    final db = await service.database;
    await FinancialScope.reset(db, userId: s.userId);
    final c = _coordinator;
    if (c != null) {
      await c.resolveScope();
    } else {
      await _start(s);
    }
    if (!_disposed) status.value = _coordinator?.status.value ?? status.value;
  }

  /// ربط النطاق بالحساب بلا حذف (المستخدم اختار الاحتفاظ بالبيانات القديمة).
  Future<void> keepLocalDataForScope() async {
    final s = _session;
    if (s == null) return;
    final db = await service.database;
    await FinancialScope.bind(db, s.userId);
    final c = _coordinator;
    if (c != null) {
      await c.resolveScope();
    } else {
      await _start(s);
    }
  }
  bool get isConfigured => config.isConfigured;
  AccountSession? get session => _session;

  AccountService get account =>
      _account ??= AccountService(rest: _rest, db: service);

  SupabaseRestClient get rest => _rest;

  /// استئناف الجلسة المحفوظة (بلا كلمة مرور) وبدء المزامنة الدورية.
  ///
  /// لا يرمي أبداً: أي فشل يعني «لا سحابة الآن» والبيانات المحلية تعمل.
  Future<void> boot() async {
    if (!isConfigured || _booting) return;
    _booting = true;
    try {
      if (_session == null) {
        _session = await account.resumeLocal();
      }
      if (_session != null) {
        await _start(_session!);
      } else if (!_disposed) {
        final pending = await _pending();
        status.value = SyncStatus(
          phase: SyncPhase.idle,
          pending: pending,
          lastSyncAt: null,
        );
      }
    } catch (e) {
      if (_disposed) return;
      // لا شبكة أو جلسة ملغاة: تبقى الحالة «محلي فقط» مع رسالة تُعرض للمستخدم.
      status.value = SyncStatus(
        phase: SyncPhase.offline,
        pending: await _pending(),
        message: 'تعذّر استئناف الجلسة السحابية ($e)',
      );
    } finally {
      _booting = false;
    }
  }

  /// ربط جلسة جديدة بعد تسجيل أو دخول ناجح داخل الشاشة.
  void attach(AccountSession session) {
    _session = session;
    _start(session);
  }

  /// إيقاف المزامنة والانفصال عن السحابة **بلا حذف أي بيانات**.
  Future<void> detach() async {
    _coordinator?.dispose();
    _coordinator = null;
    _session = null;
    await account.signOut();
    if (!_disposed) owner.value = const OwnerStatus(isOwner: false);
    final pending = await _pending();
    if (!_disposed) {
      status.value = SyncStatus(phase: SyncPhase.idle, pending: pending);
    }
  }

  Future<void> syncNow() async {
    // رمز الوصول يعيش ساعة: نجدّده قبل الجولة بدل أن تفشل بـ401 بصمت.
    final current = _session;
    if (current != null && AccountService.isSessionExpired(current)) {
      try {
        final renewed = await account.resumeLocal();
        if (renewed != null) {
          _session = renewed;
          await _start(renewed);
        }
      } catch (_) {
        // بلا شبكة: تبقى الجولة الحالية، ويُعاد المحاولة في الدورة التالية.
      }
    }
    var coordinator = _coordinator;
    if (coordinator == null) {
      // لم تُستأنف الجلسة بعد: نستأنفها ثم **ننتظر الجولة** التي بدأها الربط،
      // بدل أن يعود «مزامنة الآن» قبل أن يُرفع شيء.
      await boot();
      coordinator = _coordinator;
      if (coordinator == null) return;
    }
    // `syncNow` في المنسّق تُعيد الجولة الجارية نفسها، فانتظارها انتظار حقيقي.
    final result = await coordinator.syncNow();
    if (!_disposed) status.value = result;
  }

  Future<void> _start(AccountSession session) async {
    if (_disposed) return;
    _coordinator?.dispose();
    final coordinator = SyncCoordinator(
      service: service,
      account: session,
      rest: _rest,
    );
    _coordinator = coordinator;
    coordinator.status.addListener(_mirror);
    status.value = coordinator.status.value;
    await coordinator.start();
    if (!_disposed) status.value = coordinator.status.value;
    // التحقق من المالك بعد بدء الجلسة — لا يعطّل المزامنة ولا يفشل عند انقطاع الشبكة.
    unawaited(_verifyOwner(session));
  }

  Future<void> _verifyOwner(AccountSession session) async {
    try {
      final result = await ownerService.verify(
        userId: session.userId,
        accessToken: session.accessToken,
      );
      if (!_disposed) owner.value = result;
    } catch (e) {
      if (!_disposed) owner.value = OwnerStatus(isOwner: false, userId: session.userId, error: '$e');
    }
  }

  void _mirror() {
    if (_disposed) return;
    final coordinator = _coordinator;
    if (coordinator != null) {
      status.value = coordinator.status.value;
    }
  }

  Future<int> _pending() async {
    try {
      final db = await service.database;
      return await account.log.pendingCount(db);
    } catch (_) {
      return 0;
    }
  }

  void dispose() {
    _disposed = true;
    _coordinator?.status.removeListener(_mirror);
    _coordinator?.dispose();
    _coordinator = null;
    status.dispose();
    owner.dispose();
  }

  /// لاختبارات الوحدة: بناء الخدمة على عميل REST جاهز (بدون قراءة المتغيّرات).
  static CloudSyncService forTest({
    required DatabaseService service,
    required SupabaseRestClient rest,
  }) =>
      CloudSyncService._withRest(
        service: service,
        config: rest.config,
        rest: rest,
      );
}
