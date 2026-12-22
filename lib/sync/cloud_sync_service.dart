import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/app_database.dart';
import 'account_service.dart';
import 'http_transport.dart';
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

  bool get isLinked => _session != null;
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
        _start(_session!);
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
          _start(renewed);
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

  void _start(AccountSession session) {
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
    coordinator.start();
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
