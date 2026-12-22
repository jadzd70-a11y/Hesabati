import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/ids.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// P1: مؤشّر السحب `last_pulled_hlc` لا يتجاوز عملية لم تُطبَّق ولم تُحفظ.
///
/// الخطر الذي يغطّيه هذا الملف: السحب يستخدم `hlc > since` **حصرياً**، فأي
/// تقديم للمؤشّر فوق عملية لم تُقرأ/لم تُطبَّق يجعلها غير قابلة للجلب مرة
/// أخرى ⇒ فقدان صامت دائم. الاختبارات هنا تُثبت: لا فقدان، ولا تكرار.
class ScriptedTransport implements SyncTransport {
  final Map<String, List<Map<String, Object?>>> store = {};

  /// HLCs تُحجب عن التطبيق (تحاكي عملية لا تُفتح بمفتاح الحساب).
  final Set<String> unreadable = <String>{};

  int pullCalls = 0;

  @override
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  }) async {
    final box = store.putIfAbsent(userId, () => <Map<String, Object?>>[]);
    final accepted = <String>{};
    for (final op in ops) {
      final id = op['op_id'] as String;
      if (!box.any((e) => e['op_id'] == id)) box.add(Map<String, Object?>.from(op));
      accepted.add(id);
    }
    return accepted;
  }

  @override
  Future<PullResult> pull({required String userId, String? sinceHlc}) async {
    pullCalls++;
    final all = store[userId] ?? const <Map<String, Object?>>[];
    final fresh = all
        .where((o) => sinceHlc == null || (o['hlc'] as String).compareTo(sinceHlc) > 0)
        .toList(growable: false);
    final blocked = fresh
        .where((o) => unreadable.contains(o['hlc']))
        .map((o) => o['hlc'] as String)
        .toList(growable: false);
    final visible = fresh.where((o) => !unreadable.contains(o['hlc'])).toList(growable: false);
    return PullResult(rows: visible, unreadableHlcs: blocked);
  }

  List<Map<String, Object?>> rowsFor(String userId) => store[userId] ?? const [];
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const log = OpLog();
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('hesabati_p1_'));
  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<DatabaseService> device(String name) async {
    final service = DatabaseService(p.join(dir.path, '$name.db'));
    await service.database;
    return service;
  }

  /// يضيف دخلاً على الجهاز ويعيد العملية كما ستصل من السحابة (بلا تشفير).
  Future<Map<String, Object?>> addIncome(
    DatabaseService service,
    OpRecorder recorder,
    double amount,
  ) async {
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
    await recorder.record(
      db,
      entity: 'home_income',
      entityKey: uid,
      type: OpType.insert,
      after: row,
    );
    return row;
  }

  /// يرفع كل المعلّق من جهاز إلى الخادم الوهمي ويعيد HLC كل عملية مرتّبة.
  Future<List<String>> upload(DatabaseService service, ScriptedTransport transport) async {
    final engine = SyncEngine(service: service, transport: transport);
    await engine.syncNow(userId: 'owner');
    final hlcs = transport.rowsFor('owner').map((o) => o['hlc'] as String).toList()..sort();
    return hlcs;
  }

  test('1) عملية محجوبة لا تُحرّك المؤشّر — وتُطبَّق بعد زوال السبب', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.close);
    addTearDown(b.close);

    final transport = ScriptedTransport();
    await addIncome(a, OpRecorder(), 10.0);
    await addIncome(a, OpRecorder(), 20.0);
    final hlcs = await upload(a, transport);
    expect(hlcs, hasLength(2), reason: 'عمليتان على الخادم الوهمي');

    // العملية الأحدث محجوبة الآن.
    transport.unreadable.add(hlcs[1]);

    final engineB = SyncEngine(service: b, transport: transport);
    final first = await engineB.syncNow(userId: 'owner');

    expect(first.ok, isTrue);
    expect(first.applied, 1, reason: 'القابلة للقراءة فقط');
    expect(first.unreadable, 1);
    // المحجوب يُحتسب في `unreadable` لا في `skipped` (لم يصل إلى المحرّك أصلاً).
    expect(first.skipped, 0);

    final dbB = await b.database;
    expect(await log.getState(dbB, OpLog.lastPulledKey), hlcs[0],
        reason: 'المؤشّر توقّف قبل المحجوب ولم يتجاوزه');

    // الحالة التشخيصية تُظهر المحجوب (لا فقدان صامت).
    expect(await log.getState(dbB, SyncEngine.unreadableKey), contains(hlcs[1]));

    // زال السبب: العملية تُجلب وتُطبَّق في الجولة التالية.
    transport.unreadable.clear();
    final second = await engineB.syncNow(userId: 'owner');

    expect(second.applied, 1);
    expect(second.unreadable, 0);
    expect(await log.getState(dbB, OpLog.lastPulledKey), hlcs[1]);
    expect(await LedgerRepository(b).homeBalance(), 30.0,
        reason: 'المبلغان معاً بلا نقص ولا مضاعفة');

    final rows = await dbB.query('home_income');
    expect(rows, hasLength(2), reason: 'لا صف مكرّر');
  });

  test('2) المحجوب الأقدم لا يُفقد: المؤشّر يبقى مكانه حتى يُقرأ', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.close);
    addTearDown(b.close);

    final transport = ScriptedTransport();
    await addIncome(a, OpRecorder(), 10.0);
    await addIncome(a, OpRecorder(), 20.0);
    final hlcs = await upload(a, transport);

    transport.unreadable.add(hlcs[0]); // الأقدم هو المحجوب

    final engineB = SyncEngine(service: b, transport: transport);
    final first = await engineB.syncNow(userId: 'owner');
    expect(first.applied, 1);
    expect(first.unreadable, 1);

    final dbB = await b.database;
    expect(await log.getState(dbB, OpLog.lastPulledKey), isNull,
        reason: 'لا شيء قبل المحجوب ⇒ المؤشّر لا يتقدّم إطلاقاً');

    transport.unreadable.clear();
    final second = await engineB.syncNow(userId: 'owner');
    expect(second.applied, 1);
    expect(await LedgerRepository(b).homeBalance(), 30.0);

    final third = await engineB.syncNow(userId: 'owner');
    expect(third.applied, 0, reason: 'إعادة المحاولة لا تُطبّق شيئاً جديداً');
    expect((await dbB.query('home_income')), hasLength(2), reason: 'بلا تكرار');
  });

  test('3) فشل فك التشفير في المحرّك لا يُسقط الجولة ولا يُفقد العمليات', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.close);
    addTearDown(b.close);

    final mkA = Uint8List.fromList(List<int>.generate(32, (i) => i + 3));
    final mkWrong = Uint8List.fromList(List<int>.generate(32, (i) => i + 99));
    final transport = ScriptedTransport();

    final engineA = SyncEngine(service: a, transport: transport, masterKey: mkA);
    await addIncome(a, OpRecorder(), 12.5);
    await addIncome(a, OpRecorder(), 7.5);
    await engineA.syncNow(userId: 'owner');

    // مفتاح خاطئ: كل شيء غير قابل للفك — ومع ذلك الجولة تنتهي بلا استثناء.
    final engineWrong = SyncEngine(service: b, transport: transport, masterKey: mkWrong);
    final failed = await engineWrong.syncNow(userId: 'owner');

    expect(failed.ok, isTrue, reason: 'لا تُسقِط الجولة كـ«بلا إنترنت»');
    expect(failed.applied, 0);
    expect(failed.skipped, 2);
    expect(failed.unreadable, 2);

    final dbB = await b.database;
    expect(await log.getState(dbB, OpLog.lastPulledKey), isNull,
        reason: 'المؤشّر لم يتقدّم فوق عمليات لم تُقرأ');

    // المفتاح الصحيح: كل شيء يُطبَّق في الجولة التالية.
    final engineRight = SyncEngine(service: b, transport: transport, masterKey: mkA);
    final recovered = await engineRight.syncNow(userId: 'owner');

    expect(recovered.applied, 2);
    expect(recovered.unreadable, 0);
    expect(await LedgerRepository(b).homeBalance(), 20.0);
    expect(await dbB.query('home_income'), hasLength(2));
  });

  test('4) كيان غير معروف يُحجب عن المؤشّر ولا يُتجاوز', () async {
    final b = await device('b');
    addTearDown(b.close);

    final transport = ScriptedTransport();
    final dbB = await b.database;

    // عمليتان: معروفة (أدنى) وغير معروفة (أعلى).
    final known = OpRecord(
      opId: uuidV4(),
      deviceId: 'dev-a',
      hlc: '1700000000000:000000:dev-a',
      entity: 'home_income',
      entityKey: uuidV4(),
      type: OpType.insert,
      payload: <String, Object?>{
        'uuid': 'x',
        'date': '2026-12-01',
        'amount': 5.0,
        'note': null,
        'created_at': '2026-12-01T00:00:00.000',
      },
      createdAt: '2026-12-01T00:00:00.000',
    ).toJson();
    final unknown = OpRecord(
      opId: uuidV4(),
      deviceId: 'dev-a',
      hlc: '1700000000001:000000:dev-a',
      entity: 'future_table',
      entityKey: 'k1',
      type: OpType.insert,
      payload: <String, Object?>{'uuid': 'k1', 'amount': 1.0},
      createdAt: '2026-12-01T00:00:00.000',
    ).toJson();
    transport.store['owner'] = <Map<String, Object?>>[known, unknown];

    final engine = SyncEngine(service: b, transport: transport);
    final report = await engine.syncNow(userId: 'owner');

    expect(report.applied, 1);
    expect(report.skipped, 1);
    expect(report.unreadable, 1);
    expect(await log.getState(dbB, OpLog.lastPulledKey), known['hlc'],
        reason: 'توقّف قبل الكيان غير المعروف بدل تجاوزه');

    // الجولة التالية لا تُعيد تطبيق المعروف (لا تكرار).
    final again = await engine.syncNow(userId: 'owner');
    expect(again.applied, 0);
    expect(await dbB.query('home_income'), hasLength(1));
  });

  test('5) مؤشّر السحب لا يرجع إلى الخلف أبداً', () {
    const h1 = '1700000000000:000000:dev-a';
    const h2 = '1700000000002:000000:dev-a';
    const h3 = '1700000000001:000000:dev-a';

    // بلا محجوب: المؤشّر = أعلى ما رأيناه.
    expect(SyncEngine.advanceCursor(seen: <String>[h1, h3], blocked: <String>[]), h3);

    // محجوب أعلى من الكل: نتقدّم إلى ما دونه.
    expect(
      SyncEngine.advanceCursor(seen: <String>[h1, h3], blocked: <String>[h3]),
      h1,
    );

    // محجوب أدنى من المؤشّر الحالي: لا نرجع للخلف.
    expect(
      SyncEngine.advanceCursor(current: h2, seen: <String>[h3], blocked: <String>[h1]),
      h2,
    );

    // لا شيء مرّ ولا محجوب: يبقى كما هو.
    expect(SyncEngine.advanceCursor(current: h2, seen: <String>[], blocked: <String>[]), h2);
  });

  test('6) الحالة التشخيصية للمحجوب تُكتب ثم تُنظّف بعد المعالجة', () async {
    final a = await device('a');
    final b = await device('b');
    addTearDown(a.close);
    addTearDown(b.close);

    final transport = ScriptedTransport();
    await addIncome(a, OpRecorder(), 3.0);
    final hlcs = await upload(a, transport);
    final dbB = await b.database;

    transport.unreadable.add(hlcs.single);
    final engineB = SyncEngine(service: b, transport: transport);
    await engineB.syncNow(userId: 'owner');

    final noted = await log.getState(dbB, SyncEngine.unreadableKey);
    expect(noted, isNotNull);
    expect(jsonDecode(noted!), contains(hlcs.single));

    transport.unreadable.clear();
    await engineB.syncNow(userId: 'owner');

    expect(await log.getState(dbB, SyncEngine.unreadableKey), '',
        reason: 'لا محجوب بعد المعالجة');
    expect(await LedgerRepository(b).homeBalance(), 3.0);
  });
}
