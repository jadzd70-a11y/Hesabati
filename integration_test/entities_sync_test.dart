import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hesabati/core/ids.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/key_wrap.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/opaque_account_service.dart';
import 'package:hesabati/data/opaque_ffi_client.dart';
import 'package:hesabati/data/password_flow.dart';
import 'package:hesabati/data/remote_auth.dart';
import 'package:hesabati/sync/e2ee_payload.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import 'support/local_opaque_server.dart';

// تغطية جميع الكيانات المشاركة في المزامنة على جهاز حقيقي:
// المحل (أيام/مصاريف/سلع) · البيت (دخل/مصاريف/مشتريات/سلع) · التحويلات ·
// الأرصدة الافتتاحية · سجل التعديلات · الإعدادات — كلها مشفّرة قبل الرفع.
const String kUser = 'user-entities';
const String kPassword = 'Hesabati2027x';

DynamicLibrary _openLib() {
  for (final name in <String>['libopaque_poc.so', 'libopaque_poc.dylib', 'opaque_poc.dll']) {
    try {
      return DynamicLibrary.open(name);
    } catch (_) {}
  }
  throw StateError('native OPAQUE library missing');
}

class CloudTransport implements SyncTransport {
  CloudTransport(this.server);
  final LocalOpaqueServer server;

  Uri _u(String path) => Uri.parse('${server.projectUrl}/functions/v1/hesabati-opaque$path');
  static const Map<String, String> _h = {'content-type': 'application/json'};

  @override
  Future<Set<String>> push({required String userId, required List<Map<String, Object?>> ops}) async {
    final res = await http.post(_u('/sync/push'), headers: _h,
        body: jsonEncode({'user': userId, 'ops': ops}));
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    return (json['accepted'] as List).cast<String>().toSet();
  }

  @override
  Future<List<Map<String, Object?>>> pull({required String userId, String? sinceHlc}) async {
    final res = await http.post(_u('/sync/pull'), headers: _h,
        body: jsonEncode({'user': userId, 'since': sinceHlc}));
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    return (json['ops'] as List).map((e) => (e as Map).cast<String, Object?>()).toList();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late DynamicLibrary lib;
  late LocalOpaqueServer server;
  late Directory tmp;
  const log = OpLog();
  late Uint8List mk;
  late DatabaseService dbA;
  late DatabaseService dbB;
  late OpRecorder recA;
  late OpRecorder recB;
  late SyncEngine engineA;
  late SyncEngine engineB;

  Future<DatabaseService> open(String name) async {
    final s = DatabaseService(p.join(tmp.path, '$name.db'));
    await s.database;
    return s;
  }

  Future<void> put(String entity, Map<String, Object?> row, String key, {required OpRecorder rec, required DatabaseService s}) async {
    final db = await s.database;
    await db.insert(entity, row);
    await rec.record(db, entity: entity, entityKey: key, type: OpType.insert, after: row);
  }

  String now() => DateTime.now().toIso8601String();

  setUpAll(() async {
    lib = _openLib();
    server = await LocalOpaqueServer.start(lib);
    tmp = await Directory.systemTemp.createTemp('hesabati_entities_');
  });

  tearDownAll(() async {
    await server.stop();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  testWidgets('1) كل الكيانات تُكتب وتُشفَّر وتُرفع', (tester) async {
    final auth = OpaqueAccountService(
        remote: RemoteAuth(projectUrl: server.projectUrl), opaque: OpaqueFfiClient(library: lib));
    final created = await auth.createAccount(user: kUser, password: kPassword);
    final keys = created.keys;
    mk = PasswordFlow.open(keys: keys, password: kPassword, userId: kUser);

    final signed = await auth.signInWithExport(user: kUser, password: kPassword, keys: keys);
    await http.post(
      Uri.parse('${server.projectUrl}/functions/v1/hesabati-opaque/wrap/put'),
      headers: const {'content-type': 'application/json'},
      body: jsonEncode({'user': kUser,
        'wrap': MkWrap.wrapFromExport(masterKey: mk, exportKey: signed.exportKey, userId: kUser)}),
    );

    dbA = await open('a');
    recA = OpRecorder();
    engineA = SyncEngine(service: dbA, transport: CloudTransport(server), masterKey: mk);

    final day = <String, Object?>{
      'date': '2026-12-01', 'lacis': 100.0, 'worker': 20.0, 'daily_profit': 80.0,
      'created_at': now(), 'updated_at': now(),
    };
    await put('shop_days', day, '2026-12-01', rec: recA, s: dbA);

    final shopExp = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-01', 'amount': 15.0, 'note': 'أكياس', 'created_at': now()};
    await put('shop_expenses', shopExp, shopExp['uuid'] as String, rec: recA, s: dbA);

    final shopGoods = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-01', 'amount': 35.0, 'note': 'بضاعة', 'created_at': now()};
    await put('shop_goods', shopGoods, shopGoods['uuid'] as String, rec: recA, s: dbA);

    final income = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-01', 'amount': 250.0, 'note': 'دخل', 'created_at': now()};
    await put('home_income', income, income['uuid'] as String, rec: recA, s: dbA);

    final expense = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-01', 'amount': 40.0, 'note': 'كهرباء', 'created_at': now()};
    await put('home_expenses', expense, expense['uuid'] as String, rec: recA, s: dbA);

    final purchase = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-01', 'amount': 12.0, 'note': 'شراء', 'created_at': now()};
    await put('home_purchases', purchase, purchase['uuid'] as String, rec: recA, s: dbA);

    final homeGoods = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-01', 'amount': 8.0, 'note': 'سلعة', 'created_at': now()};
    await put('home_goods', homeGoods, homeGoods['uuid'] as String, rec: recA, s: dbA);

    final transfer = <String, Object?>{
      'uuid': uuidV4(), 'kind': 'home_to_bank', 'date': '2026-12-01', 'amount': 60.0,
      'note': 'إلى البنك', 'created_at': now()};
    await put('transfers', transfer, transfer['uuid'] as String, rec: recA, s: dbA);

    await put('openings', <String, Object?>{'box': 'home', 'amount': 1000.0}, 'home', rec: recA, s: dbA);

    final audit = <String, Object?>{
      'uuid': uuidV4(), 'entity': 'home_income', 'action': 'insert',
      'details': jsonEncode({'amount': 250.0}), 'created_at': now()};
    await put('audit_log', audit, audit['uuid'] as String, rec: recA, s: dbA);

    await put('meta', <String, Object?>{'key': 'shop_name', 'value': 'محل الحسابي'}, 'shop_name', rec: recA, s: dbA);

    final report = await engineA.syncNow(userId: kUser);
    expect(report.ok, isTrue);
    expect(report.pushed, 11, reason: '11 كياناً/سجلاً رُفع مشفّراً');

    final raw = jsonEncode(server.opsStore[kUser]);
    for (final secret in <String>['250', 'كهرباء', 'محل الحسابي', '1000', 'أكياس', 'بضاعة', 'إلى البنك']) {
      expect(raw.contains(secret), isFalse, reason: 'تسرّب "$secret" إلى الخادم');
    }
    expect(raw.contains('e2ee'), isTrue);
  });

  testWidgets('2) الجهاز الثاني يستعيد جميع الكيانات والتقارير', (tester) async {
    final auth = OpaqueAccountService(
        remote: RemoteAuth(projectUrl: server.projectUrl), opaque: OpaqueFfiClient(library: lib));
    final start = await auth.opaque.loginStart(kPassword);
    final began = await auth.remote.loginStart(user: kUser, ke1: start.ke1);
    final fin = await auth.opaque.loginFinish(state: start.state, password: kPassword, ke2: began!.ke2);
    expect(await auth.remote.loginFinish(flow: began.flow, ke3: fin.ke3), isTrue);

    final wrapRes = await http.post(
      Uri.parse('${server.projectUrl}/functions/v1/hesabati-opaque/wrap/get'),
      headers: const {'content-type': 'application/json'},
      body: jsonEncode({'user': kUser}),
    );
    final wrap = (jsonDecode(wrapRes.body) as Map<String, dynamic>)['wrap'] as String;
    final mkB = MkWrap.unwrapFromExport(blob: wrap, exportKey: fin.exportKey, userId: kUser);
    expect(mkB, equals(mk));

    dbB = await open('b');
    recB = OpRecorder();
    engineB = SyncEngine(service: dbB, transport: CloudTransport(server), masterKey: mkB);

    final pull = await engineB.syncNow(userId: kUser);
    expect(pull.applied, 11, reason: 'كل الكيانات وصلت');

    final db = await dbB.database;
    expect((await db.query('shop_days')).single['lacis'], 100.0);
    expect((await db.query('shop_expenses')).single['note'], 'أكياس');
    expect((await db.query('shop_goods')).single['amount'], 35.0);
    expect((await db.query('home_income')).single['amount'], 250.0);
    expect((await db.query('home_expenses')).single['amount'], 40.0);
    expect((await db.query('home_purchases')).single['amount'], 12.0);
    expect((await db.query('home_goods')).single['amount'], 8.0);
    expect((await db.query('transfers')).single['amount'], 60.0);
    expect((await db.query('openings')).single['amount'], 1000.0);
    expect((await db.query('audit_log')).single['action'], 'insert');
    expect((await db.query('meta')).single['value'], 'محل الحسابي');

    // التقارير/الأرصدة متطابقة بين الجهازين
    final rA = LedgerRepository(dbA);
    final rB = LedgerRepository(dbB);
    expect(await rB.homeBalance(), await rA.homeBalance());
    expect(await rB.bankBalance(), await rA.bankBalance());
    expect(await rB.savingsBalance(), await rA.savingsBalance());
    expect(await rB.pendingBalance(), await rA.pendingBalance());
  });

  testWidgets('3) تعارض على الجهاز: المحلي الأحدث لا يُطمس والوارد يُركن', (tester) async {
    final db = await dbB.database;
    final codec = E2eePayload(masterKey: mk);
    final before = (await db.query('home_income')).single;

    // تعديل محلي غير مرفوع
    await db.update('home_income', <String, Object?>{'amount': 999.0},
        where: 'uuid = ?', whereArgs: <Object?>[before['uuid']]);
    await recB.record(db,
        entity: 'home_income',
        entityKey: before['uuid'] as String,
        type: OpType.update,
        before: before,
        after: <String, Object?>{...before, 'amount': 999.0});

    // وارد بتوقيت أقدم من جهاز آخر — مشفّر كما يصل من الخادم
    final incomingRaw = codec.sealOp(<String, Object?>{
      'op_id': uuidV4(),
      'device_id': 'dev-other',
      'hlc': '0000000000001:000000',
      'entity': 'home_income',
      'entity_key': before['uuid'],
      'op_type': 'update',
      'payload': <String, Object?>{...before, 'amount': 5.0},
      'created_at': now(),
    }, userId: kUser);

    final opened = codec.openOp(incomingRaw, userId: kUser);
    final outcome = await engineB.applyIncoming(db, <OpRecord>[OpRecord.fromJson(opened)]);

    expect(outcome.conflicts, 1);
    expect((await db.query('home_income')).single['amount'], 999.0, reason: 'لا يُطمس المحلي');
    expect(await db.query('_ops', where: "state = 'conflict'"), isNotEmpty,
        reason: 'الوارد محفوظ للمراجعة');
  });

  testWidgets('4) حذف مشفّر (tombstone) يُطبَّق ويترك أثراً', (tester) async {
    final db = await dbB.database;
    final codec = E2eePayload(masterKey: mk);
    final row = (await db.query('home_purchases')).single;

    final sealed = codec.sealOp(<String, Object?>{
      'op_id': uuidV4(),
      'device_id': 'dev-other',
      'hlc': '9999999999998:000000',
      'entity': 'home_purchases',
      'entity_key': row['uuid'],
      'op_type': 'delete',
      'payload': row,
      'created_at': now(),
    }, userId: kUser);

    final outcome = await engineB.applyIncoming(db, <OpRecord>[OpRecord.fromJson(codec.openOp(sealed, userId: kUser))]);
    expect(outcome.applied, 1);
    expect(await db.query('home_purchases'), isEmpty, reason: 'السجل حُذف');
    expect(await db.query('_ops', where: "op_type = 'delete'"), isNotEmpty, reason: 'الأثر باقٍ');
  });
}
