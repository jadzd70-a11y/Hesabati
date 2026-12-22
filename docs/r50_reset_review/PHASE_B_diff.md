# R50 — المرحلة (ب) : تغييرات الكود المقترحة (للمراجعة فقط)

**لم يُعدَّل أي ملف تنفيذي.** هذا الملف يعرض الـdiff المقترح كما سيكون عند التنفيذ بعد موافقتك.

المبدأ: التحقق والتصفير السحابي **قبل** أي مسح محلي؛ والمسح المحلي في معاملة واحدة؛ ولا يوجد أي مسار يحذف ملفات أو مفاتيح.

---

## B1 — نواة التصفير (هذا ما سيُنفَّذ أولاً)

### 1) ملف جديد: `lib/data/financial_reset_service.dart`

```dart
import 'package:sqflite/sqflite.dart';

import '../core/hlc.dart';
import '../sync/http_transport.dart';
import 'app_database.dart';

/// نتيجة تصفير واحدة — تُعرض للمستخدم كي يعرف ما حدث بالضبط.
class ResetOutcome {
  const ResetOutcome({
    required this.cloudDeleted,
    required this.localDeleted,
    required this.resetHlc,
    required this.archiveBatch,
    required this.revokedDevices,
  });

  final int cloudDeleted;
  final int localDeleted;
  final String resetHlc;
  final String archiveBatch;
  final int revokedDevices;

  String get summary =>
      'حُذفت $cloudDeleted عملية سحابية و$localDeleted صفاً محلياً، '
      'وأُلغيت $revokedDevices أجهزة أخرى. رقم الأرشيف: $archiveBatch';
}

class FinancialResetException implements Exception {
  const FinancialResetException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// تصفير الدفتر المالي لحساب **المستخدم المستدعي فقط**.
///
/// الترتيب إلزامي:
///  1) رفض إن كانت هناك عمليات معلّقة لم تُرفع (كي لا تُرفع لاحقاً بالخطأ).
///  2) توليد أرضية HLC من نفس ساعة العمليات (صيغة التطبيق نفسها).
///  3) تصفير السحابة (أرشفة ثم حذف) — إن فشل: لا يُمسّ شيء محلي.
///  4) إلغاء الأجهزة الأخرى (عدا الجهاز الحالي).
///  5) المسح المحلي داخل معاملة واحدة.
///  6) تحقق نهائي: صفر صفوف مالية وصفر عمليات معلّقة.
///
/// لا يمسّ: accounts · session · keyrings · ملفات النسخ الاحتياطية · مفاتيح التشفير.
class FinancialResetService {
  FinancialResetService({
    required this.db,
    required this.client,
    required this.session,
    required this.deviceId,
    this.clock,
  });

  final DatabaseService db;
  final SupabaseRestClient client;
  final SupabaseSession session;
  final String deviceId;
  final HlcClock? clock;

  Future<ResetOutcome> run() async {
    final database = await db.database;

    // (1) لا رفع صامت لبقايا حساب سابق
    final pendingRows = await database.rawQuery(
      "SELECT COUNT(*) AS n FROM _ops WHERE state IN ('pending','failed')",
    );
    final pending = (pendingRows.first['n'] as num?)?.toInt() ?? 0;
    if (pending > 0) {
      throw FinancialResetException(
        'توجد $pending عملية لم تُرفع بعد. لن نُصفّر قبل حسمها كي لا تُرفع إلى الحساب الحالي.',
      );
    }

    // (2) أرضية بنفس صيغة HLC الفعلية: 13 رقم مللي : 6 عدّاد : deviceId
    final floor = (clock ?? HlcClock(deviceId: deviceId)).next().encode();

    // (3) السحابة أولاً (أرشفة + حذف + قفل الأجهزة)
    final purge = await client.rpcPurgeMyOps(session: session, resetHlc: floor);
    final cloudDeleted = (purge['deleted'] as num?)?.toInt() ?? 0;
    final batch = (purge['batch'] as String?) ?? '';

    // (4) إلغاء الأجهزة الأخرى
    final revoked = await client.rpcRevokeOtherDevices(
      session: session,
      currentDevice: deviceId,
    );

    // (5) المسح المحلي في معاملة واحدة
    final localDeleted = await db.purgeFinancialRows(resetHlc: floor);

    // (6) تحقق
    final check = await database.rawQuery(
      'SELECT (SELECT COUNT(*) FROM shop_days)'
      ' + (SELECT COUNT(*) FROM shop_expenses)'
      ' + (SELECT COUNT(*) FROM shop_goods)'
      ' + (SELECT COUNT(*) FROM home_income)'
      ' + (SELECT COUNT(*) FROM home_expenses)'
      ' + (SELECT COUNT(*) FROM home_purchases)'
      ' + (SELECT COUNT(*) FROM home_goods)'
      ' + (SELECT COUNT(*) FROM transfers)'
      ' + (SELECT COUNT(*) FROM openings) AS n',
    );
    final remaining = (check.first['n'] as num?)?.toInt() ?? 0;
    if (remaining != 0) {
      throw FinancialResetException('بقي $remaining صفاً مالياً بعد التصفير — أُوقف كل شيء.');
    }

    return ResetOutcome(
      cloudDeleted: cloudDeleted,
      localDeleted: localDeleted,
      resetHlc: floor,
      archiveBatch: batch,
      revokedDevices: revoked,
    );
  }
}
```

### 2) `lib/data/app_database.dart` — دالة المسح المحلي

```diff
@@ class DatabaseService
+  /// تصفير الدفتر المالي محلياً.
+  ///
+  /// * لا يمسّ `accounts` ولا `session` (الهوية وPIN وGmail).
+  /// * لا يمسّ `keyrings` ولا مفاتيح التشفير ولا ملفات النسخ.
+  /// * `meta` لا تُمسح كاملة: يُحذف مفتاح مالي واحد فقط.
+  /// * كل شيء داخل معاملة واحدة ⇒ أي فشل يعيد الحالة كما كانت.
+  ///
+  /// [resetHlc] صيغة HLC فعلية؛ تُكتب كمؤشر سحب كي لا يُسحب القديم بعد التصفير.
+  Future<int> purgeFinancialRows({required String resetHlc}) async {
+    final db = await database;
+    var removed = 0;
+    await db.transaction((txn) async {
+      for (final table in ledgerTables) {
+        if (table == 'meta') continue; // الهوية والتفضيلات وإثباتات الملكية
+        removed += await txn.delete(table);
+      }
+      await txn.delete('meta',
+          where: 'key = ?', whereArgs: const <Object?>['opening_start_date']);
+      removed += await txn.delete('audit_log');
+      removed += await txn.delete('_history');
+      removed += await txn.delete('_ops');
+      final now = DateTime.now().toIso8601String();
+      for (final entry in <String, String>{
+        'last_pulled_hlc': resetHlc, // ← بدل الفراغ: الأرضية
+        'last_sync_at': '',
+      }.entries) {
+        await txn.insert(
+          '_sync_state',
+          <String, Object?>{
+            'key': entry.key,
+            'value': entry.value,
+            'updated_at': now,
+          },
+          conflictAlgorithm: ConflictAlgorithm.replace,
+        );
+      }
+    });
+    return removed;
+  }
```

> ملاحظة تنفيذية: نستخدم نص المفتاح `'last_pulled_hlc'` حرفياً بدل `OpLog.lastPulledKey` لأن `op_log.dart` يستورد `app_database.dart` (دورة استيراد). سيُضاف تعليق يوضّح التطابق.

### 3) `lib/sync/http_transport.dart` — استدعاء الدالتين

```diff
+  /// تصفير عمليات المستخدم على الخادم (أرشفة + حذف + أرضية HLC).
+  Future<Map<String, Object?>> rpcPurgeMyOps({
+    required SupabaseSession session,
+    required String resetHlc,
+  }) async {
+    final result = await _send(
+      'POST',
+      _uri('/rest/v1/rpc/purge_my_ops'),
+      headers: _auth(session),
+      body: <String, Object?>{'p_reset_hlc': resetHlc},
+    );
+    return _asMap(result);
+  }
+
+  /// إلغاء كل الأجهزة الأخرى لصاحب الجلسة (الجهاز الحالي مستثنى).
+  Future<int> rpcRevokeOtherDevices({
+    required SupabaseSession session,
+    required String currentDevice,
+  }) async {
+    final result = await _send(
+      'POST',
+      _uri('/rest/v1/rpc/revoke_other_devices'),
+      headers: _auth(session),
+      body: <String, Object?>{'p_current_device': currentDevice},
+    );
+    final value = _asMap(result)['value'];
+    return value is num ? value.toInt() : 0;
+  }
+
+  Map<String, Object?> _asMap(Map<String, Object?> raw) {
+    final direct = raw['json'];
+    if (direct is Map) return direct.cast<String, Object?>();
+    final items = raw['items'];
+    if (items is List && items.isNotEmpty && items.first is Map) {
+      return (items.first as Map).cast<String, Object?>();
+    }
+    return raw;
+  }
```

### 4) `lib/sync/sync_engine.dart` — الأرضية + منع الرفع القديم

```diff
   Future<SyncReport> syncNow({required String userId}) async {
     final db = await service.database;
     var pushed = 0;

     try {
+      // الأرضية: كل ما هو أقدم من التصفير ميّت ولا يُرفع ولا يُطبَّق.
+      final floor = await log.getState(db, 'last_pulled_hlc') ?? '';
+      final hasFloor = floor.isNotEmpty;
+
+      if (hasFloor) {
+        // إزالة عمليات ما قبل الأرضية بدل رفعها (بقايا حساب سابق).
+        await db.delete('_ops',
+            where: 'hlc <= ?', whereArgs: <Object?>[floor]);
+      }
+
       final pending = await log.pending(db);
       if (pending.isNotEmpty) {
         final codec = _codec;
-        final outbound = pending.map((o) => o.toJson()).toList(growable: false);
+        final outbound = pending
+            .where((o) => !hasFloor || o.hlc.compareTo(floor) > 0)
+            .map((o) => o.toJson())
+            .toList(growable: false);
+        if (outbound.isEmpty) {
+          // لا شيء legitimately above the floor: لا نلمس الشبكة.
+        } else {
         final accepted = await transport.push(
           userId: userId,
           ops: codec == null
               ? outbound
               : outbound.map((o) => codec.sealOp(o, userId: userId)).toList(growable: false),
         );
         await log.markUploaded(db, accepted);
         pushed = accepted.length;
+        }
       }
@@
-      final incoming = readable.map(OpRecord.fromJson).toList(growable: false);
+      final incoming = readable
+          .map(OpRecord.fromJson)
+          .where((op) => !hasFloor || op.hlc.compareTo(floor) > 0)
+          .toList(growable: false);
```

> ملاحظة: `_ops` قد تكون `uploaded` ولم تُؤكَّد؛ حذفها عند الأرضية مقصود (لن تُرفع أبداً).

### 5) اختبارات جديدة: `test/financial_reset_test.dart`

انظر قسم «الاختبارات» في التقرير (7 حالات، كلها بلا شبكة وبقاعدة مؤقتة).

---

## B2 — واجهة الإعدادات (يُسلَّم diff كامل منفصل قبل تنفيذه)

| الملف | التغيير |
|---|---|
| `lib/ui/settings/settings_screen.dart` | إعادة تنظيم إلى 9 أقسام + قسم «متقدم» (7 نقرات على «حول التطبيق») + إدخال شاشة التصفير |
| `lib/ui/settings/reset_financial_data_screen.dart` | **جديد**: عرض `pending` قبل البدء، إلزام نسخة `.hsbenc`، 3 تأكيدات، ثم `FinancialResetService.run()` |
| `lib/ui/settings/cloud_account_screen.dart` | نقل «التحقق بخطوتين» و«أجهزتي» إلى قسم الأمان؛ إخفاء `deviceId`/`keyVersion` |
| `lib/core/i18n.dart` | إضافة نصوص الأقسام الجديدة + تصحيح «الأرصدة الإفتتاحية» ⇒ «الافتتاحية» + نقل 5 نصوص عربية مكتوبة داخل الشاشات إلى i18n |

**لن أنفّذ B2 قبل تسليم diff كامل ومراجعته**، لأن حجمه أكبر من نواة التصفير وليس على المسار الحرج.
