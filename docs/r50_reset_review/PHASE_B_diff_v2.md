# R50 — المرحلة (ب) النسخة 2 (بعد ملاحظات المراجعة) — للمراجعة فقط

**لم يُعدَّل أي ملف تنفيذي.** التغييرات عن النسخة 1:

| # | ملاحظتك | الإصلاح |
|---|---|---|
| 1 | القفل غير مُفعَّل في السياسة | سياسة الإدراج تفحص `device_lock` **+** trigger بـ`FOR SHARE` يمنع الرفع المتزامن، ويُفعَّل **قبل** الحذف |
| 2 | طلبان منفصلان | **RPC واحدة ذرّية**: `purge_my_ops(p_reset_hlc, p_current_device)` تقفل → تؤرشف → تحذف → تلغي الأجهزة → تثبّت الأرضية (كلها في معاملة واحدة) |
| 3 | تراجع ناقص | `ops_reset_rollback` يعيد: العمليات + حالة الأجهزة (`revoked/revoked_at`) + `generation/reset_hlc/reset_at/archive_batch/device_lock`، ويعمل ولو كان الأرشيف فارغاً |
| 4 | Hotmail يحتاج إثباتاً بالقيم | بصمات `md5` مسجّلة قبل/بعد (انظر التقرير) |
| 5 | اختبارات فشل | مصفوفة فشل + سكربت اختبار ذاتي (SQL) داخل `begin…rollback` |
| 6 | إثبات `ledgerTables` | جدول مطابقة كامل + اختبار عدّ لكل جدول |

---

## 1) `lib/data/financial_reset_service.dart` — نسخة 2 (استدعاء واحد)

```dart
Future<ResetOutcome> run() async {
  final database = await db.database;

  // (0) لا رفع صامت لبقايا سابقة
  final pending = await _countPending(database);
  if (pending > 0) {
    throw FinancialResetException(
      'توجد $pending عملية لم تُرفع. لن نُصفّر قبل حسمها كي لا تُرفع إلى هذا الحساب.',
    );
  }

  // (1) الأرضية بصيغة HLC الفعلية: 13 رقم مللي : 6 عدّاد : deviceId
  final floor = (clock ?? HlcClock(deviceId: deviceId)).next().encode();

  // (2) العملية السحابية الواحدة (ذرّية على الخادم):
  //     قفل الأجهزة → أرشفة → حذف → إلغاء الأجهزة الأخرى → تثبيت الأرضية
  Map<String, Object?> cloud;
  try {
    cloud = await client.rpcPurgeMyOps(
      session: session,
      resetHlc: floor,
      currentDevice: deviceId,
    );
  } on HttpTransportException catch (e) {
    // لا شيء محلي تغيّر. إن كان الطلب وصل ونفّذ فالخادم ذرّي كاملاً.
    throw FinancialResetException('تعذّر تصفير السحابة: ${e.message} — لم يُمسّ شيء على الجهاز.');
  }

  // (3) المسح المحلي في معاملة واحدة
  final localDeleted = await db.purgeFinancialRows(resetHlc: floor);

  // (4) تحقق نهائي
  final remaining = await _countFinancialRows(database);
  if (remaining != 0) {
    // الخادم مصفّر والمؤشر = الأرضية ⇒ لا يمكن أن تعود البيانات.
    // نُوقف هنا ونُبلّغ؛ التراجع الكامل متاح عبر ops_reset_rollback.
    throw FinancialResetException(
      'بقي $remaining صفاً مالياً محلياً بعد التصفير السحابي. '
      'الأرضية ثابتة والبيانات السحابية مؤرشفة (batch=${cloud['batch']}).',
    );
  }

  return ResetOutcome(
    cloudDeleted: (cloud['deleted'] as num?)?.toInt() ?? 0,
    revokedDevices: (cloud['revoked'] as num?)?.toInt() ?? 0,
    localDeleted: localDeleted,
    resetHlc: floor,
    archiveBatch: (cloud['batch'] as String?) ?? '',
  );
}
```

**دلالة الاستدعاء الواحد:** إن انقطع الاتصال بعد وصول الطلب، الخادم إمّا لم ينفّذ شيئاً أو نفّذ **الكل** (أرشفة + حذف + قفل + إلغاء + أرضية) في معاملة واحدة. لا توجد حالة وسطى.

### `http_transport.dart`
```diff
+  Future<Map<String, Object?>> rpcPurgeMyOps({
+    required SupabaseSession session,
+    required String resetHlc,
+    required String currentDevice,
+  }) async {
+    final result = await _send(
+      'POST',
+      _uri('/rest/v1/rpc/purge_my_ops'),
+      headers: _auth(session),
+      body: <String, Object?>{
+        'p_reset_hlc': resetHlc,
+        'p_current_device': currentDevice,
+      },
+    );
+    return _asMap(result);
+  }
```

---

## 2) إثبات `ledgerTables` (ملاحظتك 6)

```dart
// lib/data/app_database.dart:36-47
static const List<String> ledgerTables = [
  'shop_days','shop_expenses','shop_goods',
  'home_income','home_expenses','home_purchases','home_goods',
  'transfers','openings','meta','audit_log',
];
```

| مطلوب تصفيره | مشمول؟ | ملاحظة |
|---|---|---|
| بيانات المحل (3 جداول) | ✅ | `shop_days/shop_expenses/shop_goods` |
| بيانات البيت (4) | ✅ | `home_income/home_expenses/home_purchases/home_goods` |
| التحويلات | ✅ | `transfers` |
| الأرصدة الافتتاحية | ✅ | `openings` |
| سجل النشاط المالي | ✅ | `audit_log` |
| مفاتيح مالية في `meta` | ✅ (جزئياً) | `meta` **مستثنى** من الحذف الشامل؛ يُحذف مفتاح `opening_start_date` فقط |
| **جداول الهوية/المفاتيح/الجلسة** | ❌ **غير مشمولة** | `accounts` · `session` · `_sync_state` — لا تظهر في `ledgerTables` إطلاقاً |

تحفّظ صريح: `ops` ليست في `ledgerTables` ولا `_ops`/`_history`/`money_shadow` — لذلك المسح المحلي يحذفها **بأسمائها الصريحة** داخل نفس المعاملة (ليست ضمن الحلقة).

**اختبار العدّ (Dart):**
```dart
for (final t in DatabaseService.ledgerTables) {
  expect(await count(t), before[t] > 0 ? 0 : 0);  // مالية ⇒ 0
}
expect(await count('accounts'), beforeAccounts);   // ثابت
expect(await count('session'), 1);
expect(await meta('lang'), beforeLang);
expect(await meta('theme_mode'), beforeTheme);
expect(await meta('opening_start_date'), isNull);
expect(await count('_ops'), 0);
expect(await count('_history'), 0);
```

---

## 3) مصفوفة الفشل (ملاحظتك 5)

| السيناريو | ما يحدث على الخادم | ما يحدث محلياً | النتيجة |
|---|---|---|---|
| انقطاع قبل وصول الطلب | لا شيء | لا شيء | أعد المحاولة |
| **انقطاع بعد وصول الطلب** | كل شيء نُفِّذ (ذرّي) أو لم يُنفَّذ | لا شيء | إن نُفِّذ: محلي قديم لكن `device_lock=true` يمنع الرفع؛ الاستئناف: أعد التشغيل ⇒ RPC تكتشف `device_lock` وتكمل/تنجح، أو `ops_reset_rollback` |
| فشل إلغاء الأجهزة داخل الدالة | تُلغى المعاملة كلها | لا شيء | لا حالة وسطى |
| فشل المسح المحلي | السحابة مصفّرة ومؤرشفة | المعاملة تُلغى | `ops_reset_rollback(batch)` |
| جهاز قديم يحاول الرفع أثناء/بعد | `device_lock` أو `revoked` أو الأرضية | — | مرفوض 42501 |
| جهاز يحاول إعادة تسجيل نفسه | `devices_insert_lock` / `no_unrevoke` | — | استثناء |

---

## 4) الاختبارات المطلوبة في CI (Dart)

`test/financial_reset_test.dart`:
1. تصفير ناجح ⇒ كل جدول مالي = 0 + `_ops`/`_history` = 0 + `meta.opening_start_date` محذوف.
2. البقاء: `accounts` (Gmail/PIN/salt) · `session` · `_sync_state` (رموز + `device_id`) · `lang/theme/proof_used_*`.
3. `pending>0` ⇒ رفض قبل أي تغيير.
4. محرّك: عملية بـ`hlc <= floor` ⇒ لا تُطبَّق ولا تُرفع، وتُحذف من `_ops`.
5. عزل حسابين: تصفير A ⇒ B مطابق تماماً (قيم، لا أعداد).
6. فشل نقل السحابة ⇒ لا تغيير محلي (المعاملة لم تبدأ).
7. فشل بعد النقل ⇒ الخطأ واضح ويذكر `batch`، والمفاتيح سليمة.

`SELFTEST_v2.sql` (يُنفَّذ بعد التنفيذ فقط، داخل `begin … rollback`): يحاكي جهازاً ملغى، جهازاً أثناء القفل، HLC قديمة، فك الإلغاء، وإعادة التسجيل — ويطبع PASS/FAIL لكل حالة.
