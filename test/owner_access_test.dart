import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/goods_repository.dart';
import 'package:hesabati/data/owner_access.dart';
import 'package:hesabati/data/plates_repository.dart';
import 'package:hesabati/sync/e2ee_payload.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'dart:typed_data';

/// R53 — صلاحيات المالك: القرار من الخادم، والفرض محلياً في المستودعات
/// والمزامنة. لا وصول لأي مستودع بهوية فارغة/مختلفة، ولا تطبيق لعمليات
/// الصفحتين على جهاز مربوط بحساب آخر.
class _MemoryTransport implements SyncTransport {
  final Map<String, List<Map<String, Object?>>> store =
      <String, List<Map<String, Object?>>>{};
  bool online = true;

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
  Future<PullResult> pull({required String userId, String? sinceHlc}) async {
    if (!online) throw StateError('offline');
    return PullResult(rows: List<Map<String, Object?>>.from(store[userId] ?? const []));
  }
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const ownerUid = 'df401832-98cc-4bdd-a065-a106aed94645';
  const otherUid = '11111111-1111-1111-1111-111111111111';

  late Directory dir;
  late DatabaseService service;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_owner_access_');
    service = DatabaseService(p.join(dir.path, 'owner.db'));
    await service.database;
  });

  tearDown(() async {
    await service.close();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('قرار الصلاحية (نقي)', () {
    test('المالك المؤكَّد والمربوط والجلسة نفسها ⇒ مسموح', () {
      expect(
        OwnerAccess.authorized(
          serverVerifiedUserId: ownerUid,
          boundUserId: ownerUid,
          sessionUserId: ownerUid,
        ),
        isTrue,
      );
    });

    test('بلا تحقق خادم ⇒ ممنوع (حتى لو كان الربط المحلي قائماً)', () {
      expect(
        OwnerAccess.authorized(serverVerifiedUserId: null, boundUserId: ownerUid, sessionUserId: ownerUid),
        isFalse,
      );
    });

    test('جلسة مستخدم آخر ⇒ ممنوع', () {
      expect(
        OwnerAccess.authorized(
          serverVerifiedUserId: ownerUid,
          boundUserId: ownerUid,
          sessionUserId: otherUid,
        ),
        isFalse,
      );
    });

    test('مزامنة: لا تُطبَّق عمليات المالك بلا ربط أو بهوية مختلفة', () {
      expect(OwnerAccess.allowsSyncApply(boundUserId: null, sessionUserId: ownerUid), isFalse);
      expect(OwnerAccess.allowsSyncApply(boundUserId: ownerUid, sessionUserId: null), isFalse);
      expect(OwnerAccess.allowsSyncApply(boundUserId: ownerUid, sessionUserId: otherUid), isFalse);
      expect(OwnerAccess.allowsSyncApply(boundUserId: ownerUid, sessionUserId: ownerUid), isTrue);
    });
  });

  group('فرض المستودعات', () {
    test('هوية فارغة ⇒ كل عمليات الترقيم والسلع مرفوضة', () async {
      final plates = PlatesRepository(service, ownerUid: null);
      final goods = GoodsRepository(service, ownerUid: '');

      expect(() => plates.list(), throwsA(isA<OwnerDeniedException>()));
      expect(() => plates.stats(), throwsA(isA<OwnerDeniedException>()));
      expect(
        () => plates.createJob(const PlateJobDraft(
          date: '2026-12-23',
          customerName: 'أحمد',
          cin: 'AB123456',
          plateNo: '12345-A-6',
          quality: PlateQuality.germanLayer,
          total: 100,
          paid: 0,
        )),
        throwsA(isA<OwnerDeniedException>()),
      );
      expect(() => goods.list(), throwsA(isA<OwnerDeniedException>()));
      expect(() => goods.stats(), throwsA(isA<OwnerDeniedException>()));
      expect(
        () => goods.createItem(const GoodsDraft(
          name: 'زيت',
          category: 'مواد',
          purchasePrice: 10,
          salePrice: 15,
          qty: 5,
        )),
        throwsA(isA<OwnerDeniedException>()),
      );
    });

    test('بيانات مالك آخر لا تظهر لمالك مختلف على نفس الجهاز', () async {
      final platesOwner = PlatesRepository(service, ownerUid: ownerUid);
      await platesOwner.createJob(const PlateJobDraft(
        date: '2026-12-23',
        customerName: 'زبون',
        cin: 'X1',
        plateNo: '111-A-1',
        quality: PlateQuality.frenchLayer,
        total: 200,
        paid: 50,
      ));

      final platesOther = PlatesRepository(service, ownerUid: otherUid);
      expect(await platesOther.list(), isEmpty);
      expect((await platesOther.stats()).count, 0);
    });

    test('ربط الهوية يُخزَّن ويُقرأ ويُفكّ', () async {
      final db = await service.database;
      expect(await OwnerAccess.boundOwner(db), isNull);
      await OwnerAccess.bind(db, ownerUid);
      expect(await OwnerAccess.boundOwner(db), ownerUid);
      await OwnerAccess.clear(db);
      expect(await OwnerAccess.boundOwner(db), isNull);
    });
  });

  group('المزامنة', () {
    test('عمليات المالك تُرفض على جهاز غير مربوط بالمالك ثم تُطبَّق بعد الربط', () async {
      final db = await service.database;
      final recorder = OpRecorder(deviceId: 'dev-test');

      // المالك ينشئ عملية على جهازه
      final platesOwner = PlatesRepository(service, ownerUid: ownerUid, recorder: recorder);
      final jobId = await platesOwner.createJob(const PlateJobDraft(
        date: '2026-12-23',
        customerName: 'مريم',
        cin: 'K998877',
        plateNo: '4587-B-12',
        quality: PlateQuality.germanPaint,
        total: 900,
        paid: 400,
      ));
      final pending = await const OpLog().pending(db);
      expect(pending, isNotEmpty);
      final opsJson = pending.map((o) => o.toJson()).toList(growable: false);

      // جهاز ثانٍ: قاعدة جديدة بلا ربط مالك
      final dir2 = await Directory.systemTemp.createTemp('hesabati_owner_dev2_');
      final service2 = DatabaseService(p.join(dir2.path, 'device2.db'));
      final db2 = await service2.database;
      final engine2 = SyncEngine(service: service2, transport: _MemoryTransport());

      final blocked = await engine2.applyIncoming(
        db2,
        opsJson.map((o) => OpRecord.fromJson(Map<String, Object?>.from(o))).toList(),
        userId: otherUid,
      );
      expect(blocked.applied, 0);
      expect(blocked.unappliedHlcs, isNotEmpty, reason: 'لا تُتجاوز العمليات بل تُعاد لاحقاً');
      expect(await db2.query('plate_jobs'), isEmpty);

      // بعد ربط الهوية بالمالك (تحقق خادم ناجح)
      await OwnerAccess.bind(db2, ownerUid);
      final applied = await engine2.applyIncoming(
        db2,
        opsJson.map((o) => OpRecord.fromJson(Map<String, Object?>.from(o))).toList(),
        userId: ownerUid,
      );
      expect(applied.applied, greaterThan(0));
      final rows = await db2.query('plate_jobs', where: 'uuid = ?', whereArgs: <Object?>[jobId]);
      expect(rows, hasLength(1));
      expect(rows.first['customer_name'], 'مريم');
      expect(rows.first['owner_uid'], ownerUid);

      // ولا شيء من ذلك لمس الجداول المالية
      expect(await db2.query('shop_days'), isEmpty);
      expect(await db2.query('transfers'), isEmpty);

      await service2.close();
      if (dir2.existsSync()) dir2.deleteSync(recursive: true);
    });

    test('عمليات المالك تُشفَّر قبل الرفع وتُفتح بنفس الحساب فقط', () async {
      final db = await service.database;
      final key = Uint8List.fromList(List<int>.generate(32, (i) => (i * 7 + 3) % 256));
      final codec = E2eePayload(masterKey: key);
      final recorder = OpRecorder(deviceId: 'dev-seal');

      final goods = GoodsRepository(service, ownerUid: ownerUid, recorder: recorder);
      await goods.createItem(const GoodsDraft(
        name: 'قهوة',
        category: 'مواد غذائية',
        purchasePrice: 40,
        salePrice: 55,
        qty: 12,
      ), images: <GoodsImageInput>[GoodsImageInput(bytes: List<int>.filled(64, 9))]);

      final pending = await const OpLog().pending(db);
      expect(pending, isNotEmpty);
      final sealed = pending.map((o) => codec.sealOp(o.toJson(), userId: ownerUid)).toList();

      for (final op in sealed) {
        final payload = op['payload'] as Map;
        expect(payload['e2ee'], isA<String>(), reason: 'الصور والأسماء مشفّرة على الخادم');
        final opened = codec.openOp(Map<String, Object?>.from(op), userId: ownerUid);
        expect((opened['payload'] as Map), isNotEmpty);
      }
      final goodsOp = sealed.firstWhere((op) => (op['entity'] as String) == 'goods_items');
      final goodsOpened = codec.openOp(Map<String, Object?>.from(goodsOp), userId: ownerUid);
      expect((goodsOpened['payload'] as Map)['name'], 'قهوة');

      // حساب آخر لا يفتح الحمولة
      final otherKey = Uint8List.fromList(List<int>.generate(32, (i) => (i * 5 + 1) % 256));
      final other = E2eePayload(masterKey: otherKey);
      expect(() => other.openOp(Map<String, Object?>.from(sealed.first), userId: ownerUid),
          throwsA(anything));
    });
  });
}
