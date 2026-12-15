import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/hlc.dart';
import 'package:hesabati/core/ids.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// P1: الساعة المنطقية تبدأ من أعلى HLC معروف لا من الصفر.
///
/// الخطر: بلا تهيئة، إعادة تشغيل التطبيق بعد رجوع ساعة الجهاز تُنتج HLC أدنى
/// من عمليات موجودة فعلاً، والسحب `hlc > since` حصري ⇒ العمليات الجديدة لا
/// تُرى على أي جهاز آخر أبداً.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const log = OpLog();
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('hesabati_hlc_seed_'));
  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<DatabaseService> openDevice(String name) async {
    final service = DatabaseService(p.join(dir.path, '$name.db'));
    await service.database;
    return service;
  }

  Future<OpRecord?> writeIncome(DatabaseService service, OpRecorder recorder, double amount) async {
    final db = await service.database;
    final uid = uuidV4();
    final row = <String, Object?>{
      'uuid': uid,
      'date': '2026-12-01',
      'amount': amount,
      'note': null,
      'created_at': DateTime.now().toIso8601String(),
    };
    await db.insert('home_income', row);
    return recorder.record(
      db,
      entity: 'home_income',
      entityKey: uid,
      type: OpType.insert,
      after: row,
    );
  }

  test('1) كاتب جديد على نفس القاعدة يُنتج HLC أكبر من كل ما سبق', () async {
    final service = await openDevice('dev');
    addTearDown(service.close);

    final first = await writeIncome(service, OpRecorder(), 10.0);
    // كاتب جديد تماماً = إعادة تشغيل التطبيق (ساعة ذاكرة جديدة).
    final second = await writeIncome(service, OpRecorder(), 20.0);

    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(second!.hlc.compareTo(first!.hlc), greaterThan(0),
        reason: 'لا تكرار ولا رجوع بعد إعادة التشغيل');
  });

  test('2) رجوع ساعة الجهاز: العملية الجديدة تتجاوز آخر HLC مخزَّن', () async {
    final service = await openDevice('clockback');
    addTearDown(service.close);

    final db = await service.database;
    // آخر عملية صدرت قبل ساعة من الآن (كأن ساعة الجهاز رجعت).
    final futureMs = DateTime.now().millisecondsSinceEpoch + 3600 * 1000;
    final futureHlc = Hlc(futureMs, 5, 'dev-clockback').encode();
    await db.insert('_ops', <String, Object?>{
      'op_id': uuidV4(),
      'device_id': 'dev-clockback',
      'hlc': futureHlc,
      'entity': 'home_income',
      'entity_key': uuidV4(),
      'op_type': 'insert',
      'payload': '{}',
      'state': 'uploaded',
      'created_at': DateTime.now().toIso8601String(),
    });

    final next = await writeIncome(service, OpRecorder(), 5.0);

    expect(next, isNotNull);
    expect(next!.hlc.compareTo(futureHlc), greaterThan(0),
        reason: 'الساعة تبدأ فوق آخر HLC ولو كانت ساعة الجهاز متأخرة');
  });

  test('3) قاعدة بلا عمليات: التهيئة من آخر HLC مسحوب من الخادم', () async {
    final service = await openDevice('pulled');
    addTearDown(service.close);

    final db = await service.database;
    final pulledMs = DateTime.now().millisecondsSinceEpoch + 7200 * 1000;
    final pulledHlc = Hlc(pulledMs, 9, 'dev-other').encode();
    await log.putState(db, OpLog.lastPulledKey, pulledHlc);

    final next = await writeIncome(service, OpRecorder(), 1.0);

    expect(next, isNotNull);
    expect(next!.hlc.compareTo(pulledHlc), greaterThan(0),
        reason: 'لا نُصدر ترتيباً أدنى من آخر ما سحبناه');
  });

  test('4) ساعة مهيَّأة لا ترجع للخلف عند رجوع ساعة الحائط', () {
    final now = DateTime.now();
    final future = Hlc(now.millisecondsSinceEpoch + 60000, 0, 'dev-a');
    final clock = HlcClock(deviceId: 'dev-a', initial: future);

    final next = clock.next(wallClock: now.subtract(const Duration(hours: 3)));

    expect(next.compareTo(future), greaterThan(0));
    expect(clock.clockSuspect, isTrue, reason: 'الرجوع يُرصد ولا يُخفى');
  });

  test('5) قاعدة فارغة تماماً: أول عملية تبدأ من الزمن الفعلي', () async {
    final service = await openDevice('fresh');
    addTearDown(service.close);

    final before = DateTime.now().millisecondsSinceEpoch;
    final op = await writeIncome(service, OpRecorder(), 1.0);
    final after = DateTime.now().millisecondsSinceEpoch;

    expect(op, isNotNull);
    final physical = Hlc.decode(op!.hlc).physicalMs;
    expect(physical, greaterThanOrEqualTo(before));
    expect(physical, lessThanOrEqualTo(after));
  });
}
