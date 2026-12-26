/// محرّك المزامنة — منطق فقط، بلا شبكة ولا مفاتيح.
///
/// الفصل مقصود: هذا الملف يُختبر بلا إنترنت، والشبكة تُضاف كنقل (transport).
///
/// قواعد عدم فقدان المال:
/// 1. عملية معروفة `op_id` لا تُطبَّق مرتين أبداً ⇒ لا احتساب مزدوج.
/// 2. إذا كان محلياً تغيير **أحدث** على نفس الصف، لا نطمسه: نُركن العملية
///    الواردة بحالة `conflict` ونُسجّلها في `_history` للمراجعة.
/// 3. الحذف يُطبَّق مع الاحتفاظ باللقطة (tombstone) ⇒ الاسترجاع ممكن.
/// 4. `shop_to_home` لا يأتي من السحابة كمصدر: يُشتق محلياً، وأي عملية واردة
///    له تُتجاهل صراحةً بدل احتسابها مرتين.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import '../data/app_database.dart';
import '../data/owner_access.dart';
import 'e2ee_payload.dart';
import 'op_log.dart';

/// نتيجة سحب واحدة.
///
/// [rows] ما نجح فكّ تشفيره فقط. [unreadableHlcs] عمليات وصلت ولم تُقرأ
/// (تشفير لا يفتح بمفتاح هذا الحساب، أو حقل ناقص). تُعيدها النقلة صراحةً
/// كي **لا يتقدّم مؤشّر السحب فوقها** فتُفقد إلى الأبد.
class PullResult {
  final List<Map<String, Object?>> rows;
  final List<String> unreadableHlcs;

  const PullResult({
    this.rows = const <Map<String, Object?>>[],
    this.unreadableHlcs = const <String>[],
  });

  bool get hasUnreadable => unreadableHlcs.isNotEmpty;
}

/// نقل العمليات إلى الخادم. التطبيق الحقيقي يستخدم HTTP؛ الاختبارات تستخدم ذاكرة.
abstract class SyncTransport {
  /// يرفع العمليات ويعيد معرّفات ما قُبل منها.
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  });

  /// يجلب العمليات الأحدث من [sinceHlc] (حصرياً).
  Future<PullResult> pull({
    required String userId,
    String? sinceHlc,
  });
}

/// نتيجة جولة مزامنة.
class SyncReport {
  final int pushed;
  final int applied;
  final int skipped;
  final int conflicts;
  final int unreadable;
  final bool offline;
  final String? error;

  const SyncReport({
    this.pushed = 0,
    this.applied = 0,
    this.skipped = 0,
    this.conflicts = 0,
    this.unreadable = 0,
    this.offline = false,
    this.error,
  });

  bool get ok => error == null;
}

/// نتيجة تطبيق دفعة واردة.
class ApplyOutcome {
  final int applied;
  final int skipped;
  final int conflicts;
  final String? maxHlc;

  /// عمليات **لم تُطبَّق ولم تُحفظ** (كيان غير معروف أو حمولة ناقصة).
  /// المؤشّر لا يتجاوزها، وإلا فُقدت بلا أي أثر.
  final List<String> unappliedHlcs;

  const ApplyOutcome({
    this.applied = 0,
    this.skipped = 0,
    this.conflicts = 0,
    this.maxHlc,
    this.unappliedHlcs = const <String>[],
  });
}

class SyncEngine {
  SyncEngine({
    required this.service,
    required this.transport,
    this.log = const OpLog(),
    this.masterKey,
  });

  final DatabaseService service;
  final SyncTransport transport;
  final OpLog log;

  /// MK الخاصة بالمستخدم — عند تمريرها تُشفَّر كل حمولات المزامنة قبل الرفع
  /// وتُفكّ بعد الجلب. الخادم لا يرى أي بيانات مالية بنص واضح.
  final Uint8List? masterKey;

  E2eePayload? get _codec => masterKey == null ? null : E2eePayload(masterKey: masterKey!);

  /// مفتاح حالة تشخيصي: آخر عمليات حُجبت عن التطبيق (بلا فقدان).
  static const String unreadableKey = 'unreadable_hlcs';

  /// مؤشّر السحب التالي.
  ///
  /// القاعدة: نتقدّم فوق كل عملية **حُفظت أو طُبّقت**، ولا نتجاوز أي عملية
  /// **لم تُحفظ** (فشل فك تشفير، كيان غير معروف، حمولة ناقصة) — وإلا صارت
  /// غير قابلة للجلب مرة أخرى (`hlc > since` حصري) وفُقدت بصمت.
  static String? advanceCursor({
    String? current,
    required Iterable<String> seen,
    required Iterable<String> blocked,
  }) {
    String? maxSeen;
    for (final h in seen) {
      if (h.isEmpty) continue;
      if (maxSeen == null || h.compareTo(maxSeen) > 0) maxSeen = h;
    }

    final blockers = blocked.where((h) => h.isNotEmpty).toList(growable: false)..sort();

    String? next;
    if (blockers.isEmpty) {
      next = maxSeen;
    } else {
      final minBlocked = blockers.first;
      for (final h in seen) {
        if (h.isEmpty) continue;
        if (h.compareTo(minBlocked) < 0 && (next == null || h.compareTo(next) > 0)) {
          next = h;
        }
      }
    }

    // المؤشّر لا يرجع إلى الخلف أبداً (وإلا أُعيد جلب كل التاريخ كل جولة).
    if (current != null &&
        current.isNotEmpty &&
        (next == null || next.compareTo(current) < 0)) {
      return current;
    }
    return next ?? current;
  }

  /// يسجّل المحجوب في حالة المزامنة (تشخيص مرئي، لا يغيّر أي بيانات).
  Future<void> _noteUnreadable(DatabaseExecutor db, List<String> blocked) async {
    try {
      final unique = blocked.where((h) => h.isNotEmpty).toSet().toList()..sort();
      final encoded = unique.isEmpty ? '' : jsonEncode(unique);
      final previous = await log.getState(db, unreadableKey) ?? '';
      if (previous == encoded) return;
      await log.putState(db, unreadableKey, encoded);
    } catch (_) {
      // حالة تشخيصية فقط — لا تُسقط جولة المزامنة.
    }
  }

  /// جداول مسموح بكتابتها من السحابة، ومفتاح كل جدول.
  /// أي كيان خارج هذه القائمة يُرفض — السحابة لا تكتب في جداول عشوائية.
  /// المفاتيح المسموح بمزامنتها من جدول `meta`. أي مفتاح آخر (اللغة، السمة،
  /// أعلام محلية) يبقى على جهازه ولا يُطبَّق من السحابة.
  static const Set<String> syncableMetaKeys = <String>{'opening_start_date'};

  static const Map<String, String> entityKeys = <String, String>{
    'shop_days': 'date',
    'openings': 'box',
    'meta': 'key',
    'shop_expenses': 'uuid',
    'shop_goods': 'uuid',
    'home_income': 'uuid',
    'home_expenses': 'uuid',
    'home_purchases': 'uuid',
    'home_goods': 'uuid',
    'transfers': 'uuid',
    'audit_log': 'uuid',
    // صفحات المالك (مستقلة تماماً عن الدفتر المالي)
    'plate_jobs': 'uuid',
    'plate_payments': 'uuid',
    'goods_items': 'uuid',
    'goods_images': 'uuid',
    'goods_stock_moves': 'uuid',
    'goods_categories': 'uuid',
    'plate_logos': 'uuid',
    'plate_materials': 'uuid',
    'plate_brands': 'uuid',
  };

  /// جولة كاملة: رفع ثم جلب ثم تطبيق.
  Future<SyncReport> syncNow({required String userId}) async {
    final db = await service.database;
    var pushed = 0;

    try {
      final pending = await log.pending(db);
      if (pending.isNotEmpty) {
        final codec = _codec;
        final outbound = pending.map((o) => o.toJson()).toList(growable: false);
        final accepted = await transport.push(
          userId: userId,
          ops: codec == null
              ? outbound
              : outbound.map((o) => codec.sealOp(o, userId: userId)).toList(growable: false),
        );
        await log.markUploaded(db, accepted);
        pushed = accepted.length;
      }

      final since = await log.getState(db, OpLog.lastPulledKey);
      final pulled = await transport.pull(userId: userId, sinceHlc: since);
      // عمليات حجبها النقل (تشفير لا يفتح) — لا تُطبَّق ولا يتقدّم المؤشّر فوقها.
      final blocked = <String>[...pulled.unreadableHlcs];

      // فك التشفير هنا أيضاً: ما لا يُفتح بحساب هذا المستخدم لا يُطبَّق أبداً،
      // لكنه يُحتسب محجوباً كي يُعاد جلبه بعد إصلاح المفتاح/البيانات.
      final codec = _codec;
      final readable = <Map<String, Object?>>[];
      var undecryptable = 0;
      for (final row in pulled.rows) {
        if (codec == null) {
          readable.add(row);
          continue;
        }
        try {
          readable.add(codec.openOp(row, userId: userId));
        } catch (_) {
          undecryptable++;
          final hlc = row['hlc'];
          if (hlc is String && hlc.isNotEmpty) blocked.add(hlc);
        }
      }

      final incoming = readable.map(OpRecord.fromJson).toList(growable: false);
      final outcome = await applyIncoming(db, incoming, userId: userId);
      blocked.addAll(outcome.unappliedHlcs);

      final nextCursor = advanceCursor(
        current: since,
        seen: incoming.map((o) => o.hlc),
        blocked: blocked,
      );
      if (nextCursor != null && nextCursor != since) {
        await log.putState(db, OpLog.lastPulledKey, nextCursor);
      }
      await _noteUnreadable(db, blocked);
      await log.putState(
        db,
        OpLog.lastSyncKey,
        DateTime.now().toIso8601String(),
      );

      return SyncReport(
        pushed: pushed,
        applied: outcome.applied,
        skipped: outcome.skipped + undecryptable,
        conflicts: outcome.conflicts,
        unreadable: blocked.toSet().length,
      );
    } catch (e) {
      // بلا شبكة: لا نُفقد شيئاً، العمليات تبقى pending.
      return SyncReport(pushed: pushed, offline: true, error: e.toString());
    }
  }

  /// يطبّق دفعة واردة داخل معاملة واحدة: إمّا كل ما يمكن تطبيقه أو لا شيء.
  Future<ApplyOutcome> applyIncoming(
    Database db,
    List<OpRecord> ops, {
    bool inTransaction = false,
    String? userId,
  }) async {
    if (inTransaction) {
      return _apply(txn: db, ops: ops, userId: userId);
    }
    late ApplyOutcome outcome;
    await db.transaction((txn) async {
      outcome = await _apply(txn: txn, ops: ops, userId: userId);
    });
    return outcome;
  }

  Future<ApplyOutcome> _apply({
    required DatabaseExecutor txn,
    required List<OpRecord> ops,
    String? userId,
  }) async {
    var applied = 0;
    var skipped = 0;
    var conflicts = 0;
    String? maxHlc;
    // عمليات لم تُطبَّق ولم تُحفظ (كيان غير معروف / حمولة ناقصة): تُحجب عن
    // المؤشّر كي تُعاد محاولتها، بدل أن تُتجاوز إلى الأبد.
    final unapplied = <String>[];

    for (final op in ops) {
      if (maxHlc == null || op.hlc.compareTo(maxHlc) > 0) {
        maxHlc = op.hlc;
      }

      // 1) مكررة؟ لا تُطبَّق مرتين.
      if (await log.isKnown(txn, op.opId)) {
        skipped++;
        continue;
      }

      // 1.b) صفحات المالك: تُطبَّق فقط إذا كانت هوية الجلسة هي هوية المالك
      // المرتبطة بهذه القاعدة. غير ذلك ⇒ لا تُطبَّق ولا يُتقدّم المؤشّر فوقها
      // (تُعاد المحاولة بعد ربط الملكية) — فلا تتسرّب بيانات مالك إلى حساب آخر.
      if (OwnerAccess.isOwnerEntity(op.entity)) {
        final bound = await OwnerAccess.boundOwner(txn);
        if (!OwnerAccess.allowsSyncApply(boundUserId: bound, sessionUserId: userId)) {
          unapplied.add(op.hlc);
          skipped++;
          continue;
        }
      }

      final keyColumn = entityKeys[op.entity];
      if (keyColumn == null) {
        // كيان لا تعرفه هذه النسخة: لا يُطبَّق ولا يُحفظ ⇒ يُحجب عن المؤشّر.
        unapplied.add(op.hlc);
        skipped++;
        continue;
      }

      // 3) `meta`: مفتاح واحد فقط يُزامن — كي لا يغيّر جهازٌ إعدادات جهاز آخر.
      if (op.entity == 'meta' && !syncableMetaKeys.contains(op.entityKey)) {
        await log.markReceived(txn, op);
        await _history(txn, op, change: 'ignored_local_meta');
        skipped++;
        continue;
      }

      // 4) مرآة المحل مشتقة — لا تُطبَّق من السحابة.
      if (op.entity == 'transfers' &&
          op.payload != null &&
          op.payload!['kind'] == 'shop_to_home') {
        await log.markReceived(txn, op);
        await _history(txn, op, change: 'ignored_derived');
        skipped++;
        continue;
      }

      // 2) تغيير محلي أحدث ⇒ لا نطمسه، نُركن الواردة للمراجعة.
      if (await _hasNewerLocal(txn, op)) {
        await _parkConflict(txn, op);
        conflicts++;
        continue;
      }

      final existing = await txn.query(
        op.entity,
        where: '$keyColumn = ?',
        whereArgs: <Object?>[op.entityKey],
        limit: 1,
      );
      final before = existing.isEmpty ? null : existing.first;

      if (op.type == OpType.delete) {
        if (existing.isEmpty) {
          // محذوف أصلاً — نثبّت الحذف (tombstone) بلا أثر مالي.
          await log.markReceived(txn, op);
          skipped++;
          continue;
        }
      } else {
        final payload = op.payload;
        if (payload == null) {
          unapplied.add(op.hlc);
          skipped++;
          continue;
        }
        // حرس الرصيد الافتتاحي: الواجهة تمنع السالب، فلا يُقبل السالب من الشبكة
        // (كان يمكن لعملية واردة أن تكتب رصيداً مثل -1.00 بلا أي تحقق).
        if (op.entity == 'openings') {
          final amount = (payload['amount'] as num?)?.toDouble();
          if (amount != null && amount < 0) {
            await _parkConflict(
              txn,
              op,
              reason: 'رصيد افتتاحي سالب مرفوض: ${amount.toStringAsFixed(2)}',
            );
            conflicts++;
            continue;
          }
        }
        final data = Map<String, Object?>.from(payload)..remove('id');
        data[keyColumn] = op.entityKey;
        // صف واحد لا يطابق المخطط (مثلاً عمود إلزامي غائب في حمولة قديمة)
        // يجب ألا يُسقط الجولة كلها: يُركن للمراجعة وتبقى بقية العمليات.
        try {
          if (existing.isEmpty) {
            await txn.insert(op.entity, data,
                conflictAlgorithm: ConflictAlgorithm.replace);
          } else {
            await txn.update(
              op.entity,
              data,
              where: '$keyColumn = ?',
              whereArgs: <Object?>[op.entityKey],
            );
          }
        } catch (e) {
          await _parkConflict(
            txn,
            op,
            reason: 'تعذّر تطبيق التغيير الوارد: $e',
          );
          conflicts++;
          continue;
        }
      }

      if (op.type == OpType.delete) {
        try {
          await txn.delete(
            op.entity,
            where: '$keyColumn = ?',
            whereArgs: <Object?>[op.entityKey],
          );
        } catch (e) {
          await _parkConflict(
            txn,
            op,
            reason: 'تعذّر تطبيق الحذف الوارد: $e',
          );
          conflicts++;
          continue;
        }
      }

      await log.markReceived(txn, op);
      await _history(txn, op, change: 'remote_${op.type.name}', before: before);
      applied++;
    }

    return ApplyOutcome(
      applied: applied,
      skipped: skipped,
      conflicts: conflicts,
      maxHlc: maxHlc,
      unappliedHlcs: unapplied,
    );
  }

  /// هل يوجد محلياً تغيير غير مرفوع على نفس الصف بـHLC أكبر؟
  Future<bool> _hasNewerLocal(DatabaseExecutor txn, OpRecord incoming) async {
    final rows = await txn.query(
      '_ops',
      columns: const <String>['hlc'],
      where:
          "entity = ? AND entity_key = ? AND device_id <> ? AND state IN ('pending', 'failed')",
      whereArgs: <Object?>[incoming.entity, incoming.entityKey, incoming.deviceId],
    );
    for (final row in rows) {
      final local = row['hlc'] as String?;
      if (local != null && local.compareTo(incoming.hlc) > 0) {
        return true;
      }
    }
    return false;
  }

  Future<void> _parkConflict(
    DatabaseExecutor txn,
    OpRecord op, {
    String reason = 'تغيير محلي أحدث على نفس الصف — يحتاج مراجعة',
  }) async {
    await txn.insert(
      '_ops',
      <String, Object?>{
        ...op.toRow(state: OpState.conflict),
        'last_error': reason,
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    await _history(txn, op, change: 'conflict_parked');
  }

  Future<void> _history(
    DatabaseExecutor txn,
    OpRecord op, {
    required String change,
    Map<String, Object?>? before,
  }) async {
    await txn.insert('_history', <String, Object?>{
      'op_id': op.opId,
      'entity': op.entity,
      'entity_key': op.entityKey,
      'change': change,
      'before_json': before == null ? null : jsonEncode(_plain(before)),
      'after_json': op.payload == null ? null : jsonEncode(_plain(op.payload!)),
      'hlc': op.hlc,
      'device_id': op.deviceId,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  static Map<String, Object?> _plain(Map<String, Object?> row) {
    final out = <String, Object?>{};
    row.forEach((k, v) {
      out[k] = (v == null || v is num || v is String || v is bool) ? v : v.toString();
    });
    return out;
  }
}

/// نقل في الذاكرة — للمحاكاة والاختبارات فقط (خادم وهمي بسلوك حقيقي).
class InMemorySyncTransport implements SyncTransport {
  final Map<String, List<Map<String, Object?>>> _store = <String, List<Map<String, Object?>>>{};
  bool online = true;
  int pushCalls = 0;
  int pullCalls = 0;

  @override
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  }) async {
    pushCalls++;
    if (!online) throw StateError('offline');
    final bucket = _store.putIfAbsent(userId, () => <Map<String, Object?>>[]);
    final known = bucket.map((o) => o['op_id'] as String).toSet();
    final accepted = <String>{};
    for (final op in ops) {
      final id = op['op_id'] as String;
      if (!known.contains(id)) {
        bucket.add(Map<String, Object?>.from(op));
        known.add(id);
      }
      accepted.add(id);
    }
    return accepted;
  }

  @override
  Future<PullResult> pull({
    required String userId,
    String? sinceHlc,
  }) async {
    pullCalls++;
    if (!online) throw StateError('offline');
    final bucket = _store[userId] ?? const <Map<String, Object?>>[];
    if (sinceHlc == null) return PullResult(rows: bucket);
    return PullResult(
      rows: bucket
          .where((o) => (o['hlc'] as String).compareTo(sinceHlc) > 0)
          .toList(growable: false),
    );
  }

  /// يزرع عملية كأنها جاءت من جهاز آخر.
  void seed(String userId, Map<String, Object?> op) {
    _store.putIfAbsent(userId, () => <Map<String, Object?>>[]).add(op);
  }

  int countFor(String userId) => (_store[userId] ?? const []).length;
}
