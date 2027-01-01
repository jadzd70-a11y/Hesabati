import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/demo_session.dart';
import 'package:hesabati/data/goods_repository.dart';
import 'package:hesabati/data/owner_access.dart';
import 'package:hesabati/data/reports_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:hesabati/ui/main_shell.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R71 — انحدارات الصفحات/الإعدادات التي أُصلحت:
///  * بطاقة التقارير تذهب للتبويب الصحيح في وضعي المالك والعادي.
///  * بيانات التجربة لا تستعمل الأحد، و`workingDayBack` يعيد تواريخ فريدة.
///  * كل كيانات المالك المعروفة للمزامنة محمية من التطبيق على جهاز آخر.
///  * JSON يصدّر/يستعيد جداول المالك والإعدادات المحلية الناقصة سابقاً.
///  * يوم بلا سجل وبلا حركة لا يعرض خسارة وهمية.
class _MemoryTransport implements SyncTransport {
  @override
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  }) async =>
      ops.map((e) => e['op_id']! as String).toSet();

  @override
  Future<PullResult> pull({required String userId, String? sinceHlc}) async =>
      const PullResult(rows: <Map<String, Object?>>[]);
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  group('R71 — بطاقة التقارير', () {
    test('الوجهة 3 للمستخدم العادي و5 للمالك', () {
      expect(MainShell.reportsTabIndex(ownerMode: false), 3);
      expect(MainShell.reportsTabIndex(ownerMode: true), 5);
    });
  });

  group('R71 — تواريخ وضع التجربة', () {
    test('الأحد لا يُستعمل، والتواريخ الأربعة فريدة', () {
      final sunday = DateTime(2026, 12, 27);
      expect(sunday.weekday, DateTime.sunday);
      final dates = <DateTime>[
        for (final offset in <int>[0, 2, 5, 8])
          DemoSession.workingDayBack(sunday, offset),
      ];
      for (final d in dates) {
        expect(d.weekday, isNot(DateTime.sunday), reason: '$d');
      }
      expect(dates.map((d) => d.toIso8601String()).toSet(), hasLength(4));
    });

    test('اليوم العادي يبقى كما هو عند الإزاحة صفر', () {
      final friday = DateTime(2026, 12, 18);
      expect(DemoSession.workingDayBack(friday, 0), DateTime(2026, 12, 18));
      expect(DemoSession.workingDayBack(friday, 1), DateTime(2026, 12, 17));
    });
  });

  group('R71 — حماية كيانات المالك', () {
    test('كل مفاتيح المالك في محرك المزامنة محمية', () {
      expect(
        OwnerAccess.ownerEntities.containsAll(<String>{
          'plate_jobs',
          'plate_payments',
          'goods_items',
          'goods_images',
          'goods_stock_moves',
          'goods_categories',
          'plate_logos',
          'plate_materials',
          'plate_brands',
        }),
        isTrue,
      );
    });

    test('تصنيف مالك لا يُطبَّق على جهاز آخر قبل ربط الهوية', () async {
      final dir = await Directory.systemTemp.createTemp('hesabati_r71_owner_');
      final a = DatabaseService(p.join(dir.path, 'a.db'));
      final b = DatabaseService(p.join(dir.path, 'b.db'));
      const ownerUid = 'df401832-98cc-4bdd-a065-a106aed94645';
      const otherUid = '11111111-1111-1111-1111-111111111111';
      try {
        await a.database;
        await b.database;
        final goods = GoodsRepository(
          a,
          ownerUid: ownerUid,
          recorder: OpRecorder(deviceId: 'r71-a'),
        );
        await goods.createCategory('تصنيف محمي');

        final pending = await const OpLog().pending(await a.database);
        final categoryOps = pending
            .where((op) => op.entity == 'goods_categories')
            .map((op) => OpRecord.fromJson(Map<String, Object?>.from(op.toJson())))
            .toList(growable: false);
        expect(categoryOps, isNotEmpty);

        final engineB = SyncEngine(service: b, transport: _MemoryTransport());
        final blocked = await engineB.applyIncoming(
          await b.database,
          categoryOps,
          userId: otherUid,
        );
        expect(blocked.applied, 0);
        expect(await (await b.database).query('goods_categories'), isEmpty);

        await OwnerAccess.bind(await b.database, ownerUid);
        final applied = await engineB.applyIncoming(
          await b.database,
          categoryOps,
          userId: ownerUid,
        );
        expect(applied.applied, greaterThan(0));
        final rows = await (await b.database).query('goods_categories');
        expect(rows, hasLength(1));
        expect(rows.first['name'], 'تصنيف محمي');
      } finally {
        await a.close();
        await b.close();
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    });
  });

  group('R71 — النسخ الاحتياطي JSON', () {
    late Directory dir;
    late DatabaseService service;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hesabati_r71_backup_');
      service = DatabaseService(p.join(dir.path, 'source.db'));
      await service.database;
    });

    tearDown(() async {
      await service.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('نسخة قديمة بلا الجداول الجديدة لا تمحو بيانات المالك الحالية', () async {
      final target = DatabaseService(p.join(dir.path, 'legacy-target.db'));
      try {
        final tdb = await target.database;
        await tdb.insert('goods_categories', <String, Object?>{
          'uuid': 'cat-keep',
          'owner_uid': 'df401832-98cc-4bdd-a065-a106aed94645',
          'parent_uuid': '',
          'name': 'تصنيف موجود',
          'sort_order': 0,
          'created_at': '2026-12-18T10:00:00.000Z',
        });
        final legacy = <String, Object?>{
          'app': 'hesabati',
          'version': 1,
          'tables': <String, Object?>{
            for (final table in DatabaseService.ledgerTables)
              table: <Object?>[],
          },
        };
        final legacyPath = p.join(dir.path, 'legacy.json');
        await File(legacyPath).writeAsString(jsonEncode(legacy));

        final result = await BackupRepository(target).restoreFromFile(
          legacyPath,
          safetyDir: p.join(dir.path, 'legacy-safety'),
        );
        expect(result.source, 'json');
        expect(result.tableCounts['goods_categories'], 1);
        final rows = await tdb.query('goods_categories');
        expect(rows, hasLength(1));
        expect(rows.first['name'], 'تصنيف موجود');
      } finally {
        await target.close();
      }
    });

    test('كل جداول البيانات (26) موجودة وتُستعاد بالقيم', () async {
      expect(DatabaseService.backupTables, hasLength(26));
      final db = await service.database;
      const owner = 'df401832-98cc-4bdd-a065-a106aed94645';
      const stamp = '2026-12-18T10:00:00.000Z';

      await db.insert('goods_categories', <String, Object?>{
        'uuid': 'cat-1',
        'owner_uid': owner,
        'parent_uuid': null,
        'name': 'تصنيف محمي',
        'sort_order': 0,
        'created_at': stamp,
      });
      await db.insert('plate_materials', <String, Object?>{
        'uuid': 'mat-1',
        'owner_uid': owner,
        'job_uuid': 'job-1',
        'goods_uuid': 'good-1',
        'name': 'مادة',
        'qty': 2.0,
        'unit_cost': 12.5,
        'role': 'plate',
        'created_at': stamp,
      });
      await db.insert('plate_logos', <String, Object?>{
        'uuid': 'logo-1',
        'owner_uid': owner,
        'name': 'شعار',
        'data_b64': 'AA==',
        'mime': 'image/png',
        'is_default_car': 0,
        'is_default_moto': 0,
        'created_at': stamp,
      });
      await db.insert('plate_brands', <String, Object?>{
        'uuid': 'brand-1',
        'owner_uid': owner,
        'name': 'ماركة',
        'vehicle': 'car',
        'created_at': stamp,
      });
      await db.insert('cage_types', <String, Object?>{
        'uuid': 'cage-1',
        'owner_uid': owner,
        'key': 'custom_cage',
        'name': 'كاج',
        'active': 1,
        'sort_order': 0,
        'created_at': stamp,
      });
      await db.insert('goods_suppliers', <String, Object?>{
        'uuid': 'sup-1',
        'owner_uid': owner,
        'name': 'مورد',
        'phone': '',
        'note': '',
        'created_at': stamp,
      });
      await db.insert('plate_types', <String, Object?>{
        'uuid': 'ptype-1',
        'owner_uid': owner,
        'key': 'custom_plate',
        'name': 'نوع لوحة',
        'sort_order': 0,
        'created_at': stamp,
      });
      await db.insert('shop_stop_days', <String, Object?>{
        'date': '2026-12-25',
        'reason': 'عطلة',
        'note': null,
        'created_at': stamp,
      });
      await db.insert('shop_date_settings', <String, Object?>{
        'id': 1,
        'offset_days': 1,
        'updated_at': stamp,
      });
      await db.insert('lacis_pending_days', <String, Object?>{
        'date': '2026-12-24',
        'note': 'تأجيل',
        'created_at': stamp,
      });

      final exportPath = p.join(dir.path, 'r71.json');
      await BackupRepository(service).exportJsonTo(exportPath);
      final decoded = await File(exportPath).readAsString();
      for (final table in DatabaseService.backupTables) {
        expect(decoded.contains('"$table"'), isTrue, reason: table);
      }

      final target = DatabaseService(p.join(dir.path, 'target.db'));
      try {
        await target.database;
        final result = await BackupRepository(target).restoreFromFile(
          exportPath,
          safetyDir: p.join(dir.path, 'safety'),
        );
        expect(result.source, 'json');
        for (final table in <String>[
          'goods_categories',
          'plate_materials',
          'plate_logos',
          'plate_brands',
          'cage_types',
          'goods_suppliers',
          'plate_types',
          'shop_stop_days',
          'shop_date_settings',
          'lacis_pending_days',
        ]) {
          expect(result.tableCounts[table], 1, reason: table);
        }
        final restored = await (await target.database).query(
          'goods_categories',
          where: 'uuid = ?',
          whereArgs: <Object?>['cat-1'],
        );
        expect(restored, hasLength(1));
        expect(restored.first['name'], 'تصنيف محمي');
      } finally {
        await target.close();
      }
    });
  });

  group('R71 — تقرير يوم بلا حركة', () {
    late Directory dir;
    late DatabaseService service;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('hesabati_r71_empty_');
      service = DatabaseService(p.join(dir.path, 'shop.db'));
      await service.database;
    });

    tearDown(() async {
      await service.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('لا يظهر صافي سالب ليوم بلا سجل ولا حركة', () async {
      final shop = ShopRepository(service);
      await shop.saveDay(
        date: '2026-12-18',
        lacisToday: 500,
        worker: 0,
        dailyProfit: 0,
      );
      final view = await shop.getDay('2026-12-19');
      expect(view.exists, isFalse);
      expect(view.net, 0);
      final report = await ReportsRepository(service)
          .shopReport('2026-12-19', '2026-12-19');
      expect(report.netTotal, 0);
    });
  });
}
