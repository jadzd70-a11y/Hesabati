/// منسّق المزامنة التلقائية: يعمل بلا إنترنت، ويحاول عند توفره.
///
/// لا يعتمد على أي حزمة اتصال: كل محاولة تفشل تُعامل كـ"بلا شبكة" ويُعاد
/// جدولتها، والعمليات تبقى في الطابور المحلي.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import '../data/app_database.dart';
import '../data/financial_scope.dart';
import '../data/ledger_invariants.dart';
import 'account_service.dart';
import 'backfill.dart';
import 'http_transport.dart';
import 'op_log.dart';
import 'sync_engine.dart';

enum SyncPhase { idle, syncing, done, offline, error }

@immutable
class SyncStatus {
  final SyncPhase phase;
  final int pending;
  final DateTime? lastSyncAt;
  final String? message;

  const SyncStatus({
    required this.phase,
    required this.pending,
    this.lastSyncAt,
    this.message,
  });

  const SyncStatus.initial()
      : phase = SyncPhase.idle,
        pending = 0,
        lastSyncAt = null,
        message = null;

  bool get isBusy => phase == SyncPhase.syncing;

  String get label {
    switch (phase) {
      case SyncPhase.idle:
        return pending == 0 ? 'كل شيء محفوظ' : 'بانتظار المزامنة ($pending)';
      case SyncPhase.syncing:
        return 'جارٍ المزامنة…';
      case SyncPhase.done:
        return 'تمت المزامنة';
      case SyncPhase.offline:
        return 'بلا إنترنت — سيعاد المحاولة ($pending محفوظة)';
      case SyncPhase.error:
        return message ?? 'تعذرت المزامنة';
    }
  }
}

class SyncCoordinator {
  SyncCoordinator({
    required this.service,
    required this.account,
    required this.rest,
    this.log = const OpLog(),
  }) {
    // الربط بالسحابة يعني أن سجل النشاط صار معنىً مشتركاً بين الأجهزة:
    // يُسجَّل كل حدث تدقيق كعملية مزامنة (الأحداث المحلية البحتة مستثناة).
    service.syncAudit = true;
  }

  final DatabaseService service;
  final AccountSession account;
  final SupabaseRestClient rest;
  final OpLog log;

  final ValueNotifier<SyncStatus> status =
      ValueNotifier<SyncStatus>(const SyncStatus.initial());

  Timer? _timer;
  bool _disposed = false;

  /// هل أُوقفت المزامنة لأن البيانات المحلية تخصّ حساباً سابقاً؟
  /// (حماية صريحة: لا رفع ولا سحب قبل حسم النطاق.)
  bool _scopeBlocked = false;
  bool get scopeBlocked => _scopeBlocked;
  Future<SyncStatus>? _inflight;

  /// بعد الإغلاق لا يُكتب في الحالة المرصودة إطلاقاً (طلب متأخر كان يرمي).
  void _set(SyncStatus next) {
    if (_disposed) return;
    status.value = next;
  }

  /// وتيرة سريعة تُستخدم أثناء وجود عمليات غير مرفوعة: أول عملية في حساب
  /// جديد تُرفع خلال ثوانٍ بدل انتظار الدورة الكاملة.
  static const Duration fastInterval = Duration(seconds: 5);

  Duration _slowInterval = const Duration(seconds: 45);
  Duration _currentInterval = const Duration(seconds: 45);

  /// يبدأ محاولات دورية. كل محاولة قصيرة ولا تعطّل الواجهة.
  ///
  /// قبل أي محاولة: يتحقق أن البيانات المحلية تخصّ هذا الحساب. إن كانت لصالح
  /// حساب سابق، **لا يبدأ المزامنة إطلاقاً** (لا رفع لبيانات قديمة، ولا سحب
  /// فوقها)، ويعرض الحالة على المستخدم لتصفيرها بالخيار الصريح.
  Future<void> start({Duration interval = const Duration(seconds: 45)}) async {
    if (_disposed) return;
    stop();
    final db = await service.database;
    if (await FinancialScope.needsReset(db, account.userId)) {
      _scopeBlocked = true;
      _set(SyncStatus(
        phase: SyncPhase.error,
        pending: await log.pendingCount(db),
        lastSyncAt: status.value.lastSyncAt,
        message: 'بيانات مالية على هذا الجهاز تخصّ حساباً سابقاً — '
            'لم تُبدأ المزامنة، ولم يُرفع شيء. صفّرها من «الحساب والمزامنة».',
      ));
      return;
    }
    _scopeBlocked = false;
    _slowInterval = interval;
    _currentInterval = interval;
    _timer = Timer.periodic(_currentInterval, (_) => syncNow());
    syncNow();
  }

  /// بعد تصفير البيانات المالية القديمة: يرفع الحجب ويبدأ المزامنة فوراً.
  Future<SyncStatus> resolveScope() async {
    _scopeBlocked = false;
    await start();
    return status.value;
  }

  /// يُعيد ضبط وتيرة المؤقّت حسب وجود عمليات معلّقة.
  ///
  /// لا يبدأ دورة جديدة بنفسه: مجرد تغيير للفاصل الزمني كي لا تتضاعف الطلبات.
  void _adaptPacing(int pending) {
    if (_disposed || _timer == null) return;
    final wanted = pending > 0 ? fastInterval : _slowInterval;
    if (wanted == _currentInterval) return;
    _currentInterval = wanted;
    _timer?.cancel();
    _timer = Timer.periodic(_currentInterval, (_) => syncNow());
  }

  /// إشعار فوري بعد كتابة محلية: جولة الآن ثم وتيرة سريعة حتى تُرفع.
  Future<SyncStatus> nudge() {
    _adaptPacing(1);
    return syncNow();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    _disposed = true;
    stop();
    status.dispose();
  }

  Future<SyncStatus> refreshPending() async {
    final db = await service.database;
    final pending = await log.pendingCount(db);
    if (_disposed) {
      return SyncStatus(phase: SyncPhase.idle, pending: pending);
    }
    return SyncStatus(
      phase: status.value.phase,
      pending: pending,
      lastSyncAt: status.value.lastSyncAt,
      message: status.value.message,
    );
  }

  /// جولة واحدة. لا ترمي أبداً: كل فشل يتحول إلى حالة معروضة.
  ///
  /// الطلبات المتزامنة تعيد **نفس** الجولة الجارية بدل إعلان حالة وسيطة؛
  /// هذا ما كان يجعل «مزامنة الآن» تعود فوراً بينما الرفع لم ينتهِ بعد.
  Future<SyncStatus> syncNow() {
    final inFlight = _inflight;
    if (inFlight != null) return inFlight;
    if (_disposed || _scopeBlocked) return Future<SyncStatus>.value(status.value);
    late final Future<SyncStatus> run;
    run = _runOnce().whenComplete(() {
      if (identical(_inflight, run)) _inflight = null;
    });
    _inflight = run;
    return run;
  }

  /// يعيد بناء البيانات المشتقة بعد السحب (حالياً: مرآة «محل ← بيت»).
  ///
  /// `applyShopToHome` تُدرج الصف الناقص فقط: لا حذف، ولا تعديل مبلغ، ولا
  /// عملية مزامنة (الكيان مشتق). فشلها لا يُفشل المزامنة نفسها.
  static Future<void> rebuildDerived(Database db) async {
    try {
      final audit = await const LedgerInvariants().auditShopToHome(db);
      if (!audit.isClean) {
        await const LedgerInvariants().applyShopToHome(db, reason: 'after_pull');
      }
    } catch (_) {
      // لا شيء: البيانات الأصلية سليمة، وتُعاد المحاولة في الجولة التالية.
    }
  }

  Future<SyncStatus> _runOnce() async {
    final db = await service.database;
    final pendingBefore = await log.pendingCount(db);

    _set(SyncStatus(
      phase: SyncPhase.syncing,
      pending: pendingBefore,
      lastSyncAt: status.value.lastSyncAt,
    ));

    try {
      final transport = SupabaseSyncTransport(
        client: rest,
        session: SupabaseSession(
          accessToken: account.accessToken,
          refreshToken: '',
          userId: account.userId,
          email: account.email,
        ),
        seal: account.sealOp,
        open: account.openOp,
      );
      final engine = SyncEngine(service: service, transport: transport, log: log);
      // قبل الجولة: تحويل الصفوف القديمة (بلا سجل عمليات) إلى عمليات قابلة
      // للرفع — مرة واحدة لكل قاعدة، **وبوابة موافقة صريحة** كي لا تُرفع
      // بيانات حساب حقيقي بلا إذن (انظر LedgerBackfill.autoEnabled).
      if (LedgerBackfill.autoEnabled) {
        try {
          await const LedgerBackfill().run(db);
        } catch (_) {
          // فشل التعبئة لا يمنع المزامنة؛ يُعاد في الجولة التالية.
        }
      }

      final report = await engine.syncNow(userId: account.userId);

      final pendingAfter = await log.pendingCount(db);
      if (!report.ok) {
        _set(SyncStatus(
          phase: report.offline ? SyncPhase.offline : SyncPhase.error,
          pending: pendingAfter,
          lastSyncAt: status.value.lastSyncAt,
          message: report.error,
        ));
      } else {
        // مرآة «محل ← بيت» مشتقة ولا تُزامن: تُعاد بناؤها بعد كل سحب ناجح.
        await rebuildDerived(db);
        _set(SyncStatus(
          phase: SyncPhase.done,
          pending: pendingAfter,
          lastSyncAt: DateTime.now(),
        ));
        await log.putState(db, OpLog.lastSyncKey, DateTime.now().toIso8601String());
      }
      _adaptPacing(pendingAfter);
      return status.value;
    } catch (e) {
      _set(SyncStatus(
        phase: SyncPhase.offline,
        pending: pendingBefore,
        lastSyncAt: status.value.lastSyncAt,
        message: e.toString(),
      ));
      return status.value;
    }
  }
}
