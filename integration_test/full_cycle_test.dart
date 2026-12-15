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
import 'package:hesabati/data/opaque_account_service.dart';
import 'package:hesabati/data/opaque_ffi_client.dart';
import 'package:hesabati/data/password_flow.dart';
import 'package:hesabati/data/remote_auth.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';
import 'package:hesabati/sync/sync_engine.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

import 'support/local_opaque_server.dart';

// اختبار عملي كامل على محاكي Android ببيئة معزولة تماماً:
// جهاز أول ← بيانات مالية ← مزامنة مشفّرة ← تثبيت ثانٍ ← استرجاع المفتاح والبيانات
// ← تعديل من الجهازين ← Offline ← عزل حسابين. لا Supabase ولا بيانات إنتاج.

const String kUser = 'user-e2e';
const String kUser2 = 'user-e2e-other';
const String kPassword = 'Hesabati2027x';
const String kPassword2 = 'Hesabati2027q';

DynamicLibrary _openLib() {
  for (final name in <String>['libopaque_poc.so', 'libopaque_poc.dylib', 'opaque_poc.dll']) {
    try {
      return DynamicLibrary.open(name);
    } catch (_) {}
  }
  throw StateError('native OPAQUE library missing');
}

/// نقل مزامنة حقيقي عبر HTTP إلى الخادم المعزول (الخادم يرى نصاً مشفّراً فقط).
class CloudSyncTransport implements SyncTransport {
  CloudSyncTransport(this.server);
  final LocalOpaqueServer server;
  bool online = true;

  Uri _u(String path) =>
      Uri.parse('${server.projectUrl}/functions/v1/hesabati-opaque$path');
  static const Map<String, String> _h = {'content-type': 'application/json'};

  @override
  Future<Set<String>> push({
    required String userId,
    required List<Map<String, Object?>> ops,
  }) async {
    if (!online) throw StateError('offline');
    final res = await http.post(_u('/sync/push'), headers: _h,
        body: jsonEncode({'user': userId, 'ops': ops}));
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    return (json['accepted'] as List).cast<String>().toSet();
  }

  @override
  Future<PullResult> pull({
    required String userId,
    String? sinceHlc,
  }) async {
    if (!online) throw StateError('offline');
    final res = await http.post(_u('/sync/pull'), headers: _h,
        body: jsonEncode({'user': userId, 'since': sinceHlc}));
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    return PullResult(
      rows: (json['ops'] as List).map((e) => (e as Map).cast<String, Object?>()).toList(),
    );
  }
}

class Device {
  Device(this.name, this.service, this.recorder, this.engine, this.transport);
  final String name;
  final DatabaseService service;
  final OpRecorder recorder;
  final SyncEngine engine;
  final CloudSyncTransport transport;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late DynamicLibrary lib;
  late LocalOpaqueServer server;
  late Directory tmp;
  const log = OpLog();

  late OpaqueAccountService authA;
  late Uint8List mkA;
  late WrappedKeySet keysA;
  late Device deviceA;
  late Device deviceB;
  late Uint8List mkB;

  setUpAll(() async {
    lib = _openLib();
    server = await LocalOpaqueServer.start(lib);
    tmp = await Directory.systemTemp.createTemp('hesabati_e2e_');
  });

  tearDownAll(() async {
    await server.stop();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<Device> openDevice(String name, Uint8List mk) async {
    final service = DatabaseService(p.join(tmp.path, '$name.db'));
    await service.database;
    final transport = CloudSyncTransport(server);
    return Device(name, service, OpRecorder(),
        SyncEngine(service: service, transport: transport, masterKey: mk), transport);
  }

  Future<void> addRow(
    Device d,
    String entity,
    Map<String, Object?> row, {
    required String key,
  }) async {
    final db = await d.service.database;
    await db.insert(entity, row);
    await d.recorder.record(db, entity: entity, entityKey: key, type: OpType.insert, after: row);
  }

  testWidgets('1) الجهاز الأول: حساب + بيانات مالية + مزامنة مشفّرة', (tester) async {
    final lib2 = lib;
    authA = OpaqueAccountService(
        remote: RemoteAuth(projectUrl: server.projectUrl), opaque: OpaqueFfiClient(library: lib2));

    final created = await authA.createAccount(user: kUser, password: kPassword);
    keysA = created.keys;
    mkA = PasswordFlow.open(keys: keysA, password: kPassword, userId: kUser);

    // غلاف MK للسحابة (من مصادقة OPAQUE نفسها)
    final signed = await authA.signInWithExport(user: kUser, password: kPassword, keys: keysA);
    final wrap = MkWrap.wrapFromExport(masterKey: mkA, exportKey: signed.exportKey, userId: kUser);
    final res = await http.post(
      Uri.parse('${server.projectUrl}/functions/v1/hesabati-opaque/wrap/put'),
      headers: const {'content-type': 'application/json'},
      body: jsonEncode({'user': kUser, 'wrap': wrap}),
    );
    expect(res.statusCode, 200);

    deviceA = await openDevice('device_a', mkA);

    final income = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-01', 'amount': 250.0, 'note': 'دخل المحل',
      'created_at': DateTime.now().toIso8601String(),
    };
    final expense = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-01', 'amount': 40.0, 'note': 'كهرباء',
      'created_at': DateTime.now().toIso8601String(),
    };
    final transfer = <String, Object?>{
      'uuid': uuidV4(), 'kind': 'home_to_bank', 'date': '2026-12-01', 'amount': 60.0,
      'note': 'تحويل للمنزل', 'created_at': DateTime.now().toIso8601String(),
    };
    await addRow(deviceA, 'home_income', income, key: income['uuid'] as String);
    await addRow(deviceA, 'home_expenses', expense, key: expense['uuid'] as String);
    await addRow(deviceA, 'transfers', transfer, key: transfer['uuid'] as String);

    final report = await deviceA.engine.syncNow(userId: kUser);
    expect(report.ok, isTrue);
    // ملاحظة مقصودة: `shop_to_home` مرآة مشتقة لا تُزامَن كمصدر مستقل،
    // لذلك نستخدم تحويلاً مالياً حقيقياً (`home_to_bank`).
    expect(report.pushed, 3);

    // ما وصل الخادم فعلاً: بلا أي مبلغ أو ملاحظة بنص واضح
    final raw = jsonEncode(server.opsStore[kUser]);
    for (final secret in <String>['250', '40.0', 'كهرباء', 'دخل المحل', 'تحويل للمنزل']) {
      expect(raw.contains(secret), isFalse, reason: 'تسرّب "$secret" إلى الخادم');
    }
    expect(raw.contains('e2ee'), isTrue);
  });

  testWidgets('2) الجهاز الثاني: تثبيت جديد يسترجع المفتاح والبيانات', (tester) async {
    final b = OpaqueAccountService(
        remote: RemoteAuth(projectUrl: server.projectUrl), opaque: OpaqueFfiClient(library: lib));

    // الدخول عبر OPAQUE
    final start = await b.opaque.loginStart(kPassword);
    final began = await b.remote.loginStart(user: kUser, ke1: start.ke1);
    expect(began, isNotNull);
    final fin = await b.opaque.loginFinish(state: start.state, password: kPassword, ke2: began!.ke2);
    expect(await b.remote.loginFinish(flow: began.flow, ke3: fin.ke3), isTrue);

    // استرجاع الغلاف من السحابة وفكّه بمفتاح مشتق من export_key
    final wrapRes = await http.post(
      Uri.parse('${server.projectUrl}/functions/v1/hesabati-opaque/wrap/get'),
      headers: const {'content-type': 'application/json'},
      body: jsonEncode({'user': kUser}),
    );
    expect(wrapRes.statusCode, 200);
    final wrap = (jsonDecode(wrapRes.body) as Map<String, dynamic>)['wrap'] as String;
    mkB = MkWrap.unwrapFromExport(blob: wrap, exportKey: fin.exportKey, userId: kUser);
    expect(mkB, equals(mkA), reason: 'نفس MK على التثبيت الجديد');

    deviceB = await openDevice('device_b', mkB);
    final pull = await deviceB.engine.syncNow(userId: kUser);
    expect(pull.ok, isTrue);
    expect(pull.applied, 3, reason: 'كل بيانات الجهاز الأول وصلت');

    final dbB = await deviceB.service.database;
    final incomes = await dbB.query('home_income');
    final expenses = await dbB.query('home_expenses');
    final transfers = await dbB.query('transfers');
    expect(incomes.single['amount'], 250.0);
    expect(expenses.single['amount'], 40.0);
    expect(transfers.single['amount'], 60.0);
    expect(incomes.single['note'], 'دخل المحل', reason: 'الملاحظات تُفكّ صحيحة');
  });

  testWidgets('3) تعديل من الجهازين يندمج بلا فقدان', (tester) async {
    final extra = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-02', 'amount': 100.0, 'note': 'بيع إضافي',
      'created_at': DateTime.now().toIso8601String(),
    };
    await addRow(deviceA, 'home_income', extra, key: extra['uuid'] as String);

    final fromB = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-02', 'amount': 10.0, 'note': 'شحن رصيد',
      'created_at': DateTime.now().toIso8601String(),
    };
    await addRow(deviceB, 'home_expenses', fromB, key: fromB['uuid'] as String);

    await deviceA.engine.syncNow(userId: kUser);
    await deviceB.engine.syncNow(userId: kUser);
    await deviceA.engine.syncNow(userId: kUser);
    await deviceB.engine.syncNow(userId: kUser);

    final dbA = await deviceA.service.database;
    final dbB = await deviceB.service.database;
    double sum(List<Map<String, Object?>> rows) =>
        rows.fold(0.0, (acc, r) => acc + (r['amount'] as num).toDouble());
    expect(sum(await dbA.query('home_income')), 350.0);
    expect(sum(await dbB.query('home_income')), 350.0);
    expect(sum(await dbA.query('home_expenses')), 50.0);
    expect(sum(await dbB.query('home_expenses')), 50.0);
  });

  testWidgets('4) بلا إنترنت: العمل محفوظ ولا يضيع، ويُرفع عند العودة', (tester) async {
    final dbB = await deviceB.service.database;
    final offlineRow = <String, Object?>{
      'uuid': uuidV4(), 'date': '2026-12-03', 'amount': 5.0, 'note': 'بلا شبكة',
      'created_at': DateTime.now().toIso8601String(),
    };
    await addRow(deviceB, 'home_expenses', offlineRow, key: offlineRow['uuid'] as String);

    deviceB.transport.online = false;
    final offline = await deviceB.engine.syncNow(userId: kUser);
    expect(offline.ok, isFalse);
    expect(offline.offline, isTrue);
    expect(await log.pendingCount(dbB), 1, reason: 'العملية باقية في الطابور');

    deviceB.transport.online = true;
    final online = await deviceB.engine.syncNow(userId: kUser);
    expect(online.ok, isTrue);
    expect(await log.pendingCount(dbB), 0);

    await deviceA.engine.syncNow(userId: kUser);
    final dbA = await deviceA.service.database;
    expect((await dbA.query('home_expenses', where: 'note = ?', whereArgs: ['بلا شبكة'])), hasLength(1));
  });

  testWidgets('6) حذف التطبيق وإعادة التثبيت: استرجاع الحساب والبيانات', (tester) async {
    // «حذف التطبيق» = اختفاء كل ملفات الجهاز المحلية (قاعدة البيانات هنا).
    await deviceB.service.close();
    final dbPath = p.join(tmp.path, 'device_b.db');
    for (final suffix in <String>['', '-journal', '-wal', '-shm']) {
      final f = File('$dbPath$suffix');
      if (f.existsSync()) f.deleteSync();
    }
    expect(File(dbPath).existsSync(), isFalse);

    // إعادة تثبيت: لا مفاتيح محلية ولا قاعدة — فقط كلمة المرور
    final c = OpaqueAccountService(
        remote: RemoteAuth(projectUrl: server.projectUrl), opaque: OpaqueFfiClient(library: lib));
    final start = await c.opaque.loginStart(kPassword);
    final began = await c.remote.loginStart(user: kUser, ke1: start.ke1);
    expect(began, isNotNull);
    final fin = await c.opaque.loginFinish(state: start.state, password: kPassword, ke2: began!.ke2);
    expect(await c.remote.loginFinish(flow: began.flow, ke3: fin.ke3), isTrue);

    final wrapRes = await http.post(
      Uri.parse('${server.projectUrl}/functions/v1/hesabati-opaque/wrap/get'),
      headers: const {'content-type': 'application/json'},
      body: jsonEncode({'user': kUser}),
    );
    final wrap = (jsonDecode(wrapRes.body) as Map<String, dynamic>)['wrap'] as String;
    final mkC = MkWrap.unwrapFromExport(blob: wrap, exportKey: fin.exportKey, userId: kUser);
    expect(mkC, equals(mkA), reason: 'MK استُرجعت بعد إعادة التثبيت');

    final fresh = await openDevice('device_after_reinstall', mkC);
    final pull = await fresh.engine.syncNow(userId: kUser);
    expect(pull.ok, isTrue);
    expect(pull.applied, greaterThanOrEqualTo(5), reason: 'كل البيانات عادت من السحابة');

    final dbFresh = await fresh.service.database;
    final dbAnow = await deviceA.service.database;
    double sum(List<Map<String, Object?>> rows) =>
        rows.fold(0.0, (acc, r) => acc + (r['amount'] as num).toDouble());
    expect(sum(await dbFresh.query('home_income')), sum(await dbAnow.query('home_income')));
    expect(sum(await dbFresh.query('home_expenses')), sum(await dbAnow.query('home_expenses')));
    expect((await dbFresh.query('transfers')).single['amount'], 60.0);
    await fresh.service.close();
  });

  testWidgets('5) حساب ثانٍ معزول تماماً', (tester) async {
    final other = OpaqueAccountService(
        remote: RemoteAuth(projectUrl: server.projectUrl), opaque: OpaqueFfiClient(library: lib));
    final created2 = await other.createAccount(user: kUser2, password: kPassword2);
    final mk2 = PasswordFlow.open(keys: created2.keys, password: kPassword2, userId: kUser2);

    final c = await openDevice('device_c', mk2);
    final report = await c.engine.syncNow(userId: kUser2);
    expect(report.applied, 0, reason: 'لا بيانات للمستخدم الأول');
    expect(await (await c.service.database).query('home_income'), isEmpty);

    // حتى لو زرعنا عمليات المستخدم الأول في مساحة الثاني، لا تُفكّ ولا تُطبَّق
    for (final op in server.opsStore[kUser] ?? const <Map<String, Object?>>[]) {
      server.opsStore.putIfAbsent(kUser2, () => <Map<String, Object?>>[]).add(op);
    }
    final stolen = await c.engine.syncNow(userId: kUser2);
    expect(stolen.applied, 0);
    expect(stolen.skipped, greaterThan(0), reason: 'تُعدّ متجاهَلة لا مطبَّقة');
    expect(await (await c.service.database).query('home_income'), isEmpty);
  });
}
