# R50 — المرحلة (ب) النسخة 5 — للمراجعة فقط

**لم يُعدَّل أي ملف تنفيذي.** الفروق عن v4:

| # | الملاحظة | التغيير |
|---|---|---|
| 2 | التراجع بعد الاكتمال | الخادم يرفضه الآن؛ الكود يعالج الرسالة ويشرح البديل (استعادة من `.hsbenc`) |
| 3 | الأجهزة القديمة | الكود يعرض «هذا الجهاز ملغى» بدل خطأ خام، ولا يعيد المحاولة بلا نهاية |
| 4 | التوافق | معالجة رفض الرفع أثناء نافذة التصفير كحالة مؤقتة لا كخطأ دائم |

---

## 1) `financial_reset_service.dart` — فرق v5

```diff
+  /// بعد `complete_my_reset` لم يبقَ تراجع تلقائي.
+  /// أي تراجع لاحق يحتاج استعادة يدوية من نسخة `.hsbenc`.
+  Future<ResetOutcome> undoLastReset() async {
+    final database = await db.database;
+    final batch = await _getState(database, 'reset_batch');
+    if (batch == null) throw const FinancialResetException('لا يوجد تصفير مسجَّل.');
+    try {
+      await client.rpcResetRollback(session: session, batch: batch);
+    } on HttpTransportException catch (e) {
+      if (e.status == 409 || e.status == 400) {
+        throw const FinancialResetException(
+          'انتهت نافذة التراجع: التصفير مكتمل. '
+          'لاستعادة بياناتك استخدم نسخة .hsbenc من «النسخ الاحتياطي والاستعادة».',
+        );
+      }
+      throw FinancialResetException('تعذّر التراجع: ${e.message}');
+    }
+    await _setState(database, 'last_pulled_hlc', '');
+    return ResetOutcome(
+      cloudDeleted: 0, localDeleted: 0, revokedDevices: 0,
+      resetHlc: '', archiveBatch: batch, resumed: true,
+    );
+  }
```

> `HttpTransportException` يحمل `status`؛ إن لم يكن موجوداً يُضاف حقل اختياري (تغيير بسيط في `http_transport.dart`).

---

## 2) `sync_engine.dart` — نافذة التصفير ليست فشلاً دائماً

```diff
       final accepted = await transport.push(...);
       await log.markUploaded(db, accepted);
+    } on HttpTransportException catch (e) {
+      if (e.status == 403 || e.status == 400) {
+        // نافذة تصفير مفتوحة: العمليات تبقى محلياً بحالة pending
+        _set(SyncStatus.paused('التصفير قيد التنفيذ — ستُستأنف المزامنة تلقائياً'));
+        return SyncReport.paused();
+      }
+      rethrow;
```

---

## 3) `cloud_account_screen.dart` — رسالة الجهاز الملغى

```diff
-        final blob = await _account!.fetchDeviceKeyBlob(...);
+        final blob = await _account!.fetchDeviceKeyBlob(...);
         if (blob == null) {
-          _error('تعذر جلب مفتاح الجهاز');
+          _error('هذا الجهاز ملغى أو غير مسجَّل. سجّل الدخول من الجهاز الحالي، '
+                 'أو أضف جهازاً جديداً من «الأمان» بعد انتهاء التصفير.');
         }
```

---

## 4) الإعدادات — 9 عناصر (بلا تغيير عن الخطة)

| # | العنصر |
|---|---|
| 1 | الحساب وGmail |
| 2 | الأمان وتغيير PIN |
| 3 | الأرصدة الافتتاحية |
| 4 | النسخ الاحتياطي والاستعادة |
| 5 | المزامنة |
| 6 | اللغة والمظهر |
| 7 | التحقق من التحديثات |
| 8 | حول التطبيق |
| 9 | المساعدة والدعم |

المتقدّم (7 نقرات على «حول التطبيق»): حالة تشفير القاعدة · النسخ النصية · سجل النشاط والتعارضات · تقرير الترحيل · معرّف الجهاز/إصدار المفتاح · فصل السحابة · أدوات التشخيص · «تصفير البيانات المالية».

---

## 5) اختبارات الكود المطلوبة (لم تُشغَّل — لا Flutter/Dart في بيئتي)

| # | الحالة | المتوقع |
|---|---|---|
| 1 | `undoLastReset` بعد الاكتمال | رسالة «انتهت نافذة التراجع»، لا استعادة |
| 2 | رفع أثناء القفل | `SyncStatus.paused`، العمليات تبقى `pending` |
| 3 | جهاز ملغى يسجّل | رسالة عربية، لا محاولة لا نهائية |
| 4 | `resumePending` بعد إقلاع | يكمل `complete_my_reset` أو التراجع |
| 5 | 7 حالات v3 (محلي) | كما هي |
