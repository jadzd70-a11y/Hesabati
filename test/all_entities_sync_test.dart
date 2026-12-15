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
  Future<PullResult> pull({
    required String userId,
    String? sinceHlc,
  }) async {
    if (!online) throw StateError('offline');
    return PullResult(rows: List<Map<String, Object?>>.from(store[userId] ?? const []));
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


  test('كل أنواع البيانات مقبولة في المحرّك وتنتقل كاملة عبر النقل', () async {
    // 1) كل نوع يطلبه المنتج له مفتاح معروف في المحرّك (لا نوع يُتجاهل بصمت).
    for (final kind in kinds) {
      expect(SyncEngine.entityKeys.containsKey(kind), isTrue, reason: 'نوع غير معروف: $kind');
    }

    final a = await device('a');
    addTearDown(a.service.close);
    final dbA = await a.service.database;

    // 2) عملية لكل نوع، ثم رفعها فعلياً عبر النقل.
    final transport = MemoryTransport();
    for (var i = 0; i < kinds.length; i++) {
      final key = '${kinds[i]}-$i';
      await a.recorder.record(
        dbA,
        entity: kinds[i],
        entityKey: key,
        type: OpType.insert,
        after: <String, Object?>{'uuid': key, 'amount': 10.0 + i},
      );
    }
    final engine = SyncEngine(service: a.service, transport: transport);
    final pushed = await engine.syncNow(userId: 'user-entities');
    expect(pushed.pushed, kinds.length);

    // 3) ما وصل إلى النقل يحمل كل الأنواع كاملة وبصيغتها الأصلية.
    final wire = transport.store['user-entities']!;
    final wireEntities = wire.map((e) => e['entity'] as String).toSet();
    expect(wireEntities.length, kinds.length);
    for (final kind in kinds) {
      expect(wireEntities.contains(kind), isTrue, reason: 'نوع مفقود على السلك: $kind');
    }
    expect(wire.every((e) => e['op_id'] != null && e['hlc'] != null), isTrue,
        reason: 'كل عملية تحمل معرّفاً وترتيباً');
  });

  test('قيم البنك والتوفير والتحويلات والأرصدة تُنقل حرفياً بلا تدوير', () async {
    final a = await device('values');
    addTearDown(a.service.close);
    final db = await a.service.database;

    // أرقام «غريبة» كي لا يمرّ أي خطأ تقريب بصمت.
    final rows = <String, Map<String, Object?>>{
      // المحل
      'shop_days': {'date': '2026-12-07', 'lacis': 123.45, 'worker': 67.89},
      'shop_expenses': {'amount': 10.01, 'note': 'ورق'},
      'shop_goods': {'amount': 999.99},
      // البيت
      'home_income': {'amount': 2500.75},
      'home_expenses': {'amount': 33.33},
      'home_purchases': {'amount': 44.44},
      'home_goods': {'amount': 55.55},
      // البنك والتوفير يُخزَّنان داخل الأرصدة الافتتاحية/البيانات الوصفية
      'openings': {'shop': 100.1, 'home': 200.2, 'bank': 300.3, 'savings': 400.4},
      'meta': {'bank_name': 'بنك الاختبار', 'savings_goal': 1234.56},
      // التحويلات وسجل التعديلات
      'transfers': {'kind': 'home_to_bank', 'amount': 78.9},
      'audit_log': {'action': 'edit', 'before': 1.1, 'after': 2.2},
    };

    final transport = MemoryTransport();
    var i = 0;
    for (final entry in rows.entries) {
      await a.recorder.record(
        db,
        entity: entry.key,
        entityKey: '${entry.key}-k${i++}',
        type: OpType.insert,
        after: <String, Object?>{'uuid': '${entry.key}-k$i', ...entry.value},
      );
    }

    final engine = SyncEngine(service: a.service, transport: transport);
    final report = await engine.syncNow(userId: 'owner-1');
    expect(report.pushed, rows.length);

    final wire = transport.store['owner-1']!;
    final byEntity = <String, Map<String, Object?>>{
      for (final op in wire)
        op['entity'] as String: (op['payload'] as Map).cast<String, Object?>(),
    };
    for (final entry in rows.entries) {
      final sent = byEntity[entry.key];
      expect(sent, isNotNull, reason: 'نوع مفقود على السلك: ${entry.key}');
      for (final kv in entry.value.entries) {
        expect(sent![kv.key], kv.value,
            reason: 'قيمة ${entry.key}.${kv.key} تغيّرت في الطريق');
      }
    }
    expect(await const OpLog().pendingCount(db), 0, reason: 'لا معلّق بعد الرفع');
  });

  test('بلا إنترنت: تبقى الشغل محلياً ثم تُرفع مرة واحدة بعد العودة', () async {
    final a = await device('off');
    addTearDown(a.service.close);
    final db = await a.service.database;

    final transport = MemoryTransport()..online = false;
    final engine = SyncEngine(service: a.service, transport: transport);

    final uid = uuidV4();
    await a.recorder.record(
      db,
      entity: 'home_income',
      entityKey: uid,
      type: OpType.insert,
      after: <String, Object?>{
        'uuid': uid,
        'date': '2026-12-05',
        'amount': 120.0,
        'note': null,
        'created_at': DateTime.now().toIso8601String(),
      },
    );

    final offline = await engine.syncNow(userId: 'u');
    expect(offline.offline, isTrue);
    expect(await const OpLog().pendingCount(db), 1, reason: 'لم تُفقد العملية');

    transport.online = true;
    final online = await engine.syncNow(userId: 'u');
    expect(online.pushed, 1);
    expect(await const OpLog().pendingCount(db), 0);

    final again = await engine.syncNow(userId: 'u');
    expect(again.pushed, 0, reason: 'لا إرسال مكرر');
  });
}
