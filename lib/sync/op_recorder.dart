/// تسجيل العمليات محلياً داخل نفس معاملة التغيير المالي.
///
/// قاعدة صارمة: هذا الملف **لا يعدّل أي مبلغ** ولا يغيّر أي صف مالي.
/// يكتب فقط في `_ops` (للمزامنة) و`_history` (لسجل المستخدم).
library;

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../core/hlc.dart';
import '../core/ids.dart';
import 'op_log.dart';

/// هوية الجهاز — تُنشأ مرة واحدة وتُحفظ في `_sync_state`.
class DeviceIdentity {
  const DeviceIdentity._();

  static Future<String> ensure(DatabaseExecutor db) async {
    final rows = await db.query(
      '_sync_state',
      columns: const <String>['value'],
      where: 'key = ?',
      whereArgs: <Object?>[OpLog.deviceIdKey],
      limit: 1,
    );
    final existing = rows.isEmpty ? null : rows.first['value'] as String?;
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final id = 'dev-${uuidV4()}';
    await db.insert(
      '_sync_state',
      <String, Object?>{
        'key': OpLog.deviceIdKey,
        'value': id,
        'updated_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return id;
  }
}

/// كاتب السجل. يُنشأ مرة لكل مستودع ويُستدعى داخل معاملة قائمة.
class OpRecorder {
  OpRecorder({HlcClock? clock, String? deviceId})
      : _clock = clock,
        _deviceId = deviceId;

  HlcClock? _clock;
  String? _deviceId;

  String? get deviceId => _deviceId;
  HlcClock? get clock => _clock;

  /// أنواع التحويلات المشتقة — تُستثنى من السجل لأنها لا تُزامن كعملية مستقلة
  /// (تُشتق من `shop_days.dailyProfit` على كل جهاز).
  static const Set<String> derivedTransferKinds = <String>{'shop_to_home'};

  /// يسجّل عملية ويعيدها (أو `null` إن كانت مشتقة/غير قابلة للتزامن).
  ///
  /// [before] لقطة الصف قبل التغيير، [after] بعده.
  Future<OpRecord?> record(
    DatabaseExecutor db, {
    required String entity,
    required String entityKey,
    required OpType type,
    Map<String, Object?>? before,
    Map<String, Object?>? after,
    String? group,
  }) async {
    if (entity == 'transfers') {
      final kind = (after ?? before)?['kind'] as String?;
      if (kind != null && derivedTransferKinds.contains(kind)) {
        return null;
      }
    }

    final device = await _ensureDevice(db);
    final clock = _clock!;
    final hlc = clock.next().encode();
    final opId = uuidV4();
    final now = DateTime.now().toIso8601String();

    final snapshot = after ?? before;
    final op = OpRecord(
      opId: opId,
      deviceId: device,
      hlc: hlc,
      entity: entity,
      entityKey: entityKey,
      type: type,
      opGroup: group,
      payload: snapshot == null ? null : _plain(snapshot),
      createdAt: now,
    );

    await db.insert('_ops', op.toRow(), conflictAlgorithm: ConflictAlgorithm.ignore);

    await db.insert('_history', <String, Object?>{
      'op_id': opId,
      'entity': entity,
      'entity_key': entityKey,
      'change': _changeName(type),
      'before_json': before == null ? null : jsonEncode(_plain(before)),
      'after_json': after == null ? null : jsonEncode(_plain(after)),
      'hlc': hlc,
      'device_id': device,
      'created_at': now,
    });

    return op;
  }

  static String _changeName(OpType type) {
    switch (type) {
      case OpType.insert:
        return 'created';
      case OpType.update:
        return 'updated';
      case OpType.delete:
        return 'deleted';
      case OpType.undelete:
        return 'undeleted';
    }
  }

  Future<String> _ensureDevice(DatabaseExecutor db) async {
    final cached = _deviceId;
    if (cached != null && _clock != null) {
      return cached;
    }
    final device = cached ?? await DeviceIdentity.ensure(db);
    _deviceId = device;
    _clock ??= HlcClock(deviceId: device);
    return device;
  }

  /// يحوّل الصف إلى قيم قابلة لـJSON (يحذف القيم غير المدعومة).
  static Map<String, Object?> _plain(Map<String, Object?> row) {
    final out = <String, Object?>{};
    row.forEach((key, value) {
      if (value == null || value is num || value is String || value is bool) {
        out[key] = value;
      } else {
        out[key] = value.toString();
      }
    });
    return out;
  }
}
