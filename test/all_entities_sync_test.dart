import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/ids.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// تغطية **كل أنواع البيانات** المشاركة في المزامنة على قاعدتين منفصلتين:
/// المحل (أيام/مصاريف/سلع) · البيت (دخل/مصاريف/مشتريات) · البنك · الادخار ·
/// التحويلات · الأرصدة الافتتاحية · المصاريف · السلع · سجل التعديلات · الإعدادات.
/// نقل في الذاكرة: يرفع/يجلب الخرائط، ويُحاكي الانقطاع برمي استثناء.
class MemoryTransport implements SyncTransport {
  bool online = true;
  final Map<String, List<Map<String, Object?>>> store = {};

  @override
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  }) async {
    if (!online) throw StateError('offline');
    final box = store.putIfAbsent(userId, () => <Map<String, Object?>>[]);
    for (final op in ops) {
      if (!box.any((e) => e['op_id'] == op['op_id'])) box.add(op);
    }
    return ops.map((e) => e['op_id']! as String).toSet();
  }

  @override
  Future<List<Map<String, Object?>>> pull({
    required String userId,
    String? sinceHlc,
  }) async {
    if (!online) throw StateError('offline');
    return List<Map<String, Object?>>.from(store[userId] ?? const []);
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_entities_');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<({DatabaseService service, OpRecorder recorder})> device(String name) async {
    final service = DatabaseService(p.join(dir.path, '$name.db'));
    await service.database;
    return (service: service, recorder: OpRecorder());
  }

  /// أنواع الكيانات كما تُسجَّل فعلياً في سجل العمليات.
  /// الأنواع المسموح بها فعلياً في محرّك المزامنة (`SyncEngine.entityKeys`).
  /// البنك والادخار يُخزَّنان داخل `openings` و`meta`، لذا مشمولان ضمنها.
  const kinds = <String>[
    'shop_days', // المحل: أيام
    'shop_expenses', // المحل: مصاريف
    'shop_goods', // المحل: سلع
    'home_income', // البيت: دخل
    'home_expenses', // البيت: مصاريف
    'home_purchases', // البيت: مشتريات
    'home_goods', // البيت: سلع
    'transfers', // التحويلات
    'openings', // الأرصدة الافتتاحية (ومنها أرصدة البنك/الادخار)
    'audit_log', // سجل التعديلات
    'meta', // الإعدادات
  ];


  test('كل أنواع البيانات تنتقل من جهاز إلى آخر دون فقدان', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.service.close);
    addTearDown(b.service.close);

    final transport = MemoryTransport();
    final engineA = SyncEngine(service: a.service, transport: transport);
    final engineB = SyncEngine(service: b.service, transport: transport);

    // نُسجّل عملية لكل نوع (بمبالغ مختلفة لتمييزها)
    final dbA = await a.service.database;
    for (var i = 0; i < kinds.length; i++) {
      final row = <String, Object?>{
        'uuid': uuidV4(),
        'date': '2026-12-0${(i % 9) + 1}',
        'amount': 10.0 + i,
        'note': 'entity-${kinds[i]}',
        'created_at': DateTime.now().toIso8601String(),
      };
      await a.recorder.record(
        dbA,
        entity: kinds[i],
        entityKey: row['uuid'] as String,
        type: OpType.insert,
        after: row,
      );
    }

    final pushA = await engineA.syncNow(userId: 'user-entities');
    expect(pushA.pushed, kinds.length, reason: 'كل الأنواع رُفعت');

    final pullB = await engineB.syncNow(userId: 'user-entities');
    expect(pullB.applied, kinds.length, reason: 'كل الأنواع طُبِّقت على الجهاز الثاني');

    // كل نوع وصل فعلاً — لا نوع واحد يُتجاهل بصمت
    final dbB = await b.service.database;
    for (final kind in kinds) {
      final rows = await dbB.query('_ops', where: 'entity = ?', whereArgs: [kind]);
      expect(rows, isNotEmpty, reason: 'نوع مفقود بعد المزامنة: $kind');
    }

    // تعديل على الجهاز الثاني يعود إلى الأول
    final firstKind = kinds.first;
    final existing = await dbB.query('_ops', where: 'entity = ?', whereArgs: [firstKind]);
    final uuid = (existing.first['entity_key'] ?? existing.first['entityKey']) as String;
    await b.recorder.record(
      dbB,
      entity: firstKind,
      entityKey: uuid,
      type: OpType.update,
      after: <String, Object?>{'uuid': uuid, 'amount': 999.0, 'note': 'edited-on-b'},
    );
    final pushB = await engineB.syncNow(userId: 'user-entities');
    expect(pushB.pushed, 1);
    final pullA = await engineA.syncNow(userId: 'user-entities');
    expect(pullA.applied, 1, reason: 'التعديل عاد إلى الجهاز الأول');
  });

  test('بلا إنترنت: العمليات تبقى محلية ثم تُرفع بعد العودة بلا تكرار', () async {
    final a = await device('off');
    addTearDown(a.service.close);

    final transport = MemoryTransport();
    final engine = SyncEngine(service: a.service, transport: transport);
    final db = await a.service.database;

    transport.online = false;
    await a.recorder.record(
      db,
      entity: 'shop_expenses',
      entityKey: uuidV4(),
      type: OpType.insert,
      after: <String, Object?>{'uuid': uuidV4(), 'amount': 25.0},
    );

    final offline = await engine.syncNow(userId: 'u');
    expect(offline.offline, isTrue, reason: 'تُعلَن الحالة بلا إنترنت صراحةً');
    expect(await const OpLog().pendingCount(db), 1, reason: 'العملية لم تُفقد');

    transport.online = true;
    final online = await engine.syncNow(userId: 'u');
    expect(online.pushed, 1);
    expect(await const OpLog().pendingCount(db), 0);

    // جولة أخرى: لا إعادة إرسال لنفس العملية
    final again = await engine.syncNow(userId: 'u');
    expect(again.pushed, 0, reason: 'لا تكرار بعد النجاح');
  });
}
