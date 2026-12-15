# تصميم تقني — المجموعة B: إغلاق فجوات المزامنة + إصلاح الجلسات

**التاريخ:** 2026-12-14 · **الفرع:** `arena/a2fb9b3b-hesabati` · **النوع: تصميم فقط**
**لم يُنفَّذ أي شيء:** لا كود، لا migration، لا deploy، لا تغيير Supabase، لا حساب تجريبي، ولا لمس لمصروف 1.00 DH أو للحساب الحقيقي. كل أرقام الأسطر هنا من الشجرة الحالية (commit `872042e`).

---

## 0) ملخّص القرارات التصميمية

| # | القرار | السبب |
|---|---|---|
| D1 | **مرجع واحد** لكل كتابة: صف + `audit_log` + `_ops` داخل **نفس المعاملة** (`BEGIN…COMMIT`) | أي فشل في التسجيل يُلغي الكتابة المالية ⇒ لا سجل بلا عملية ولا عملية بلا سجل |
| D2 | **لا تغيير على Supabase إطلاقاً** — `ops` جدول عام (`op_id,user_id,device_id,hlc,ciphertext,created_at`) ونوع الكيان مشفّر داخل الحمولة | لا migration، لا deploy، لا تعديل RLS |
| D3 | `op_id` **حتمي** للـbackfill فقط (`bf1-<sha256>`)، وعشوائي (UUIDv4) للعمليات الحيّة | الحتمية تمنع الازدواج بين جهازين وفي إعادة المحاولة |
| D4 | `shop_to_home` يبقى **مشتقاً** ولا يُزامن؛ يُعاد بناؤه بعد كل سحب عبر `LedgerInvariants.applyShopToHome` (إدراج فقط، بلا حذف أو تعديل مبلغ) | يحافظ على قرار التصميم القائم ويُصلح النتيجة |
| D5 | سجل النشاط المعروض يقرأ **`audit_log`** (المُزامن) لا `_history` (المحلي) | سجل المستخدم يجب أن ينجو من إعادة التثبيت |
| D6 | إصلاح الجلسات **منفصل تماماً** عن B: تغيير في واجهة الدخول + دالة خروج على الخادم | مستقل، منخفض المخاطر، قابل للتنفيذ أولاً |

---

## 1) خريطة الفجوات (سبب الجذر)

المزامنة تعرف ما يُسجَّل في `_ops` فقط عبر `OpRecorder.record()` — وله **5 مواضع** في التطبيق:

```
ledger_repository.dart:188   التزامات/تحويلات (bank, savings, pending)
ledger_repository.dart:397   إضافة صف بيت (income/expenses/purchases/goods)
ledger_repository.dart:423   تعديل صف بيت
ledger_repository.dart:442   حذف صف بيت
shop_repository.dart:280     حفظ يوم المحل (lacis + worker + daily_profit)
```

كل كتابة لا تمرّ من هنا **غير موجودة بالنسبة للسحابة**:

| # | البيانات | موضع الكتابة | الحالة | إصلاح |
|---|---|---|---|---|
| 1 | مصاريف المحل | `shop_repository.dart:428` `_addEntry('shop_expenses')` | ❌ لا op | **B1** |
| 2 | سلع المحل | `shop_repository.dart:428` `_addEntry('shop_goods')` | ❌ | **B1** |
| 3 | تعديل/حذف مصاريف وسلع المحل | `:445`, `:465` | ❌ | **B1** |
| 4 | كاش اليوم | `:295` `saveCashToday` | ❌ | **B2** |
| 5 | تحويل محل ← بيت | `:337` `transferToHome` | ❌ | **B2** |
| 6 | الأرصدة الافتتاحية | `ledger_repository.dart:612` / `:658` | ❌ | **B3** |
| 7 | تاريخ بداية الحسابات | `ledger_repository.dart:645` و`:582` (`meta`) | ❌ | **B3** |
| 8 | `audit_log` | `app_database.dart:260` | ❌ | **B5** |
| 9 | `shop_to_home` المشتق | `shop_repository.dart:176` | ❌ بالتصميم | **B4** (إعادة بناء، لا مزامنة) |

**عيوب بنية إضافية اكتُشفت أثناء التصميم (B7):**
- `sync_engine.dart:155` يقدّم مؤشّر `last_pulled_hlc` إلى أقصى HLC في الدفعة **حتى لو فشل تطبيق بعضها** ⇒ فقدان صامت دائم.
- `http_transport.dart:642-648` يفك التشفير بلا `try` ⇒ عملية واحدة غير قابلة للفك تُسقِط جولة المزامنة **كلها** إلى الأبد (`_runOnce` يلتقطها كـ«بلا إنترنت»).
- `HlcClock` يُنشأ من الصفر عند كل تشغيل (`hlc.dart:64`) ولا يُهيَّأ من آخر HLC ⇒ إذا رجعت ساعة الجهاز، تُنتج عمليات بترتيب أدنى من عمليات موجودة، فلا تُسحب أبداً (`hlc > since`).

---

## 2) النمط المرجعي (القالب الذي ستتبعه كل الإصلاحات)

هذا هو نفس نمط `ledger_repository._addRow` الناجح — سيُعتمد حرفياً:

```dart
Future<void> _addEntry(String table, String date, num amount, String? note) async {
  final value = amount.toDouble();
  _check(value);                       // تحقق قبل أي كتابة
  final db  = await _service.database;
  final uid = uuidV4();                // معرّف ثابت عبر الأجهزة (مطلوب للمفتاح)
  final row = <String, Object?>{
    'uuid': uid,
    'date': date,
    'amount': value,
    'note': cleanNote,
    'created_at': DateTime.now().toIso8601String(),
  };
  await db.transaction((txn) async {   // (1) صف + (2) audit + (3) op — ذرّياً
    await txn.insert(table, row);
    await _service.audit(txn, table, 'insert', 'date=$date amount=$value');
    await _recorder.record(txn,
        entity: table, entityKey: uid, type: OpType.insert, after: row);
  });
}
```

### التشفير: أين يحدث بالضبط؟

**لا تُشفّر داخل المستودع ولا داخل `_ops`.** الحمولة تُخزَّن محلياً نصية (لازمة للعمل بلا شبكة وللبحث)، وتُشفَّر **مرة واحدة عند الرفع** في `SupabaseSyncTransport.push` (`http_transport.dart:608-635`):

```
envelope = {entity, entity_key, op_type, op_group, payload}
ciphertext = AEAD(dataKey, nonce12, json(envelope))       // dataKey = HKDF(MK, "hesabati/e2ee/v1/<user_id>")
AAD = "hesabati/e2ee/v1/<user_id>/<entity>/<entity_key>/<op_id>/<op_type>"
```

⇒ إضافة أنواع جديدة **لا تحتاج أي كود تشفير**، فقط أن تحمل: `entity` معروفاً في `SyncEngine.entityKeys`، و`entity_key` ثابتاً، و`payload` قابلاً لـJSON. وهذا شرط يتحقّق تلقائياً في النمط أعلاه.

---

## 3) تفصيل الإصلاحات

### B1 — مصاريف وسلع المحل (أعلى قيمة، متوسط المخاطر)

**الملف:** `lib/data/shop_repository.dart`
**الدوال:** `_addEntry` (:428) · `_updateEntry` (:445) · `_deleteEntry` (:465، وواجهاتها `addExpense/addGoods/updateExpense/updateGoods/deleteExpense/deleteGoods` 410-427)

| الدالة | التغيير |
|---|---|
| `_addEntry` | توليد `uuid` وإدراجه في الصف + `record(insert, entityKey: uuid, after: row)` |
| `_updateEntry` | **قراءة الصف قبل التعديل** (`SELECT * WHERE id=?`) لالتقاط `uuid` واللقطة `before` + `record(update, before, after)` |
| `_deleteEntry` | قراءة الصف قبل الحذف + `record(delete, entityKey: uuid, before: row)` — لا `payload` بعد الحذف |

مهم: `_updateEntry`/`_deleteEntry` الحاليتان **لا تقرأان الصف** أصلاً، فلا بد من إضافة استعلام — وهو أيضاً تحسين صحيح (اليوم لا يعرفان ماذا عدّلا).

**تحقق قبل الكتابة:** إن كان `uuid` فارغاً (صف قديم) يُولَّد ويُحفظ أولاً داخل نفس المعاملة، ثم يُسجَّل.

---

### B2 — كاش اليوم وتحويل محل ← بيت

**الملف:** `lib/data/shop_repository.dart`

| الدالة | التغيير |
|---|---|
| `saveCashToday` (:295) | بعد كتابة `shop_days`: `record(entity: 'shop_days', entityKey: date, type: update (أو insert), before, after)` بحيث يشمل الصف **daily_profit** الجديد |
| `transferToHome` (:337) | نفس الشيء: `record` على `shop_days` بعد تغيير `lacis` و`daily_profit` |
| `_syncShopToHomeTransfer` (:176) | **لا يتغيّر** — يبقى مشتقاً غير مسجَّل (يُفهم من `op_recorder.dart:59`) |

**قاعدة إلزامية:** يُسجَّل `shop_days` **مرة واحدة** لكل استدعاء، بعد كل التعديلات، لتجنّب عمليتين متتاليتين على نفس الصف في نفس المعاملة.

---

### B3 — الأرصدة الافتتاحية وتاريخ البداية

**الملف:** `lib/data/ledger_repository.dart` — `saveOpeningBalances` (:612) و`setOpening` (:658) و`setOpeningStartDate` (:582)

```
entity: 'openings' , entity_key: 'shop' | 'home' | 'bank' | 'savings' , payload: {box, amount}
entity: 'meta'     , entity_key: 'opening_start_date'               , payload: {key, value}
```

- **ثلاث دوال لا واحدة:** `saveOpeningBalances` (تحفظ الخمسة معاً)، `setOpening` (صندوق واحد)، و`setOpeningStartDate` (:582، تحفظ التاريخ وحده) — كلها تحتاج التسجيل، وإلا بقي مسار «تعديل التاريخ» بلا مزامنة.
- **لا مخطط جديد:** `openings` مفتاحه الطبيعي `box` و`meta` مفتاحه `key`، والمحرّك يعرفهما أصلاً (`sync_engine.dart:94-107`).
- **حماية مطلوبة:** المحرّك يجب أن يرفض أي `meta` خارج قائمة بيضاء `{'opening_start_date'}` — حتى لا يُسحب `lang`/`theme_mode`/`proof_used_*` من حساب/جهاز آخر.
- ترتيب الحفظ: الأربعة + التاريخ في معاملة واحدة ⇒ 5 عمليات. مقبول (نادر).

---

### B4 — إعادة بناء `shop_to_home` بعد السحب

**المشكلة:** بعد الاسترجاع، `shop_days.daily_profit` يعود، لكن صف التحويل المشتق لا يعود (مستثنى بالتصميم) ⇒ رصيد البيت ينقص بمجموع الكاش اليومي. **ولا شيء في التطبيق يستدعي `applyShopToHome` اليوم** (تحقّقتُ: الدالة معرَّفة في `ledger_invariants.dart:245` وغير مستدعاة).

**الحل:** بعد كل جولة مزامنة ناجحة:

```dart
final rep = await const LedgerInvariants().auditShopToHome(db);   // قراءة فقط
if (!rep.isClean) {
  await const LedgerInvariants().applyShopToHome(db, reason: 'after_pull');
}
```

- `applyShopToHome` **تُدرج فقط** الصف الناقص، وتُسجّل في `_history` قابلاً للتراجع (`undoReconcile` :321). لا تحذف ولا تُعدّل مبلغاً — لذلك آمنة على أرشفة 1.00 DH وعلى بياناتك.
- **حيث الملف:** لا نضعها داخل `SyncEngine._apply` (تعمل داخل معاملة قراءة/كتابة واحدة وقد تُبطئها)، بل في `SyncCoordinator._runOnce` بعد `report.ok` (`sync_coordinator.dart:137-175`) وفي أول فتح بعد الدخول.
- **الحالة الشاذة (`amountMismatch`)** لا تُصلَح تلقائياً؛ تُعرض للمراجعة. `applyShopToHome` الحالية تتجاهلها — وهذا سلوك مقصود نُبقيه.

---

### B5 — `audit_log` وسجل النشاط

**الحل المركزي:** `AppDatabase.audit()` (`app_database.dart:260`) يُصبح:

```dart
Future<void> audit(db, entity, action, details, {bool syncOp = true}) async {
  final uid = uuidV4();
  await db.insert('audit_log', {'uuid': uid, 'entity': entity, 'action': action,
                                'details': details, 'created_at': now});
  if (syncOp) {
    await _recorder.record(db, entity: 'audit_log', entityKey: uid,
        type: OpType.insert, after: {uuid, entity, action, details, created_at});
  }
}
```

مزايا هذا الموضع: **كل** نقاط الكتابة (≈25 موضعاً) تُغطّى دون تعديلها، و`audit()` تُستدعى دائماً داخل نفس معاملة التغيير المالي.

**استثناءات إلزامية `syncOp: false`:**
| الموضع | السبب |
|---|---|
| `ledger_invariants.dart:300` | نتيجة إصلاح داخلية، لا حدث مستخدم |
| `backup_repository.dart:72/245/482` | أحداث استرجاع محلية |
| `app_database.dart:127` | تنظيف ملفات محلية |

**الازدواج في الأثر:** كل إجراء مستخدم يصبح عمليتين (المالية + الـaudit). الحجم يتضاعف تقريباً — مقبول لأنه نصّ صغير (سجل واحد ≈ 150-300 بايت مشفّراً)، ويجب قياسه في الاختبار.

**سجل النشاط في الواجهة:** `activity_repository.recent()` يقرأ `_history` (:91) — و`_history` محلي لا يُزامن ⇒ بعد إعادة التثبيت يظهر فارغاً. القرار D5:
- الشاشة تعرض **`audit_log`** (المُزامن، ينجو من الاسترجاع) كقائمة أساسية.
- `_history` يبقى للسجل التقني (تعارضات، وصول من جهاز آخر، إصلاحات) ويُعرض في قسم منفصل.
- إضافة اختيارية (لاحقاً): عمود `device_id` في `audit_log` لمعرفة مصدر السجل.

---

### B6 — توافق البيانات القديمة (backfill)

**المشكلة:** صفوفك الحالية (مصاريف المحل، السلع، الأرصدة، audit) موجودة محلياً بلا أي `_ops`. بدون backfill، أول رفع لن يحملها، والاسترجاع سيبقى ناقصاً.

**التصميم:**

| البند | القرار |
|---|---|
| التفعيل | مرة واحدة لكل قاعدة: `_sync_state['sync_backfill_v1']` غائب ⇒ نفّذ ثم اكتب `'1'` |
| التوقيت | **قبل** أول `pull` بعد الترقية، وداخل معاملة واحدة |
| النطاق | `shop_expenses`, `shop_goods`, `openings`, `meta(opening_start_date)` + لقطة `shop_days` الحالية + آخر **300** صف `audit_log` |
| `op_id` | حتمي: `bf1-` + `sha256(entity|entityKey|type|json(payload))` أول 32 حرفاً |
| HLC | من ساعة الجهاز (`next()`) — الترتيب صحيح لأنها أحدث ما لدينا |
| التكرار | (1) `INSERT OR IGNORE` محلياً على `op_id`، (2) الخادم `on_conflict=op_id` + `resolution=ignore-duplicates` (`http_transport.dart:552-558`) ⇒ نفس العملية من جهازين = صف واحد |
| الصفوف بلا `uuid` | تُولَّد `uuid` واحدة حتمية من تجزئة `table|id|created_at|amount` قبل التسجيل، وتُحفظ في الصف |
| التخطّي | أي صف له بالفعل عملية في `_ops` بنفس (entity, entity_key) ⇒ يُتخطّى (لا مضاعفة لما سُجّل سابقاً) |
| السقف | `audit_log` محدود بـ300 سطر؛ ما قبله يبقى محلياً فقط ويُوثَّق صراحةً |
| الأثر | **يرفع بياناتك الحالية إلى السحابة** ⇒ لا يُنفَّذ إلا بموافقتك، وعلى الحساب التجريبي أولاً |

**مخاطر:** أول رفع كبير (مئات العمليات) قد يستغرق دقائق على شبكة ضعيفة ⇒ يُقسَّم على دفعات `pending(limit: 200)` الموجودة أصلاً، مع مؤشّر تقدّم.

---

### B7 — تقوية الترتيب والمؤشّر وفك التشفير (مخاطر فقدان صامت)

| # | الموضع | الخلل | الإصلاح |
|---|---|---|---|
| B7.1 | `sync_engine.dart:153-157` | `last_pulled_hlc` يتقدّم إلى `maxHlc` رغم وجود عمليات لم تُطبَّق | تخزين **أدنى HLC غير مُطبَّق** كسقف: `lastPulled = min(maxHlc, minUnapplied)` وإعادة المحاولة في الجولة التالية |
| B7.2 | `http_transport.dart:642-648` | فشل فك تشفير عملية واحدة يُسقِط الجولة كلها | `try/catch` حول `open`، تُعاد العمليات غير المقروءة كعدد `unreadable`، ولا تُوقف الجولة |
| B7.3 | `hlc.dart:64` | الساعة تبدأ من صفر عند كل تشغيل | تهيئة `HlcClock(initial: max(hlc) من _ops ∪ last_pulled)` عند أول تسجيل في كل جلسة |
| B7.4 | `sync_engine.dart:236-290` | يقبل أي `entity_key` من السحابة | التحقق: للجداول ذات `uuid` يجب أن يطابق `payload.uuid == entity_key`، وإلا تُوقف العملية كتعارض |
| B7.5 | `sync_engine.dart:94` | `meta` يقبل أي مفتاح | قائمة بيضاء `{'opening_start_date'}` |

B7 لا يغيّر ما يُرفع — فقط يمنع الفقدان الصامت. لذلك يُنفَّذ **أولاً**.

---

## 4) جدول تسجيل العمليات لكل نوع بيانات (المرجع النهائي)

| الكيان | `entity_key` | شكل `payload` | أنواع العمليات | من يُسجّل |
|---|---|---|---|---|
| `shop_days` | `date` | `{date, lacis, worker, daily_profit, created_at, updated_at}` | insert/update | `saveDay` + **B2** |
| `shop_expenses` | `uuid` | الصف كاملاً بلا `id` | insert/update/delete | **B1** |
| `shop_goods` | `uuid` | كما فوق | insert/update/delete | **B1** |
| `home_income/expenses/purchases/goods` | `uuid` | كما فوق | insert/update/delete | قائم |
| `transfers` | `uuid` | `{uuid, kind, date, amount, note, created_at}` | insert/update/delete | قائم (`shop_to_home` مستثنى) |
| `openings` | `box` | `{box, amount}` | insert/update | **B3** |
| `meta` | `key` | `{key, value}` | insert/update | **B3** |
| `audit_log` | `uuid` | `{uuid, entity, action, details, created_at}` | insert فقط | **B5** |

كلها تُشفَّر بنفس المسار (AEAD + AAD) — لا استثناء ولا نوع «غير مشفّر».

---

## 5) منع التكرار عند إعادة المحاولة (ثلاث طبقات)

| الطبقة | الآلية | السلوك |
|---|---|---|
| محلية | `_ops.op_id` PRIMARY KEY + `ConflictAlgorithm.ignore` (`op_log.dart:143`, `op_recorder.dart:92`) | تسجيل نفس العملية مرتين ⇒ صف واحد |
| الشبكة | `POST /rest/v1/ops?on_conflict=op_id` + `resolution=ignore-duplicates` | إعادة رفع نفس `op_id` ⇒ تُتجاهل |
| التطبيق | `if (await log.isKnown(op.opId)) skip` + إدراج بالمفتاح الطبيعي/`uuid` | تطبيق نفس العملية مرتين ⇒ لا صف ثانٍ ولا مبلغ مضاعف |
| Backfill | `op_id` حتمي من محتوى العملية (B6) | جهازان يبنيان نفس العملية ⇒ `op_id` واحد |

**لا يوجد «إعادة محاولة» على مستوى الإجراء المالي:** إذا فشل الحفظ، لا صف ولا op؛ إذا نجح، الـop موجود وستُرفع تلقائياً. النقطة الوحيدة التي تحتاج حذراً هي **الـbackfill**، وقد عولجت بالحتمية.

---

## 6) التعديل والحذف والتعارض

| الحالة | ما يُسجَّل | ما يحدث على الجهاز الآخر |
|---|---|---|
| تعديل | `op_type=update` + لقطة **بعد** التعديل | يحدّث الصف بنفس `uuid` |
| حذف | `op_type=delete` + لقطة **قبل** الحذف | يحذف الصف بنفس `uuid` (tombstone في `_ops` بحالة `acked`) |
| حذف صف غير موجود | — | `markReceived` وتخطٍّ (لا خطأ) — `sync_engine.dart:236-243` |
| تعارض (تعديل محلي غير مرفوع أحدث) | تُوقف الواردة بحالة `conflict` + `_history` | لا طمس صامت — تظهر في شاشة التعارضات |
| `shop_to_home` | لا يُسجَّل | يُعاد بناؤه محلياً (B4) |

**سجل النشاط:** كما في B5 — يُعرض من `audit_log`، والتعارضات من `_ops`، وحركات الإصلاح من `_history`.

---

## 7) التوافق بين القديم والجديد

| السيناريو | الأثر | الضمانة |
|---|---|---|
| جهاز بصفوف قديمة بلا `uuid` | يُملأ `uuid` عند الحاجة | العمود موجود (`schema_v2.dart:159-181`) و`CREATE UNIQUE INDEX … WHERE uuid IS NOT NULL` |
| جهاز لم يُحدَّث بعد | يتجاهل `openings`/`meta`? لا: يعرفهما أصلاً في `entityKeys` ويطبّقهما | توافق أمامي/خلفي بلا كسر |
| نسخة JSON قديمة | لا تحتوي `audit_log.uuid` ⇒ يُستورد بـNULL، والـbackfill يولّد له | مسار `_validateRow` يقبل غياب `uuid` |
| استرجاع نسخة JSON على جهاز جديد | `_ops` **لا** تُمسح (`ledgerTables` لا تشملها، `app_database.dart:33-45`) ⇒ لا موجة رفع مكرّر | مقصود ومُتحقَّق |
| قاعدة أحدث من التطبيق | `schemaVersion` لا يتغيّر في هذه المجموعة | لا downgrade ولا حاجة لـv3 |

**هل نحتاج نسخة مخطط جديدة؟** لا. كل ما نحتاجه أعمدة موجودة. تبقى v3 ضرورة فقط إذا أضفنا `audit_log.device_id` (بند اختياري مؤجّل).

---

## 8) تغييرات قاعدة البيانات وSupabase

| الوجهة | التغيير | التفصيل |
|---|---|---|
| **Supabase** | **صفر** | لا جدول، لا عمود، لا سياسة، لا RLS، لا migration. الحمولات تُخزَّن في `ops.ciphertext` كما هي |
| قاعدة الهاتف | **صفر إلزامي** | الأعمدة والجداول كافية |
| قاعدة الهاتف (اختياري مؤجّل) | `audit_log.device_id TEXT` | لتمييز مصدر السجل بعد الاسترجاع — يحتاج v3 + اختبار ترقية |
| `_sync_state` | مفتاح جديد `sync_backfill_v1` | ليس مخططاً، مجرد صف |

⚠️ ملاحظة قائمة: المشروع **بلا تاريخ migrations على Supabase** (المخطط طُبّق بـSQL مباشر). لذلك أي تغيير خادمي لاحقاً يحتاج مساراً يدوياً موثّقاً — سبب إضافي لتجنّبه الآن.

---

## 9) الاختبارات المطلوبة

### 9.1 جديدة (وحدة، `flutter test`)

| الملف | يغطّي | التأكيدات الأساسية |
|---|---|---|
| `test/repository_ops_test.dart` | B1, B2, B3, B5 | كل دالة مستودع تُنتج **بالضبط** عدد العمليات المتوقع، بالحقول الصحيحة، وداخل معاملة واحدة |
| `test/backfill_test.dart` | B6 | تشغيل مرتين ⇒ لا مضاعفة؛ `op_id` متطابق بين جهازين؛ عدّادات مطابقة؛ 300 سطر كحد |
| `test/sync_cursor_test.dart` | B7.1 | عملية غير قابلة للتطبيق لا تُقدّم المؤشّر؛ تُطبَّق في الجولة التالية |
| `test/hlc_seed_test.dart` | B7.3 | رجوع ساعة الجهاز لا يُنتج HLC أدنى من آخر HLC صادر |
| `test/restore_roundtrip_test.dart` | الكل | جهاز A يبني دفتراً (11 جدولاً) → رفع → جهاز B فارغ → دخول → **كل جدول مطابق** (عدد + مجموع) + الأرصدة + `audit_log` |
| `test/delete_propagation_test.dart` | §6 | حذف على A يُمحى على B؛ تعديل يصل؛ الحذف المكرّر لا يرمي |
| `test/session_single_test.dart` | S | **طلب `POST /auth/v1/token` واحد** لكل دخول (عدّاد داخل `FakeSupabase`) |
| `test/logout_calls_test.dart` | S | `POST /auth/v1/logout` يُستدعى عند الخروج/فشل TOTP، ولا يمنع الخروج عند فشل الشبكة |

### 9.2 تعديل موجود

| الملف | التعديل |
|---|---|
| `test/all_entities_sync_test.dart` | اليوم يسجّل العمليات يدوياً عبر `recorder` — يجب إضافة نسخة تمرّ من **المستودعات** (هذا بالضبط ما سمح للخلل بالمرور) |
| `test/activity_repository_test.dart` | القراءة من `audit_log` + تعارضات `_ops` |
| `test/shop_to_home_reconcile_test.dart` | إضافة حالة «يوم بلا تحويل بعد سحب» ⇒ B4 تُدرج صفاً واحداً فقط |
| `test/support/fake_supabase.dart` | إضافة `POST /auth/v1/logout` + `requestLog` لعدّ الطلبات + مسار `scopes` |
| `test/ledger_integrity_test.dart` | يبقى «لا تغيير في بايتات الدفتر من عمليات المصادقة» — يجب أن ينجح بعد S |
| `integration_test/entities_sync_test.dart` | مسار حقيقي على الجهاز: مستودع → op → رفع/سحب |

### 9.3 اختبارات يجب ألا تفشل بعد الإصلاح (حرس تراجع)

`test/ledger_integrity_test.dart` · `test/upgrade_preserves_data_test.dart` · `test/schema_v2_migration_test.dart` · `test/backup_safety_test.dart` · `test/e2ee_payload_test.dart` · `test/phone_identity_restore_test.dart` · `test/rls_static_audit_test.dart`.

### 9.4 اختبار القبول على الجهاز (بعد الموافقة)
هو نفس خطة `FULL_LEDGER_RESTORE_TEST_PLAN_AR.md` على الحساب التجريبي — والنجاح = **كل** صفوف §3.7 مطابقة، لا 12/15.

---

## 10) ترتيب التنفيذ والمخاطر

| المرحلة | المحتوى | الملفات | المخاطر | التخفيف | معيار الإيقاف |
|---|---|---|---|---|---|
| **P1** | B7 (مؤشّر، ساعة، فك تشفير، تحقق المفاتيح) | `sync_engine.dart`, `http_transport.dart`, `hlc.dart` | منخفض | اختبارات وحدة فقط؛ لا تغيير سلوك رفع | فشل أي اختبار تراجع |
| **P2** | B1 (مصاريف/سلع المحل) | `shop_repository.dart` + اختبار جديد | **متوسط**: أكثر مسار استخداماً | المعاملة الذرّية + اختبارات المستودع قبل الدمج | أي صف بلا op بعد الإصلاح |
| **P3** | B2 (كاش اليوم/تحويل) | `shop_repository.dart` | متوسط: يمسّ `saveDay` المشترك | تشغيل `shop_to_home_reconcile_test` + سيناريو اليوم الكامل | اختلاف في `daily_profit` بعد دوران |
| **P4** | B4 (إعادة بناء المشتق) | `sync_coordinator.dart`, `ledger_invariants.dart` | متوسط: يكتب في `transfers` بعد كل سحب | إدراج فقط + journal قابل للتراجع + عدّاد صفوف | إدراج صف مكرّر لنفس اليوم |
| **P5** | B3 (افتتاحيات + تاريخ) | `ledger_repository.dart`, `sync_engine.dart` (بيضاء meta) | منخفض | 5 عمليات نادرة | مفتاح `meta` غير مسموح يعبر |
| **P6** | B5 (audit + شاشة النشاط) | `app_database.dart`, `activity_repository.dart`, `activity_screen.dart` | متوسط: مضاعفة الحجم + شاشة | `syncOp:false` للاستثناءات الثلاثة | أي op من مسار استرجاع/إصلاح |
| **P7** | B6 (backfill) | جديد `lib/sync/backfill.dart`, `sync_coordinator.dart` | **أعلى**: يرفع بياناتك الحالية إلى السحابة | حساب تجريبي أولاً + تقسيم دفعات + سقف 300 + مراجعة عدد العمليات قبل/بعد | زيادة عمليات غير متوقّعة أو فشل في منتصف الدفعات |
| **P8** | S (الجلسات) | `login_screen.dart`, `cloud_restore_screen.dart`, `account_service.dart`, `http_transport.dart` | منخفض-متوسط: يمسّ الدخول | مستقلة زمنياً؛ يمكن تنفيذها أولاً | فشل دخول أو تكرار جلسات |

**تقدير الحجم:** ≈ 6 ملفات إنتاج معدّلة + 3 جديدة، و≈ 300-450 سطراً صافياً، و8 ملفات اختبار.

**قاعدة إلزامية:** كل مرحلة تُدمج منفصلة، وتُشغَّل عليها الاختبارات الحالية كلها قبل التالية.

---

## 11) تصميم منفصل — الجلسات (S)

### 11.1 السبب المؤكد

```
login_screen.dart:83   pre = await rest.signIn(...)            → جلسة #1
login_screen.dart:104  cloud.loginWithEmailPassword(...)
account_service.dart:1223  auth = await rest.signIn(...)       → جلسة #2
```

الجلسة #1 **لا تُستخدم** ولا تُغلق. لا يوجد في المشروع كله أي استدعاء لـ`/auth/v1/logout` (تحقّقت بالبحث الشامل)، و`signOut()` (`account_service.dart:764-777`) يمسح الحالة المحلية فقط.
نفس النمط: `cloud_restore_screen.dart:100` (تحقّق مسبق) ثم `loginWithPhonePassword` (`account_service.dart:874` → `:888`).
ومسارات إضافية تُنشئ جلسات لا تُغلق: `issueNewRecoveryKey` (:509)، `recoverWithKey` (:566)، تغيير كلمة المرور (:832/1695/1768).

### 11.2 الإصلاح

| الخطوة | التفصيل |
|---|---|
| **S1** — دخول بمرحلة واحدة | استخراج "تذكرة" من `AccountService`: `beginLogin(email, pass) → LoginTicket{session, factors}` ثم `completeLogin(ticket, totpCode?)` يستخدم **نفس** الجلسة. الشاشة: `begin` ← فحص TOTP ← إنشاء الملف المحلي ← `complete`. حذف `signIn` المسبق من الشاشتين |
| **S2** — خروج من الخادم | `SupabaseRestClient.logout(session, {scope='local'})` → `POST /auth/v1/logout` (يُعيد 204، و`_send` يتعامل مع الجسم الفارغ). يُستدعى: عند «قطع الاتصال»، وعند إلغاء الدخول بعد `beginLogin`، وعند فشل بوابة TOTP |
| **S3** — إعادة استخدام الجلسة بدل دخول جديد | `issueNewRecoveryKey` ومسارات تغيير الكود تستخدم `session.accessToken` الحالية (مع تحديث عند الحاجة) بدل `rest.signIn` جديد |
| **S4** — تنظيف المتراكم (8 جلسات) | إجراء صريح في الإعدادات: «إنهاء كل الجلسات على كل الأجهزة» → `logout(scope=global)` + إعادة دخول واحدة. **يتطلب موافقة**، ويُخرج أي جهاز آخر |
| **S5** — الأجهزة | شاشة «أجهزتي» موجودة وتُلغى الجهاز (`http_transport.dart:488`). لكن `registerDevice` يعيد `revoked:false` عند أي دخول جديد (`:482`) ⇒ الإلغاء **لا يمنع** جهازاً يعرف كلمة المرور. الحل الكامل: إلغاء جهاز + `logout global` + (لاحقاً) تدوير `key_version`. يُوثَّق كحدّ معروف |

### 11.3 اختبارات S
1. `session_single_test.dart`: عدّاد `POST /auth/v1/token` = 1 لكل دخول (بريد وهاتف)، مع/بدون TOTP.
2. `logout_calls_test.dart`: خروج صريح ⇒ طلب logout واحد؛ فشل الشبكة ⇒ الخروج المحلي ينجح.
3. `cloud_signout_safety_test.dart` (قائم): يجب أن يظل «الخروج لا يمسّ البيانات المالية».
4. قياس حقيقي بعد التنفيذ: `auth.sessions` يتقدّم **+1** لكل دخول بدل +2.

---

## 12) ما لا يغطيه هذا التصميم (صراحةً)

- **تعارض جهازين حقيقي:** لا يزال `last-writer-wins` على مستوى الصف الكامل (`shop_days` مثلاً). حلّه دمج حقول أو CRDT — خارج النطاق.
- **الاسترجاع الكامل عبر «سجل إصلاح»** لا يغطي الأرصدة الافتتاحية قبل B3 (لهذا B3 قبل B6).
- **OPAQUE** ما زال غير موصول (مبني وغير مستخدم) — لا علاقة له بهذه المجموعة.
- **إلغاء الجهاز** ليس إلغاءً أمنياً حقيقياً (S5).
- **`audit_log` قبل الإصلاح** يبقى محلياً بلا استرجاع إلا آخر 300 سطر بعد B6.

---

## 13) الجدول الختامي

| أنجزناه | يعمل ومختبر | لم يكتمل | ما يجب فعله |
|---|---|---|---|
| تحديد كل بيانات لا تُرفع (9 أنواع) بملف وسطر | مزامنة البيت والتحويلات وأيام المحل | مصاريف وسلع المحل | P2 (B1) |
| تصميم نمط تسجيل موحّد مشفّر (AEAD + AAD) | فك التشفير وربط الهوية بالحمولة | كاش اليوم وتحويل محل←بيت | P3 (B2) |
| تصميم منع التكرار بثلاث طبقات + `op_id` حتمي | `on_conflict=op_id` على الخادم | الأرصدة الافتتاحية وتاريخ البداية | P5 (B3) |
| تصميم backfill آمن للبيانات القديمة | النسخ الاحتياطي المحلي (SQLite/JSON/مشفّر) | إعادة بناء `shop_to_home` بعد السحب | P4 (B4) |
| تشخيص 8 جلسات/3 أجهزة بالكود + تصميم S | إلغاء الجهاز من الواجهة (سطحي) | `audit_log` وسجل النشاط عبر الأجهزة | P6 (B5) |
| قائمة 8 اختبارات جديدة + تعديل 6 قائمة | — | فقدان صامت عند فشل فك التشفير / المؤشّر | P1 (B7) |
| صفر تغيير على Supabase (مثبت بالتصميم) | — | رفع البيانات القديمة | P7 (B6) بموافقتك |
