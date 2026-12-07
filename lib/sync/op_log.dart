/// سجل العمليات (op log) — مصدر الحقيقة للمزامنة.
///
/// كل تغيير مالي يُسجَّل هنا أولاً، ثم يُرفع للسحابة لاحقاً. هذا ما يجعل
/// العمل بلا إنترنت ممكناً: التطبيق يعمل محلياً، والسجل ينتظر الاتصال.
library;

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

/// نوع العملية.
enum OpType {
  insert,
  update,
  delete,
  undelete;

  static OpType parse(Object? raw) {
    for (final t in OpType.values) {
      if (t.name == raw) return t;
    }
    return OpType.insert;
  }
}

/// حالة العملية في دورة الرفع.
enum OpState {
  pending,
  uploaded,
  acked,
  failed,
  conflict;

  static OpState parse(Object? raw) {
    for (final s in OpState.values) {
      if (s.name == raw) return s;
    }
    return OpState.pending;
  }
}

/// عملية واحدة قابلة للنقل بين الأجهزة.
class OpRecord {
  final String opId;
  final String deviceId;

  /// ترميز HLC — قابل للمقارنة المعجمية والنصية.
  final String hlc;
  final String entity;
  final String entityKey;
  final OpType type;
  final String? opGroup;

  /// لقطة الصف الكاملة بعد العملية (أو قبله للحذف) — بلا تشفير محلياً.
  final Map<String, Object?>? payload;
  final int? baseVersion;
  final String createdAt;

  const OpRecord({
    required this.opId,
    required this.deviceId,
    required this.hlc,
    required this.entity,
    required this.entityKey,
    required this.type,
    this.opGroup,
    this.payload,
    this.baseVersion,
    required this.createdAt,
  });

  Map<String, Object?> toRow({OpState state = OpState.pending}) => <String, Object?>{
        'op_id': opId,
        'device_id': deviceId,
        'hlc': hlc,
        'entity': entity,
        'entity_key': entityKey,
        'op_type': type.name,
        'op_group': opGroup,
        'payload': payload == null ? null : jsonEncode(payload),
        'base_version': baseVersion,
        'state': state.name,
        'created_at': createdAt,
      };

  factory OpRecord.fromRow(Map<String, Object?> row) {
    final raw = row['payload'];
    Map<String, Object?>? payload;
    if (raw is String && raw.isNotEmpty) {
      payload = (jsonDecode(raw) as Map).cast<String, Object?>();
    }
    return OpRecord(
      opId: row['op_id'] as String,
      deviceId: row['device_id'] as String,
      hlc: row['hlc'] as String,
      entity: row['entity'] as String,
      entityKey: row['entity_key'] as String,
      type: OpType.parse(row['op_type']),
      opGroup: row['op_group'] as String?,
      payload: payload,
      baseVersion: (row['base_version'] as num?)?.toInt(),
      createdAt: row['created_at'] as String,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'op_id': opId,
        'device_id': deviceId,
        'hlc': hlc,
        'entity': entity,
        'entity_key': entityKey,
        'op_type': type.name,
        'op_group': opGroup,
        'payload': payload,
        'base_version': baseVersion,
        'created_at': createdAt,
      };

  factory OpRecord.fromJson(Map<String, Object?> json) => OpRecord(
        opId: json['op_id'] as String,
        deviceId: json['device_id'] as String,
        hlc: json['hlc'] as String,
        entity: json['entity'] as String,
        entityKey: json['entity_key'] as String,
        type: OpType.parse(json['op_type']),
        opGroup: json['op_group'] as String?,
        payload: (json['payload'] as Map?)?.cast<String, Object?>(),
        baseVersion: (json['base_version'] as num?)?.toInt(),
        createdAt: json['created_at'] as String,
      );
}

/// عمليات على جدول `_ops`.
class OpLog {
  const OpLog();

  static const String deviceIdKey = 'device_id';
  static const String lastPulledKey = 'last_pulled_hlc';
  static const String lastSyncKey = 'last_sync_at';

  /// إضافة عملية — **عديمة الأثر عند التكرار** (المفتاح `op_id`).
  /// ترجع `true` فقط إذا كانت جديدة فعلاً.
  Future<bool> append(DatabaseExecutor db, OpRecord op) async {
    final id = await db.insert(
      '_ops',
      op.toRow(),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    return id != 0;
  }

  Future<bool> isKnown(DatabaseExecutor db, String opId) async {
    final rows = await db.query(
      '_ops',
      columns: const <String>['op_id'],
      where: 'op_id = ?',
      whereArgs: <Object?>[opId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// العمليات التي لم تُرفع بعد، بأقدم ترتيب سببي.
  Future<List<OpRecord>> pending(DatabaseExecutor db, {int limit = 200}) async {
    final rows = await db.query(
      '_ops',
      where: "state IN ('pending', 'failed')",
      orderBy: 'hlc ASC',
      limit: limit,
    );
    return rows.map(OpRecord.fromRow).toList(growable: false);
  }

  Future<int> pendingCount(DatabaseExecutor db) async {
    final rows = await db.rawQuery(
      "SELECT COUNT(*) AS n FROM _ops WHERE state IN ('pending', 'failed')",
    );
    return (rows.first['n'] as num).toInt();
  }

  Future<void> markUploaded(DatabaseExecutor db, Iterable<String> opIds) async {
    final now = DateTime.now().toIso8601String();
    for (final id in opIds) {
      await db.rawUpdate(
        "UPDATE _ops SET state = 'uploaded', uploaded_at = ?, attempts = attempts + 1 WHERE op_id = ?",
        <Object?>[now, id],
      );
    }
  }

  Future<void> markAcked(DatabaseExecutor db, Iterable<String> opIds) async {
    final now = DateTime.now().toIso8601String();
    for (final id in opIds) {
      await db.rawUpdate(
        "UPDATE _ops SET state = 'acked', acked_at = ? WHERE op_id = ?",
        <Object?>[now, id],
      );
    }
  }

  Future<void> markFailed(DatabaseExecutor db, String opId, String error) async {
    await db.rawUpdate(
      "UPDATE _ops SET state = 'failed', attempts = attempts + 1, last_error = ? WHERE op_id = ?",
      <Object?>[error, opId],
    );
  }

  /// يعلّم العملية كمُستلمة (من جهاز آخر) بلا إعادة رفعها — يمنع الارتداد.
  Future<bool> markReceived(DatabaseExecutor db, OpRecord op) async {
    final id = await db.insert(
      '_ops',
      op.toRow(state: OpState.acked),
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    return id != 0;
  }

  // ---------- حالة المزامنة ----------

  Future<String?> getState(DatabaseExecutor db, String key) async {
    final rows = await db.query(
      '_sync_state',
      columns: const <String>['value'],
      where: 'key = ?',
      whereArgs: <Object?>[key],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }

  Future<void> putState(DatabaseExecutor db, String key, String? value) async {
    await db.insert(
      '_sync_state',
      <String, Object?>{
        'key': key,
        'value': value,
        'updated_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}
