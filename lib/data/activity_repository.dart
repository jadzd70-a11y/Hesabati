/// قراءة سجل التعديلات والتعارضات المعروضة للمستخدم (قراءة فقط).
///
/// لا يكتب شيئاً ولا يحذف شيئاً: كل ما يعرضه موجود أصلاً في `_history`
/// (سجل كل تغيير) و`_ops` (العمليات، بما فيها الموقوفة بحالة `conflict`).
library;

import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

import '../sync/op_log.dart';
import 'app_database.dart';

/// سطر واحد في سجل التعديلات.
class ActivityEntry {
  const ActivityEntry({
    required this.entity,
    required this.entityKey,
    required this.change,
    required this.at,
    this.before,
    this.after,
    this.deviceId,
  });

  final String entity;
  final String entityKey;
  final String change;
  final DateTime at;
  final String? before;
  final String? after;
  final String? deviceId;

  /// وصف عربي مختصر للحدث.
  String get label {
    final table = switch (entity) {
      'shop_days' => 'يوم المحل',
      'shop_expenses' => 'مصروف المحل',
      'shop_goods' => 'بضاعة المحل',
      'home_income' => 'دخل البيت',
      'home_expenses' => 'مصروف البيت',
      'home_purchases' => 'مشتريات البيت',
      'home_goods' => 'بضاعة البيت',
      'transfers' => 'تحويل',
      'openings' => 'رصيد افتتاحي',
      _ => entity,
    };
    final action = switch (change) {
      'insert' => 'إضافة',
      'update' => 'تعديل',
      'delete' => 'حذف',
      'conflict_parked' => 'تعارض موقوف',
      'ignored_derived' => 'تجاهُل (مشتق)',
      _ when change.startsWith('remote_') => 'وصول من جهاز آخر (${change.substring(7)})',
      _ => change,
    };
    return '$action — $table';
  }

  /// تعارض يحتاج تدخّلاً؟
  bool get needsAttention => change == 'conflict_parked';
}

/// عملية موقوفة بسبب تعارض (تُعرض للمستخدم كي لا تُفقد بصمت).
class ConflictEntry {
  const ConflictEntry({
    required this.opId,
    required this.entity,
    required this.entityKey,
    required this.opType,
    required this.hlc,
    required this.deviceId,
  });

  final String opId;
  final String entity;
  final String entityKey;
  final String opType;
  final String hlc;
  final String deviceId;

  String get label => 'تعديل متعارض على $entity ($entityKey)';
}

class ActivityRepository {
  const ActivityRepository();

  Future<List<ActivityEntry>> recent(
    DatabaseExecutor db, {
    int limit = 100,
  }) async {
    final rows = await db.rawQuery(
      'SELECT entity, entity_key, change, before_json, after_json, device_id, created_at '
      'FROM _history ORDER BY id DESC LIMIT ?',
      <Object?>[limit],
    );
    return rows.map((r) {
      return ActivityEntry(
        entity: r['entity'] as String? ?? '',
        entityKey: r['entity_key'] as String? ?? '',
        change: r['change'] as String? ?? '',
        before: r['before_json'] as String?,
        after: r['after_json'] as String?,
        deviceId: r['device_id'] as String?,
        at: DateTime.tryParse(r['created_at'] as String? ?? '')?.toLocal() ??
            DateTime.fromMillisecondsSinceEpoch(0),
      );
    }).toList(growable: false);
  }

  /// العمليات الموقوفة بحالة تعارض — لم تُطبَّق ولم تُحذف.
  Future<List<ConflictEntry>> conflicts(DatabaseExecutor db) async {
    final rows = await db.query(
      '_ops',
      columns: <String>['op_id', 'entity', 'entity_key', 'op_type', 'hlc', 'device_id'],
      where: 'state = ?',
      whereArgs: <Object?>[OpState.conflict.name],
      orderBy: 'hlc DESC',
    );
    return rows
        .map((r) => ConflictEntry(
              opId: r['op_id'] as String? ?? '',
              entity: r['entity'] as String? ?? '',
              entityKey: r['entity_key'] as String? ?? '',
              opType: r['op_type'] as String? ?? '',
              hlc: r['hlc'] as String? ?? '',
              deviceId: r['device_id'] as String? ?? '',
            ))
        .toList(growable: false);
  }

  /// عدد العمليات غير المرفوعة، وعدد التعارضات — لسطر الحالة.
  Future<({int pending, int conflicts})> summary(DatabaseExecutor db) async {
    final pending = await db.rawQuery(
      "SELECT COUNT(*) AS c FROM _ops WHERE state IN ('pending','failed')",
    );
    final conflict = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM _ops WHERE state = ?',
      <Object?>[OpState.conflict.name],
    );
    int read(List<Map<String, Object?>> rows) =>
        (rows.isEmpty ? 0 : (rows.first['c'] as int? ?? 0));
    return (pending: read(pending), conflicts: read(conflict));
  }
}
