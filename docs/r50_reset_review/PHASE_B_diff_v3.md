# R50 — المرحلة (ب) النسخة 3 — للمراجعة فقط

لم يُعدَّل أي ملف تنفيذي. التغييرات عن v2:

| # | المشكلة | الحل في هذه النسخة |
|---|---|---|
| 3 | إعادة الطلب تنشئ دفعة جديدة | `requestId` ثابت يُحفظ في `_sync_state` قبل الطلب، و`purge_my_ops(..., p_request_id)` تُرجع نفس `last_result` |
| 4 | فشل SQLite بعد نجاح السحابة | استئناف تلقائي: إعادة المحاولة المحلية ⇒ ثم تراجع سحابي ⇒ ثم علامة `pending_cloud_rollback` تُنفَّذ عند الإقلاع/عودة الشبكة |
| 5 | صف `account_state` غير موجود | يعالجه SQL (`row_existed`)، والكود لا يفترض وجوده |
| 6 | تمرير سجل قبل التصفير | `_ops` تُحذف بما دون الأرضية قبل أي رفع |

---

## 1) `lib/data/financial_reset_service.dart` (نسخة كاملة)

```dart
import 'package:sqflite/sqflite.dart';

import '../core/hlc.dart';
import '../sync/http_transport.dart';
import 'app_database.dart';

class ResetOutcome {
  const ResetOutcome({
    required this.cloudDeleted,
    required this.localDeleted,
    required this.revokedDevices,
    required this.resetHlc,
    required this.archiveBatch,
    required this.resumed,
  });

  final int cloudDeleted;
  final int localDeleted;
  final int revokedDevices;
  final String resetHlc;
  final String archiveBatch;
  final bool resumed;
}

class FinancialResetException implements Exception {
  const FinancialResetException(this.message, {this.recoveryHint});
  final String message;
  final String? recoveryHint;
  @override
  String toString() => message;
}

/// تصفير الدفتر المالي للحساب الحالي فقط.
///
/// حالات الفشل المُعالَجة فعلياً:
///  A. فشل الوصول للخادم قبل التنفيذ        ⇒ لا شيء محلي، أعد المحاولة بنفس requestId.
///  B. الخادم نفّذ وضاع الرد                ⇒ إعادة الإرسال بنفس requestId تُرجع نفس الدفعة.
///  C. نجح السحابي وفشل SQLite               ⇒ إعادة محاولة محلية، ثم تراجع سحابي،
///                                            ثم علامة تُستأنف تلقائياً.
///  D. فشل التراجع بسبب انقطاع               ⇒ العلامة تبقى، والعمل يستأنف عند الإقلاع.
class FinancialResetService {
  FinancialResetService({
    required this.db,
    required this.client,
    required this.session,
    required this.deviceId,
    this.clock,
  });

  static const String requestKey = 'reset_request_id';
  static const String pendingRollbackKey = 'pending_cloud_rollback';

  final DatabaseService db;
  final SupabaseRestClient client;
  final SupabaseSession session;
  final String deviceId;
  final HlcClock? clock;

  Future<ResetOutcome> run({String? requestId}) async {
    final database = await db.database;

    // (0) بقايا لم تُرفع ⇒ لا تصفير
    final pending = await _count(database,
        "SELECT COUNT(*) AS n FROM _ops WHERE state IN ('pending','failed')");
    if (pending > 0) {
      throw FinancialResetException(
        'توجد $pending عملية لم تُرفع. لن نُصفّر قبل حسمها كي لا تُرفع إلى هذا الحساب.',
      );
    }

    // (1) نفس الطلب لو أُعيد (حالة B): نقرأ المعرّف المحفوظ أولاً
    final rid = requestId ?? await _getState(database, requestKey) ??
        _newRequestId();
    await _setState(database, requestKey, rid);

    final floor = await _getState(database, 'reset_hlc_floor') ??
        (clock ?? HlcClock(deviceId: deviceId)).next().encode();

    // (2) السحابة: عملية واحدة ذرّية وقابلة للتكرار
    Map<String, Object?> cloud;
    try {
      cloud = await client.rpcPurgeMyOps(
        session: session,
        resetHlc: floor,
        currentDevice: deviceId,
        requestId: rid,
      );
    } on HttpTransportException catch (e) {
      // حالة A أو B. لا نعرف أيّهما ⇒ نُبقي المعرّف ونطلب إعادة المحاولة.
      throw FinancialResetException(
        'لم يُؤكَّد وصول الطلب إلى الخادم (${e.message}). '
        'أعد المحاولة بنفس المعرّف ولن تُنشأ دفعة ثانية.',
        recoveryHint: rid,
      );
    }

    final batch = (cloud['batch'] as String?) ?? '';
    await _setState(database, 'reset_hlc_floor', floor);
    if (batch.isNotEmpty) {
      await _setState(database, 'reset_batch', batch);
    }

    // (3) المسح المحلي — مع معالجة فشل حقيقية (حالة C)
    try {
      final localDeleted = await db.purgeFinancialRows(resetHlc: floor);
      await _clearState(database, requestKey);
      await _clearState(database, 'reset_hlc_floor');
      return ResetOutcome(
        cloudDeleted: (cloud['deleted'] as num?)?.toInt() ?? 0,
        localDeleted: localDeleted,
        revokedDevices: (cloud['revoked'] as num?)?.toInt() ?? 0,
        resetHlc: floor,
        archiveBatch: batch,
        resumed: false,
      );
    } catch (e) {
      return _recoverFromLocalFailure(database, e, floor: floor, batch: batch);
    }
  }

  /// حالة C: السحابة مصفّرة والأرشيف موجود، لكن SQLite فشل.
  Future<ResetOutcome> _recoverFromLocalFailure(
    Database database,
    Object error, {
    required String floor,
    required String batch,
  }) async {
    // (ج1) إعادة محاولة محلية واحدة — العملية ذرّية، فتکرارها آمن
    try {
      final localDeleted = await db.purgeFinancialRows(resetHlc: floor);
      await _clearState(database, requestKey);
      await _clearState(database, 'reset_hlc_floor');
      return ResetOutcome(
        cloudDeleted: 0,
        localDeleted: localDeleted,
        revokedDevices: 0,
        resetHlc: floor,
        archiveBatch: batch,
        resumed: true,
      );
    } catch (_) {
      // (ج2) التراجع السحابي التلقائي (البيانات لم تُمسّ محلياً)
      final rolled = await tryCloudRollback(batch);
      if (rolled) {
        await _clearState(database, requestKey);
        throw FinancialResetException(
          'تعذّر المسح المحلي ($error)، فأُعيدت السحابة كما كانت. لم يُمسّ شيء على الجهاز.',
        );
      }
      // (ج3) لا شبكة للتراجع: نُسجّل علامة تُستأنف تلقائياً
      await _setState(database, pendingRollbackKey, batch);
      throw FinancialResetException(
        'تعذّر المسح المحلي ($error) وتعذّر التراجع السحابي (لا اتصال). '
        'بياناتك المحلية كما هي، والسحابة مصفّرة ومؤرشفة، والرفع موقوف. '
        'سيُستأنف التراجع تلقائياً عند عودة الاتصال أو فتح التطبيق.',
        recoveryHint: batch,
      );
    }
  }

  /// يُستدعى عند كل إقلاع وعند عودة الشبكة (في sync_engine أو main).
  Future<bool> resumePending(dynamic database) async {
    final batch = await _getState(database, pendingRollbackKey);
    if (batch == null || batch.isEmpty) return true;
    final ok = await tryCloudRollback(batch);
    if (ok) {
      await _clearState(database, pendingRollbackKey);
      await _clearState(database, requestKey);
      await _clearState(database, 'reset_hlc_floor');
    }
    return ok;
  }

  /// 3 محاولات قصيرة؛ لا يرمي أبداً.
  Future<bool> tryCloudRollback(String batch) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await client.rpcResetRollback(session: session, batch: batch);
        return true;
      } on HttpTransportException {
        if (attempt < 2) {
          await Future<void>.delayed(Duration(seconds: 2 * (attempt + 1)));
        }
      }
    }
    return false;
  }

  static String _newRequestId() =>
      '${DateTime.now().microsecondsSinceEpoch.toRadixString(16)}-'
      '${DateTime.now().millisecondsSinceEpoch.toRadixString(16)}';

  Future<String?> _getState(Database db, String key) async {
    final rows = await db.query('_sync_state',
        columns: ['value'], where: 'key = ?', whereArgs: <Object?>[key], limit: 1);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> _setState(Database db, String key, String value) =>
      db.insert('_sync_state',
          {'key': key, 'value': value, 'updated_at': DateTime.now().toIso8601String()},
          conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> _clearState(Database db, String key) =>
      db.delete('_sync_state', where: 'key = ?', whereArgs: <Object?>[key]);

  Future<int> _count(Database db, String sql) async =>
      ((await db.rawQuery(sql)).first['n'] as num?)?.toInt() ?? 0;
}
```

> ملاحظة: `reset_request_id` يُكتب **قبل** الإرسال؛ لذلك إعادة المحاولة بعد ضياع الرد تحمل نفس المعرّف ⇒ الخادم يُرجع `last_result` نفسه (`idempotent: true`) دون دفعة جديدة.

---

## 2) `lib/sync/http_transport.dart`

```diff
+  Future<Map<String, Object?>> rpcPurgeMyOps({
+    required SupabaseSession session,
+    required String resetHlc,
+    required String currentDevice,
+    required String requestId,
+  }) async {
+    final result = await _send(
+      'POST',
+      _uri('/rest/v1/rpc/purge_my_ops'),
+      headers: _auth(session),
+      body: <String, Object?>{
+        'p_reset_hlc': resetHlc,
+        'p_current_device': currentDevice,
+        'p_request_id': requestId,
+      },
+    );
+    return _asMap(result);
+  }
+
+  Future<Map<String, Object?>> rpcResetRollback({
+    required SupabaseSession session,
+    required String batch,
+  }) async {
+    final result = await _send(
+      'POST',
+      _uri('/rest/v1/rpc/ops_reset_rollback'),
+      headers: _auth(session),
+      body: <String, Object?>{'p_batch': batch},
+    );
+    return _asMap(result);
+  }
```

---

## 3) `lib/data/app_database.dart` — كما في v2 (بلا تغيير)

المسح في معاملة واحدة؛ `ledgerTables` منقّاة، `meta` مستثنى من الحذف الشامل، ومفاتيح المزامنة تُعاد ضبطها على الأرضية.

---

## 4) نقطة الاستئناف (فشل D)

```diff
@@ class _AppShellState
   Future<void> _bootstrap() async {
+    // استئناف أي تراجع سحابي عالق (لا-op إن لم توجد علامة)
+    unawaited(FinancialResetService(...).resumePending(db));
```

---

## 5) اختبارات v3 (Dart)

| # | الاختبار | المتوقع |
|---|---|---|
| 1 | `purge` بنفس `requestId` مرتين بعد فشل شبكة | نفس `batch` ونفس `deleted`، `idempotent=true`، ولقطة `prev_state` لم تتغيّر |
| 2 | `requestId` مختلف أثناء قفل قائم | `unfinished=true`، لا دفعة جديدة |
| 3 | فشل SQLite مصطنع + شبكة متاحة | تراجع سحابي تلقائي، والرسالة تشرح، والبيانات المحلية سليمة |
| 4 | فشل SQLite + لا شبكة | علامة `pending_cloud_rollback` تُكتب؛ `resumePending` ينجح لاحقاً |
| 5 | لا صف `account_state` قبل التصفير | بعد التصفير صف موجود؛ وبعد التراجع يُحذف (الحالة الأصلية) |
| 6 | مسح محلي | كل جدول مالي = 0، والهوية/الجلسة/المفاتيح كما هي بالقيم |
| 7 | محرّك | لا رفع ولا تطبيق لأي `hlc <= floor` |
