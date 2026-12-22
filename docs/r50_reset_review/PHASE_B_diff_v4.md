# R50 — المرحلة (ب) النسخة 4 — للمراجعة فقط

**لم يُعدَّل أي ملف تنفيذي.** التغييرات عن v3 (رداً على ملاحظاتك):

| # | الملاحظة | التغيير |
|---|---|---|
| 1 | فتح القفل العام | لا استدعاء لـ`unlock_my_devices` إطلاقاً (حُذفت من الخادم)؛ الفتح فقط عبر `complete_my_reset(p_request_id)` بعد نجاح المسح المحلي، أو عبر `ops_reset_rollback` |
| 2 | غياب صف `account_state` | الخادم يضمن الصف (bootstrap + backfill + guard). لا شيء مطلوب في الكود، والاختبار T11 يثبته باتصالين |
| 3 | معامل التشخيص | حُذف من الخادم؛ لم يُستخدم في الكود |
| 4 | idempotency بعد التراجع | `reset_requests` دائم على الخادم + `requestId` محفوظ محلياً؛ الكود يمسح المعرّف فقط بعد `complete_my_reset` |

---

## 1) `lib/data/financial_reset_service.dart` (نسخة 4)

```dart
import 'dart:math';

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
  const FinancialResetException(this.message, {this.requestId});
  final String message;
  final String? requestId;
  @override
  String toString() => message;
}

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
  static const String pendingCompleteKey = 'pending_complete_request';

  final DatabaseService db;
  final SupabaseRestClient client;
  final SupabaseSession session;
  final String deviceId;
  final HlcClock? clock;

  Future<ResetOutcome> run() async {
    final database = await db.database;

    final pending = await _count(database,
        "SELECT COUNT(*) AS n FROM _ops WHERE state IN ('pending','failed')");
    if (pending > 0) {
      throw FinancialResetException(
        'توجد $pending عملية لم تُرفع. لن نُصفّر قبل حسمها كي لا تُرفع إلى هذا الحساب.',
      );
    }

    // معرّف ثابت: يُعاد استخدامه في كل محاولة حتى ينجح complete_my_reset
    final rid = await _getState(database, requestKey) ?? _newRequestId();
    await _setState(database, requestKey, rid);

    final floor = await _getState(database, 'reset_hlc_floor') ??
        (clock ?? HlcClock(deviceId: deviceId)).next().encode();

    Map<String, Object?> cloud;
    try {
      cloud = await client.rpcPurgeMyOps(
        session: session,
        resetHlc: floor,
        currentDevice: deviceId,
        requestId: rid,
      );
    } on HttpTransportException catch (e) {
      throw FinancialResetException(
        'لم يُؤكَّد وصول الطلب إلى الخادم (${e.message}). '
        'أعد المحاولة: سيُرسل نفس المعرّف فلن تُنشأ دفعة ثانية.',
        requestId: rid,
      );
    }

    final batch = (cloud['batch'] as String?) ?? '';
    await _setState(database, 'reset_hlc_floor', floor);
    if (batch.isNotEmpty) await _setState(database, 'reset_batch', batch);

    int localDeleted;
    try {
      localDeleted = await db.purgeFinancialRows(resetHlc: floor);
    } catch (e) {
      return _recoverFromLocalFailure(database, e, floor: floor, batch: batch, rid: rid);
    }

    // لا نفتح القفل إلا بعد تأكيد الخادم؛ إن فشل نُبقي علامة للاستئناف
    final completed = await _completeReset(rid);
    if (!completed) {
      await _setState(database, pendingCompleteKey, rid);
    } else {
      await _clearState(database, pendingCompleteKey);
      await _clearState(database, requestKey);
    }

    return ResetOutcome(
      cloudDeleted: (cloud['deleted'] as num?)?.toInt() ?? 0,
      localDeleted: localDeleted,
      revokedDevices: (cloud['revoked'] as num?)?.toInt() ?? 0,
      resetHlc: floor,
      archiveBatch: batch,
      resumed: false,
    );
  }

  /// فشل SQLite بعد نجاح السحابة: إعادة محاولة ⇒ تراجع سحابي ⇒ علامة استئناف.
  Future<ResetOutcome> _recoverFromLocalFailure(
    Database database,
    Object error, {
    required String floor,
    required String batch,
    required String rid,
  }) async {
    try {
      final localDeleted = await db.purgeFinancialRows(resetHlc: floor);
      final completed = await _completeReset(rid);
      if (completed) {
        await _clearState(database, requestKey);
      } else {
        await _setState(database, pendingCompleteKey, rid);
      }
      return ResetOutcome(
        cloudDeleted: 0,
        localDeleted: localDeleted,
        revokedDevices: 0,
        resetHlc: floor,
        archiveBatch: batch,
        resumed: true,
      );
    } catch (_) {
      final rolled = await _tryRollback(batch);
      if (rolled) {
        await _clearState(database, requestKey);
        throw FinancialResetException(
          'تعذّر المسح المحلي ($error)، فأُعيدت السحابة كما كانت. لم يُمسّ شيء على الجهاز.',
        );
      }
      await _setState(database, pendingRollbackKey, batch);
      throw FinancialResetException(
        'تعذّر المسح المحلي ($error) وتعذّر التراجع (لا اتصال). البيانات المحلية كما هي، '
        'والرفع موقوف، وسيُستأنف التراجع تلقائياً عند عودة الاتصال.',
        requestId: rid,
      );
    }
  }

  /// يُستدعى عند الإقلاع وعند عودة الشبكة.
  Future<void> resumePending(Database database) async {
    final batch = await _getState(database, pendingRollbackKey);
    if (batch != null && batch.isNotEmpty) {
      if (await _tryRollback(batch)) {
        await _clearState(database, pendingRollbackKey);
        await _clearState(database, requestKey);
        await _clearState(database, 'reset_hlc_floor');
      }
      return;
    }
    final rid = await _getState(database, pendingCompleteKey);
    if (rid != null && rid.isNotEmpty) {
      if (await _completeReset(rid)) {
        await _clearState(database, pendingCompleteKey);
        await _clearState(database, requestKey);
      }
    }
  }

  Future<bool> _completeReset(String rid) async {
    for (var i = 0; i < 3; i++) {
      try {
        await client.rpcCompleteMyReset(session: session, requestId: rid);
        return true;
      } on HttpTransportException {
        if (i < 2) await Future<void>.delayed(Duration(seconds: 2 * (i + 1)));
      }
    }
    return false;
  }

  Future<bool> _tryRollback(String batch) async {
    for (var i = 0; i < 3; i++) {
      try {
        await client.rpcResetRollback(session: session, batch: batch);
        return true;
      } on HttpTransportException {
        if (i < 2) await Future<void>.delayed(Duration(seconds: 2 * (i + 1)));
      }
    }
    return false;
  }

  static String _newRequestId() {
    final r = Random.secure();
    final b = List<int>.generate(16, (_) => r.nextInt(256));
    b[6] = (b[6] & 0x0f) | 0x40;
    b[8] = (b[8] & 0x3f) | 0x80;
    String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
    return '${h(0)}${h(1)}${h(2)}${h(3)}-${h(4)}${h(5)}-${h(6)}${h(7)}-'
        '${h(8)}${h(9)}-${h(10)}${h(11)}${h(12)}${h(13)}${h(14)}${h(15)}';
  }

  Future<String?> _getState(Database db, String key) async {
    final rows = await db.query('_sync_state',
        columns: ['value'], where: 'key = ?', whereArgs: <Object?>[key], limit: 1);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> _setState(Database db, String key, String value) => db.insert(
      '_sync_state',
      {'key': key, 'value': value, 'updated_at': DateTime.now().toIso8601String()},
      conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> _clearState(Database db, String key) =>
      db.delete('_sync_state', where: 'key = ?', whereArgs: <Object?>[key]);

  Future<int> _count(Database db, String sql) async =>
      ((await db.rawQuery(sql)).first['n'] as num?)?.toInt() ?? 0;
}
```

---

## 2) `lib/sync/http_transport.dart`

```diff
+  Future<Map<String, Object?>> rpcPurgeMyOps({
+    required SupabaseSession session,
+    required String resetHlc,
+    required String currentDevice,
+    required String requestId,
+  }) async {
+    final result = await _send('POST', _uri('/rest/v1/rpc/purge_my_ops'),
+        headers: _auth(session),
+        body: <String, Object?>{
+          'p_reset_hlc': resetHlc,
+          'p_current_device': currentDevice,
+          'p_request_id': requestId,
+        });
+    return _asMap(result);
+  }
+
+  Future<bool> rpcCompleteMyReset({
+    required SupabaseSession session,
+    required String requestId,
+  }) async {
+    final result = await _send('POST', _uri('/rest/v1/rpc/complete_my_reset'),
+        headers: _auth(session),
+        body: <String, Object?>{'p_request_id': requestId});
+    return _asMap(result)['value'] == true;
+  }
+
+  Future<Map<String, Object?>> rpcResetRollback({
+    required SupabaseSession session,
+    required String batch,
+  }) async {
+    final result = await _send('POST', _uri('/rest/v1/rpc/ops_reset_rollback'),
+        headers: _auth(session),
+        body: <String, Object?>{'p_batch': batch});
+    return _asMap(result);
+  }
```

---

## 3) `lib/data/app_database.dart` — كما في v2/v3 (بلا تغيير)

المسح داخل معاملة واحدة، `ledgerTables` منقّاة، `meta` مستثنى إلا من `opening_start_date`، والمؤشرات تُضبط على الأرضية.

---

## 4) نقطة الاستئناف

```diff
@@ _AppShellState._bootstrap()
-    unawaited(_syncService.start());
+    final reset = FinancialResetService(db: db, client: rest, session: session, deviceId: deviceId);
+    await reset.resumePending(await db.database);   // لا-op إن لم توجد علامة
+    unawaited(_syncService.start());
```

---

## 5) ما يغطيه الاختبار المحلي فعلياً

`lab/run_tests.py` (23 فحصاً، كلها ناجحة) — انظر `lab/RESULTS_v4.md`.
يبقى غير مُختبَر آلياً: كود Dart نفسه (7 حالات موصوفة في v3 §5) لعدم توفر Flutter/Dart في بيئتي.
