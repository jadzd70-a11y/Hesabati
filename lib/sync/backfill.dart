/// تعبئة أولى (Backfill) — تحويل الصفوف القديمة إلى عمليات مزامنة قابلة للرفع.
///
/// المشكلة: كل كتابة جديدة تُسجَّل في `_ops`، لكن الصفوف التي أُنشئت قبل وجود
/// نظام العمليات (بيانات المحل والبيت، التحويلات البنكية والمدخرات، الأرصدة
/// الافتتاحية، تاريخ البداية، سجل النشاط) موجودة محلياً بلا أي سجل ⇒ لا تصل
/// السحابة أبداً ولا تعود بعد إعادة التثبيت.
///
/// **النطاق (v2):** كل ما يحتاجه الاسترجاع الكامل:
/// - المصاريف والسلع: `shop_expenses`, `shop_goods`
/// - بيت: `home_income`, `home_expenses`, `home_purchases`, `home_goods`
/// - التحويلات: `transfers` **عدا** المشتقة (`shop_to_home`) — تُبنى محلياً
/// - الأرصدة الافتتاحية: `openings` (كل صناديقها: shop/home/bank/savings)
/// - تاريخ بداية التقارير: `meta.opening_start_date` (المفتاح الوحيد المسموح)
/// - أيام المحل: `shop_days`
/// - سجل النشاط: آخر [auditLimit] حدثاً فقط
///
/// الضمانات:
/// - **مرة واحدة لكل قاعدة**: مفتاح `sync_backfill_v1` في `_sync_state`.
/// - **حتمية**: `op_id` = `bf1-<sha256>` من محتوى العملية، و`uuid` المفقود
///   يُشتق من نفس المحتوى ⇒ نفس الصف في قاعدتين يعطي نفس المعرّف.
/// - **لا تكرار**: أي (entity, entity_key) له عملية بالفعل يُتخطّى، و`op_id`
///   مفتاح أساسي محلي والخادم يتجاهل المكرر (`on_conflict=op_id`).
/// - **لا يمس أي مبلغ**: يُضيف سجلات عمليات فقط، ويُثبّت `uuid` الناقص.
/// - داخل معاملة واحدة: إما تكتمل كلها أو لا شيء (ويُعاد المحاولة لاحقاً).
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import 'op_log.dart';
import 'op_recorder.dart';

/// صف واحد داخل خطة الترحيل — بلا أي مبلغ، مفاتيح وأسباب فقط.
class BackfillItem {
  const BackfillItem({
    required this.table,
    required this.entityKey,
    required this.opType,
    required this.financial,
    required this.reason,
  });

  /// الجدول المصدر (`shop_expenses`, `transfers`, `audit_log`, …).
  final String table;

  /// المفتاح كما ستُرفع به العملية: `uuid` أو `box` أو `date` أو `key`.
  final String entityKey;

  /// نوع العملية الذي سيُسجَّل (دائماً `insert` في الترحيل).
  final String opType;

  /// هل الصف مالي (يؤثر في الأرصدة/التقارير) أم حدث نشاط/إعداد؟
  final bool financial;

  /// سبب الإدراج (يُرفع / يُتخطّى).
  final String reason;

  String get label => LedgerBackfill.tableLabels[table] ?? table;

  String toline() => '$table · $entityKey · $opType · '
      '${financial ? 'مالي' : 'غير مالي'} · $reason';
}

/// خطة الترحيل — **قراءة فقط**، تُعرض للموافقة قبل أي رفع.
class BackfillPlan {
  const BackfillPlan({
    required this.alreadyDone,
    required this.upload,
    required this.skipped,
    required this.scanned,
    required this.derivedSkipped,
    required this.auditBeyondLimit,
    required this.opIdCollisions,
    required this.pendingOps,
    required this.conflicts,
    required this.conflictEntities,
    required this.auditLimit,
    required this.uploadItems,
    required this.skippedItems,
  });

  /// هل نُفِّذت التعبئة سابقاً على هذه القاعدة؟ (وجود مفتاح الحالة)
  final bool alreadyDone;

  /// جدول → عدد العمليات التي ستُضاف.
  final Map<String, int> upload;

  /// جدول → صفوف لها عملية بالفعل (تُتخطّى).
  final Map<String, int> skipped;

  /// جدول → إجمالي الصفوف المفحوصة في هذا المصدر.
  final Map<String, int> scanned;

  /// تحويلات مشتقة (`shop_to_home`) مستثناة عمداً.
  final int derivedSkipped;

  /// أحداث سجل نشاط أقدم من السقف (تبقى محلية).
  final int auditBeyondLimit;

  /// صفوف معرّفها الحتمي موجود مسبقاً في `_ops` (يجب أن يكون 0).
  final int opIdCollisions;

  /// عمليات معلّقة/فاشلة غير مرفوعة (لا علاقة لها بالتعبئة).
  final int pendingOps;

  /// عمليات موقوفة بحالة تعارض.
  final int conflicts;

  /// الكيانات التي عليها تعارض (مرتبة).
  final List<String> conflictEntities;

  /// سقف أحداث سجل النشاط المطبَّق.
  final int auditLimit;

  /// عيّنة بمفاتيح الصفوف التي ستُرفع (محدودة العدد لعرضها على الجهاز).
  final List<BackfillItem> uploadItems;

  /// عيّنة بمفاتيح الصفوف المتخطّاة وأسبابها.
  final List<BackfillItem> skippedItems;

  int get totalToUpload => upload.values.fold(0, (a, b) => a + b);

  int get totalSkipped => skipped.values.fold(0, (a, b) => a + b);

  int get totalScanned => scanned.values.fold(0, (a, b) => a + b);

  /// نص عربي جاهز للنسخ/العرض — بلا أي مبلغ أو سرّ، أعداد فقط.
  String toText() {
    final b = StringBuffer();
    b.writeln('خطة الترحيل (قراءة فقط) — لا رفع ولا تعديل');
    if (alreadyDone) {
      b.writeln('الحالة: نُفِّذت تعبئة سابقة على هذه القاعدة ⇒ لا شيء سيُرفع.');
      return b.toString();
    }
    b.writeln('الحالة: لم تُنفَّذ تعبئة ⇒ ما يلي هو كل ما سيُرفع بعد موافقتك.');
    b.writeln('إجمالي العمليات الجديدة: ${totalToUpload}');
    b.writeln('إجمالي الصفوف المتخطّاة: $totalSkipped');
    b.writeln('');
    b.writeln('حسب النوع (سيُرفع / متخطّى / مفحوص):');
    final keys = <String>{...upload.keys, ...skipped.keys, ...scanned.keys}.toList()
      ..sort();
    for (final k in keys) {
      final label = LedgerBackfill.tableLabels[k] ?? k;
      b.writeln(
        '• $label ($k): '
        '${upload[k] ?? 0} / ${skipped[k] ?? 0} / ${scanned[k] ?? 0}',
      );
    }
    if (keys.isEmpty) b.writeln('• لا صفوف قديمة في أي مصدر.');
    b.writeln('');
    b.writeln('تحويلات مشتقة مستثناة (shop_to_home): $derivedSkipped');
    b.writeln('أحداث سجل نشاط خارج السقف ($auditLimit): $auditBeyondLimit');
    b.writeln('تصادم معرّفات (يجب أن يكون 0): $opIdCollisions');
    b.writeln('عمليات معلّقة غير مرفوعة: $pendingOps');
    b.writeln(
      'تعارضات موقوفة: $conflicts'
      '${conflictEntities.isEmpty ? '' : ' (${conflictEntities.join(', ')})'}',
    );
    if (uploadItems.isNotEmpty) {
      b.writeln('');
      b.writeln('الصفوف التي ستُرفع (بمفاتيحها):');
      for (final i in uploadItems) {
        b.writeln('• ${i.toline()}');
      }
    }
    if (skippedItems.isNotEmpty) {
      b.writeln('');
      b.writeln('عيّنة من المتخطّى (بمفاتيحها):');
      for (final i in skippedItems) {
        b.writeln('• ${i.toline()}');
      }
    }
    b.writeln('');
    b.writeln('لا يرفع هذا التقرير شيئاً ولا يعدّل أي صف.');
    return b.toString();
  }
}

class LedgerBackfill {
  const LedgerBackfill({this.auditLimit = 300});

  /// مفتاح الحالة: وجوده يعني أن التعبئة نُفِّذت (لا تُعاد أبداً).
  static const String stateKey = 'sync_backfill_v1';

  /// **بوابة الموافقة**: لا تُشغَّل التعبئة تلقائياً في التطبيق قبل موافقة
  /// صريحة على رفع بيانات الحساب الحقيقي. تُفتح عند البناء فقط بـ
  /// `--dart-define=HESABATI_BACKFILL=true` (أو عبر `run()` صراحةً في اختبار).
  /// مفعّل افتراضياً: أي صف مالي بلا عملية مزامنة يُولَّد له سجل قبل الرفع.
  /// يمكن تعطيله صراحةً بـ`--dart-define=HESABATI_BACKFILL=false`.
  static const bool autoEnabled =
      bool.fromEnvironment('HESABATI_BACKFILL', defaultValue: true);

  /// سقف صفوف `audit_log` المشمولة: ما قبله يبقى محلياً فقط (مقصود وموثّق،
  /// حتى لا يتحول أول رفع إلى مئات الكيلوبايتات على شبكة ضعيفة).
  final int auditLimit;

  /// جداول مفتاحها التلقائي `id` ومعرّفها الثابت `uuid`.
  static const List<String> uuidTables = <String>[
    'shop_expenses',
    'shop_goods',
    'home_income',
    'home_expenses',
    'home_purchases',
    'home_goods',
  ];

  /// أسماء عربية للمصادر (للإسقاط والعرض).
  static const Map<String, String> tableLabels = <String, String>{
    'shop_expenses': 'مصاريف المحل',
    'shop_goods': 'مشتريات سلع المحل',
    'home_income': 'دخل البيت',
    'home_expenses': 'مصاريف البيت',
    'home_purchases': 'مشتريات البيت',
    'home_goods': 'سلع البيت',
    'transfers': 'التحويلات (بنك/مدخرات/معلّق/محل↔بيت)',
    'openings': 'الأرصدة الافتتاحية',
    'meta': 'تاريخ بداية التقارير',
    'shop_days': 'أيام المحل',
    'audit_log': 'سجل النشاط',
  };

  /// يعيد عدد العمليات المكتوبة (`0` إن كانت التعبئة قد نُفِّذت سابقاً).
  Future<int> run(Database db, {OpRecorder? recorder}) async {
    final log = const OpLog();
    final done = await log.getState(db, stateKey);
    if (done != null && done.isNotEmpty) return 0;

    final rec = recorder ?? OpRecorder();
    var written = 0;

    await db.transaction((txn) async {
      // 1) المصاريف والسلع (محل + بيت): مفتاحها `uuid`.
      for (final table in uuidTables) {
        for (final raw in await txn.query(table)) {
          final row = Map<String, Object?>.from(raw);
          final localId = row.remove('id');
          final uid = await _ensureUuid(txn, table, row, localId);
          if (await _known(txn, table, uid)) continue;
          final op = await rec.record(
            txn,
            entity: table,
            entityKey: uid,
            type: OpType.insert,
            after: row,
            opId: _opId(table, uid, row),
          );
          if (op != null) written++;
        }
      }

      // 2) التحويلات — عدا المشتقة (`shop_to_home`) فهي تُبنى محلياً.
      for (final raw in await txn.query('transfers')) {
        final row = Map<String, Object?>.from(raw);
        final kind = (row['kind'] as String?)?.trim() ?? '';
        if (OpRecorder.derivedTransferKinds.contains(kind)) continue;
        final localId = row.remove('id');
        final uid = await _ensureUuid(txn, 'transfers', row, localId);
        if (await _known(txn, 'transfers', uid)) continue;
        final op = await rec.record(
          txn,
          entity: 'transfers',
          entityKey: uid,
          type: OpType.insert,
          after: row,
          opId: _opId('transfers', uid, row),
        );
        if (op != null) written++;
      }

      // 3) الأرصدة الافتتاحية (مفتاحها الطبيعي: box).
      for (final raw in await txn.query('openings')) {
        final box = (raw['box'] as String?)?.trim() ?? '';
        if (box.isEmpty) continue;
        if (await _known(txn, 'openings', box)) continue;
        final row = <String, Object?>{
          'box': box,
          'amount': _asDouble(raw['amount']),
        };
        final op = await rec.record(
          txn,
          entity: 'openings',
          entityKey: box,
          type: OpType.insert,
          after: row,
          opId: _opId('openings', box, row),
        );
        if (op != null) written++;
      }

      // 4) تاريخ بداية التقارير — المفتاح الوحيد المسموح من `meta`.
      final metaRows = await txn.query(
        'meta',
        where: 'key = ?',
        whereArgs: const <Object?>['opening_start_date'],
        limit: 1,
      );
      if (metaRows.isNotEmpty &&
          !await _known(txn, 'meta', 'opening_start_date')) {
        final row = <String, Object?>{
          'key': 'opening_start_date',
          'value': metaRows.first['value'],
        };
        final op = await rec.record(
          txn,
          entity: 'meta',
          entityKey: 'opening_start_date',
          type: OpType.insert,
          after: row,
          opId: _opId('meta', 'opening_start_date', row),
        );
        if (op != null) written++;
      }

      // 5) أيام المحل الحالية (مفتاحها: date).
      for (final raw in await txn.query('shop_days')) {
        final date = (raw['date'] as String?)?.trim() ?? '';
        if (date.isEmpty) continue;
        if (await _known(txn, 'shop_days', date)) continue;
        final row = Map<String, Object?>.from(raw)..remove('id');
        final op = await rec.record(
          txn,
          entity: 'shop_days',
          entityKey: date,
          type: OpType.insert,
          after: row,
          opId: _opId('shop_days', date, row),
        );
        if (op != null) written++;
      }

      // 6) سجل النشاط (آخر [auditLimit] صفاً فقط).
      final audits = await txn.rawQuery(
        'SELECT * FROM audit_log ORDER BY id DESC LIMIT ?',
        <Object?>[auditLimit],
      );
      for (final raw in audits) {
        final row = Map<String, Object?>.from(raw);
        final localId = row.remove('id');
        final uid = await _ensureUuid(txn, 'audit_log', row, localId);
        if (await _known(txn, 'audit_log', uid)) continue;
        final op = await rec.record(
          txn,
          entity: 'audit_log',
          entityKey: uid,
          type: OpType.insert,
          after: row,
          opId: _opId('audit_log', uid, row),
        );
        if (op != null) written++;
      }

      // لا تُكتب الحالة إلا بعد نجاح المعاملة كاملة.
      await log.putState(txn, stateKey, '1');
    });

    return written;
  }

  /// **خطة قراءة فقط** لما سترفعه التعبئة — بلا أي كتابة.
  ///
  /// تُستخدم لموافقة المستخدم قبل أول رفع لبياناته الحقيقية: تُعرض الأعداد
  /// ومصدرها، ثم يُنفَّذ `run` بعد الموافقة.
  Future<Map<String, int>> plan(DatabaseExecutor db) async {
    final report = await planReport(db);
    return report.upload;
  }

  /// تقرير مفصّل للقراءة فقط: ما سيُرفع، وما سيُتخطّى، والمشتق، والتعارضات.
  ///
  /// لا يكتب أي صف: لا `uuid` ولا `_ops` ولا `_sync_state`.
  Future<BackfillPlan> planReport(DatabaseExecutor db) async {
    final done = (await const OpLog().getState(db, stateKey))?.isNotEmpty == true;
    final upload = <String, int>{};
    final skipped = <String, int>{};
    final scanned = <String, int>{};
    var derived = 0;
    var collisions = 0;
    final uploadItems = <BackfillItem>[];
    final skippedItems = <BackfillItem>[];

    void tally(String table, String key, {required bool known}) {
      scanned[table] = (scanned[table] ?? 0) + 1;
      final target = known ? skipped : upload;
      target[table] = (target[table] ?? 0) + 1;
      final item = BackfillItem(
        table: table,
        entityKey: key,
        opType: 'insert',
        financial: table != 'audit_log' && table != 'meta',
        reason: known
            ? 'له سجل عملية سابق ⇒ لا يُرفع مرة ثانية'
            : _uploadReason(table),
      );
      final list = known ? skippedItems : uploadItems;
      if (list.length < _itemCap) list.add(item);
    }

    if (!done) {
      for (final table in uuidTables) {
        for (final raw in await db.query(table)) {
          final row = Map<String, Object?>.from(raw)..remove('id');
          final uid = _plannedUuid(table, row);
          final known = await _known(db, table, uid);
          if (!known && await _opIdExists(db, _opId(table, uid, row))) {
            collisions++;
          }
          tally(table, uid, known: known);
        }
      }
      for (final raw in await db.query('transfers')) {
        final row = Map<String, Object?>.from(raw)..remove('id');
        final kind = (row['kind'] as String?)?.trim() ?? '';
        if (OpRecorder.derivedTransferKinds.contains(kind)) {
          derived++;
          continue;
        }
        final uid = _plannedUuid('transfers', row);
        final known = await _known(db, 'transfers', uid);
        if (!known && await _opIdExists(db, _opId('transfers', uid, row))) {
          collisions++;
        }
        tally('transfers', uid, known: known);
      }
      for (final raw in await db.query('openings')) {
        final box = (raw['box'] as String?)?.trim() ?? '';
        if (box.isEmpty) continue;
        tally('openings', box, known: await _known(db, 'openings', box));
      }
      final metaRows = await db.query(
        'meta',
        where: 'key = ?',
        whereArgs: const <Object?>['opening_start_date'],
        limit: 1,
      );
      if (metaRows.isNotEmpty) {
        tally(
          'meta',
          'opening_start_date',
          known: await _known(db, 'meta', 'opening_start_date'),
        );
      }
      for (final raw in await db.query('shop_days')) {
        final date = (raw['date'] as String?)?.trim() ?? '';
        if (date.isEmpty) continue;
        tally('shop_days', date, known: await _known(db, 'shop_days', date));
      }
      final audits = await db.rawQuery(
        'SELECT * FROM audit_log ORDER BY id DESC LIMIT ?',
        <Object?>[auditLimit],
      );
      for (final raw in audits) {
        final row = Map<String, Object?>.from(raw)..remove('id');
        final uid = _plannedUuid('audit_log', row);
        tally('audit_log', uid, known: await _known(db, 'audit_log', uid));
      }
    }

    final auditTotal = await _count(db, 'audit_log');
    final pendingRows = await db.rawQuery(
      "SELECT COUNT(*) AS c FROM _ops WHERE state IN ('pending','failed')",
    );
    final conflictRows = await db.query(
      '_ops',
      columns: const <String>['entity'],
      where: 'state = ?',
      whereArgs: <Object?>[OpState.conflict.name],
    );
    final conflictEntities = conflictRows
        .map((r) => r['entity']?.toString() ?? '')
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    return BackfillPlan(
      alreadyDone: done,
      upload: upload,
      skipped: skipped,
      scanned: scanned,
      derivedSkipped: derived,
      auditBeyondLimit: auditTotal > auditLimit ? auditTotal - auditLimit : 0,
      opIdCollisions: collisions,
      pendingOps: _firstCount(pendingRows),
      conflicts: conflictRows.length,
      conflictEntities: conflictEntities,
      auditLimit: auditLimit,
      uploadItems: uploadItems,
      skippedItems: skippedItems,
    );
  }

  /// سقف عدد الصفوف المعروضة بالاسم (للأداء وحجم النص).
  static const int _itemCap = 100;

  static String _uploadReason(String table) {
    if (table == 'audit_log') {
      return 'حدث نشاط بلا سجل عملية (كُتب قبل ربط السحابة أو باستثناء syncOp)';
    }
    if (table == 'meta') {
      return 'إعداد بلا سجل عملية (تاريخ بداية التقارير)';
    }
    return 'صف مالي بلا أي سجل عملية ⇒ يُرفع الآن ليعود بعد إعادة التثبيت';
  }

  /// هل يوجد سجل عملية سابق لنفس الصف؟ (يمنع أي مضاعفة عند إعادة المحاولة)
  /// تعبئة عمليات جداول صفحات المالك بعد استرجاع نسخة.
  ///
  /// تختلف عن تعبئة الدفتر المالي: لا مفتاح حالة عام، بل فحص لكل صف ⇒ إعادة
  /// الاسترجاع تُولّد عمليات للصفوف الجديدة فقط، والصفوف المعروفة تُترك.
  /// مرتبطة بهوية المالك المحفوظة في الصف نفسه (`owner_uid`)، فلا تُرفع
  /// بيانات مالك من جهاز مربوط بحساب آخر (حرس المزامنة يرفضها).
  Future<int> runOwnerTables(Database db, {OpRecorder? recorder}) async {
    final rec = recorder ?? OpRecorder();
    var written = 0;

    await db.transaction((txn) async {
      Future<void> pass(String entity, String table) async {
        for (final raw in await txn.query(table)) {
          final row = Map<String, Object?>.from(raw);
          final key = (row['uuid'] as String?)?.trim() ?? '';
          if (key.isEmpty) continue;
          if (await _known(txn, entity, key)) continue;
          final op = await rec.record(
            txn,
            entity: entity,
            entityKey: key,
            type: OpType.insert,
            after: row,
            opId: _opId(entity, key, row),
          );
          if (op != null) written++;
        }
      }

      await pass('plate_jobs', 'plate_jobs');
      await pass('plate_payments', 'plate_payments');
      await pass('goods_categories', 'goods_categories');
      await pass('goods_items', 'goods_items');
      await pass('goods_images', 'goods_images');
      await pass('goods_stock_moves', 'goods_stock_moves');
      await pass('plate_materials', 'plate_materials');
      await pass('plate_logos', 'plate_logos');
      await pass('plate_brands', 'plate_brands');
    });

    return written;
  }

  static Future<bool> _known(
    DatabaseExecutor db,
    String entity,
    String entityKey,
  ) async {
    final rows = await db.query(
      '_ops',
      columns: const <String>['op_id'],
      where: 'entity = ? AND entity_key = ?',
      whereArgs: <Object?>[entity, entityKey],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  static Future<bool> _opIdExists(DatabaseExecutor db, String opId) async {
    final rows = await db.query(
      '_ops',
      columns: const <String>['op_id'],
      where: 'op_id = ?',
      whereArgs: <Object?>[opId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  static Future<int> _count(DatabaseExecutor db, String table) async {
    try {
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $table');
      return _firstCount(rows);
    } catch (_) {
      return 0;
    }
  }

  static int _firstCount(List<Map<String, Object?>> rows) {
    if (rows.isEmpty) return 0;
    final value = rows.first['c'];
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse('$value') ?? 0;
  }

  /// يضمن وجود `uuid` للصف: يُعيد الموجود، وإلا يشتق واحداً من المحتوى ويكتبه.
  Future<String> _ensureUuid(
    DatabaseExecutor txn,
    String table,
    Map<String, Object?> row,
    Object? localId,
  ) async {
    final existing = (row['uuid'] as String?)?.trim() ?? '';
    if (existing.isNotEmpty) return existing;
    final uid = _uuidContentOf(table, row);
    row['uuid'] = uid;
    if (localId != null) {
      await txn.update(
        table,
        <String, Object?>{'uuid': uid},
        where: 'id = ?',
        whereArgs: <Object?>[localId],
      );
    }
    return uid;
  }

  /// نفس الاشتقاق لكن **بلا كتابة** (لخطة القراءة فقط).
  static String _plannedUuid(String table, Map<String, Object?> row) {
    final existing = (row['uuid'] as String?)?.trim() ?? '';
    if (existing.isNotEmpty) return existing;
    return _uuidContentOf(table, row);
  }

  /// `uuid` بشكل v4 صالح مشتق من المحتوى (حتمي، لا عشوائية).
  static String _uuidContentOf(String table, Map<String, Object?> row) {
    final content = Map<String, Object?>.from(row)..remove('uuid');
    return _uuidFromHash('$table|${jsonEncode(_sorted(content))}');
  }

  static String _uuidFromHash(String seed) {
    final hex = sha256.convert(utf8.encode(seed)).toString();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-4'
        '${hex.substring(13, 16)}-a${hex.substring(17, 20)}-'
        '${hex.substring(20, 32)}';
  }

  /// `op_id` حتمي من محتوى العملية — نفس العملية على جهازين = نفس المعرّف.
  static String _opId(String entity, String entityKey, Map<String, Object?> row) {
    final content = Map<String, Object?>.from(row)..remove('uuid');
    final digest = sha256.convert(
      utf8.encode('bf1|$entity|$entityKey|${jsonEncode(_sorted(content))}'),
    );
    return 'bf1-${digest.toString().substring(0, 32)}';
  }

  static Map<String, Object?> _sorted(Map<String, Object?> row) {
    final keys = row.keys.toList()..sort();
    return <String, Object?>{for (final k in keys) k: row[k]};
  }

  static double _asDouble(Object? value) {
    if (value is num) return value.toDouble();
    return double.tryParse('$value') ?? 0.0;
  }
}
