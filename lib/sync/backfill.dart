/// تعبئة أولى (Backfill v1) — تحويل الصفوف القديمة إلى عمليات مزامنة قابلة للرفع.
///
/// المشكلة: كل كتابة جديدة تُسجَّل في `_ops`، لكن الصفوف التي أُنشئت قبل وجود
/// نظام العمليات (مصاريف/سلع المحل، الأرصدة الافتتاحية، تاريخ البداية، سجل
/// النشاط) موجودة محلياً بلا أي سجل ⇒ لا تصل السحابة أبداً ولا تعود بعد
/// إعادة التثبيت.
///
/// الضمانات:
/// - **مرة واحدة لكل قاعدة**: مفتاح `sync_backfill_v1` في `_sync_state`.
/// - **حتمية**: `op_id` = `bf1-<sha256>` من محتوى العملية، و`uuid` المفقود
///   يُشتق من نفس المحتوى ⇒ جهازان يُنتجان نفس العملية ونفس المعرّف.
/// - **لا تكرار**: أي (entity, entity_key) له عملية بالفعل يُتخطّى، و`op_id`
///   مفتاح أساسي محلي والخادم يتجاهل المكرر (`on_conflict=op_id`).
/// - **لا يمس أي مبلغ**: يُضيف سجلات عمليات فقط، ويُثبّت `uuid` الناقص.
/// - داخل معاملة واحدة: إمّا تكتمل كلها أو لا شيء (ويُعاد المحاولة لاحقاً).
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import 'op_log.dart';
import 'op_recorder.dart';

class LedgerBackfill {
  const LedgerBackfill({this.auditLimit = 300});

  /// مفتاح الحالة: وجوده يعني أن التعبئة نُفِّذت (لا تُعاد أبداً).
  static const String stateKey = 'sync_backfill_v1';

  /// **بوابة الموافقة**: لا تُشغَّل التعبئة تلقائياً في التطبيق قبل موافقة
  /// صريحة على رفع بيانات الحساب الحقيقي. تُفتح عند البناء فقط بـ
  /// `--dart-define=HESABATI_BACKFILL=true` (أو عبر `run()` صراحةً في اختبار).
  static const bool autoEnabled =
      bool.fromEnvironment('HESABATI_BACKFILL', defaultValue: false);

  /// سقف صفوف `audit_log` المشمولة: ما قبله يبقى محلياً فقط (مقصود وموثّق،
  /// حتى لا يتحول أول رفع إلى مئات الكيلوبايتات على شبكة ضعيفة).
  final int auditLimit;

  /// يعيد عدد العمليات المكتوبة (`0` إن كانت التعبئة قد نُفِّذت سابقاً).
  Future<int> run(Database db, {OpRecorder? recorder}) async {
    final log = const OpLog();
    final done = await log.getState(db, stateKey);
    if (done != null && done.isNotEmpty) return 0;

    final rec = recorder ?? OpRecorder();
    var written = 0;

    await db.transaction((txn) async {
      // 1) جداول المفتاح التلقائي: مصاريف وسلع المحل.
      for (final table in const <String>['shop_expenses', 'shop_goods']) {
        final rows = await txn.query(table);
        for (final raw in rows) {
          final row = Map<String, Object?>.from(raw);
          final localId = row.remove('id');
          var uid = (row['uuid'] as String?)?.trim() ?? '';
          if (uid.isEmpty) {
            uid = _uuidFromHash('$table|${jsonEncode(_sorted(row))}');
            row['uuid'] = uid;
            await txn.update(
              table,
              <String, Object?>{'uuid': uid},
              where: 'id = ?',
              whereArgs: <Object?>[localId],
            );
          }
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

      // 2) الأرصدة الافتتاحية (مفتاحها الطبيعي: box).
      final openings = await txn.query('openings');
      for (final raw in openings) {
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

      // 3) تاريخ بداية التقارير — المفتاح الوحيد المسموح من `meta`.
      final metaRows = await txn.query(
        'meta',
        where: 'key = ?',
        whereArgs: const <Object?>['opening_start_date'],
        limit: 1,
      );
      if (metaRows.isNotEmpty) {
        final row = <String, Object?>{
          'key': 'opening_start_date',
          'value': metaRows.first['value'],
        };
        if (!await _known(txn, 'meta', 'opening_start_date')) {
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
      }

      // 4) أيام المحل الحالية (مفتاحها: date).
      final days = await txn.query('shop_days');
      for (final raw in days) {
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

      // 5) سجل النشاط (آخر [auditLimit] صفاً فقط).
      final audits = await txn.rawQuery(
        'SELECT * FROM audit_log ORDER BY id DESC LIMIT ?',
        <Object?>[auditLimit],
      );
      for (final raw in audits) {
        final row = Map<String, Object?>.from(raw);
        final localId = row.remove('id');
        var uid = (row['uuid'] as String?)?.trim() ?? '';
        if (uid.isEmpty) {
          uid = _uuidFromHash('audit_log|${jsonEncode(_sorted(row))}');
          row['uuid'] = uid;
          await txn.update(
            'audit_log',
            <String, Object?>{'uuid': uid},
            where: 'id = ?',
            whereArgs: <Object?>[localId],
          );
        }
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
  Future<Map<String, int>> plan(Database db) async {
    final out = <String, int>{};
    if ((await const OpLog().getState(db, stateKey))?.isNotEmpty == true) {
      return out; // نُفِّذت سابقاً ⇒ لا شيء سيُرفع.
    }
    for (final table in const <String>['shop_expenses', 'shop_goods']) {
      var count = 0;
      for (final row in await db.query(table)) {
        final uid = (row['uuid'] as String?)?.trim() ?? '';
        final key = uid.isEmpty ? 'pending-uuid:${row['id']}' : uid;
        if (!await _known(db, table, key)) count++;
      }
      if (count > 0) out[table] = count;
    }
    var openings = 0;
    for (final row in await db.query('openings')) {
      final box = (row['box'] as String?)?.trim() ?? '';
      if (box.isNotEmpty && !await _known(db, 'openings', box)) openings++;
    }
    if (openings > 0) out['openings'] = openings;

    final metaRows = await db.query(
      'meta',
      where: 'key = ?',
      whereArgs: const <Object?>['opening_start_date'],
      limit: 1,
    );
    if (metaRows.isNotEmpty &&
        !await _known(db, 'meta', 'opening_start_date')) {
      out['meta'] = 1;
    }

    var days = 0;
    for (final row in await db.query('shop_days')) {
      final date = (row['date'] as String?)?.trim() ?? '';
      if (date.isNotEmpty && !await _known(db, 'shop_days', date)) days++;
    }
    if (days > 0) out['shop_days'] = days;

    final audits = await db.rawQuery(
      'SELECT uuid, id FROM audit_log ORDER BY id DESC LIMIT ?',
      <Object?>[auditLimit],
    );
    var auditCount = 0;
    for (final row in audits) {
      final uid = (row['uuid'] as String?)?.trim() ?? '';
      final key = uid.isEmpty ? 'pending-uuid:${row['id']}' : uid;
      if (!await _known(db, 'audit_log', key)) auditCount++;
    }
    if (auditCount > 0) out['audit_log'] = auditCount;

    return out;
  }

  /// هل يوجد سجل عملية سابق لنفس الصف؟ (يمنع أي مضاعفة عند إعادة المحاولة)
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

  /// `op_id` حتمي من محتوى العملية — نفس العملية على جهازين = نفس المعرّف.
  static String _opId(String entity, String entityKey, Map<String, Object?> row) {
    final digest = sha256.convert(
      utf8.encode('bf1|$entity|$entityKey|${jsonEncode(_sorted(row))}'),
    );
    return 'bf1-${digest.toString().substring(0, 32)}';
  }

  /// `uuid` بشكل v4 صالح مشتق من المحتوى (حتمي، لا عشوائية).
  static String _uuidFromHash(String seed) {
    final hex = sha256.convert(utf8.encode(seed)).toString();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-4'
        '${hex.substring(13, 16)}-a${hex.substring(17, 20)}-'
        '${hex.substring(20, 32)}';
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
