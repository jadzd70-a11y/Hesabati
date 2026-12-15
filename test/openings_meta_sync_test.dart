import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// P5: الأرصدة الافتتاحية وتاريخ بداية التقارير + بوابة `meta` في المحرّك.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;
  late LedgerRepository ledger;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_openings_ops_');
    service = DatabaseService(p.join(dir.path, 'ledger.db'));
    await service.database;
    ledger = LedgerRepository(service);
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<List<Map<String, Object?>>> ops(String entity) async {
    final db = await service.database;
    return db.query('_ops', where: 'entity = ?', whereArgs: <Object?>[entity]);
  }

  test('حفظ كل الأرصدة يُسجَّل 4 صناديق + تاريخ البداية', () async {
    await ledger.saveOpeningBalances(
      shop: 100,
      home: 50,
      bank: 20,
      savings: 5,
      startDate: '2026-01-01',
    );

    final openings = await ops('openings');
    expect(openings, hasLength(4));
    expect(
      openings.map((o) => o['entity_key']).toSet(),
      <String>{'shop', 'home', 'bank', 'savings'},
    );
    final meta = await ops('meta');
    expect(meta, hasLength(1));
    expect(meta.single['entity_key'], 'opening_start_date');
    final payload =
        (jsonDecode(meta.single['payload'] as String) as Map).cast<String, Object?>();
    expect(payload['value'], '2026-01-01');
  });

  test('تعديل صندوق واحد وتعديل تاريخ البداية يُسجَّلان أيضاً', () async {
    await ledger.setOpening('shop', 300);
    await ledger.setOpeningStartDate('2026-02-01');

    final openings = await ops('openings');
    expect(openings, hasLength(1));
    expect(openings.single['entity_key'], 'shop');
    final meta = await ops('meta');
    expect(meta, hasLength(1),
        reason: 'تاريخ البداية يغيّر التقارير ⇒ يجب أن يُزامن');
  });

  test('المحرّك يرفض مفاتيح meta غير المسموحة ويقبل تاريخ البداية', () async {
    final db = await service.database;
    final engine = SyncEngine(
      service: service,
      transport: InMemorySyncTransport(),
    );

    final outcome = await engine.applyIncoming(db, <OpRecord>[
      const OpRecord(
        opId: 'op-lang',
        deviceId: 'dev-other',
        hlc: '0000000000001:0000',
        entity: 'meta',
        entityKey: 'lang',
        type: OpType.insert,
        payload: <String, Object?>{'key': 'lang', 'value': 'fr'},
        createdAt: '2026-12-01T00:00:00Z',
      ),
      const OpRecord(
        opId: 'op-start',
        deviceId: 'dev-other',
        hlc: '0000000000002:0000',
        entity: 'meta',
        entityKey: 'opening_start_date',
        type: OpType.insert,
        payload: <String, Object?>{
          'key': 'opening_start_date',
          'value': '2026-03-01',
        },
        createdAt: '2026-12-01T00:00:00Z',
      ),
    ]);

    expect(outcome.applied, 1);
    expect(outcome.skipped, 1);

    final rows = await db.query('meta');
    expect(rows, hasLength(1),
        reason: 'مفتاح محلي (lang) تسرّب من السحابة إلى هذا الجهاز');
    expect(rows.single['key'], 'opening_start_date');
    expect(rows.single['value'], '2026-03-01');
  });
}
