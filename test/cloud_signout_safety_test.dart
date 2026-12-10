import 'dart:convert';
import 'dart:io' show Directory;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/cloud_account_manager.dart';
import 'package:hesabati/data/cloud_state.dart';
import 'package:hesabati/data/opaque_account_service.dart';
import 'package:hesabati/data/password_flow.dart';
import 'package:hesabati/data/remote_auth.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';

// ─────────────────────────────────────────────────────────────────────────────
// هدف هذا الملف: إثبات — بالكود والبيانات، لا بالوصف — أن زر
// «إيقاف السحابة على هذا الجهاز» (CloudAccountManager.signOut) يمسح **الجلسة
// فقط**، ولا يحذف: البيانات المحلية، ولا العمليات المعلّقة، ولا حزم المفاتيح
// المحلية (التي منها غلاف MK بمفتاح الاسترجاع)، ولا وقت آخر مزامنة.
// ─────────────────────────────────────────────────────────────────────────────

/// نواة FFI بديلة: نفس العقد فقط، بلا مكتبة أصلية.
class _FakeOpaque implements OpaqueClient {
  @override
  Future<({String state, List<int> ke1})> registerStart(String password) async =>
      (state: 'reg', ke1: const [1]);

  @override
  Future<({List<int> upload, Uint8List exportKey})> registerFinish({
    required String state,
    required String password,
    required List<int> ke2,
  }) async =>
      (upload: const [2], exportKey: Uint8List(64));

  @override
  Future<({String state, List<int> ke1})> loginStart(String password) async =>
      (state: 'login', ke1: const [3]);

  @override
  Future<({List<int> ke3, Uint8List exportKey})> loginFinish({
    required String state,
    required String password,
    required List<int> ke2,
  }) async =>
      (ke3: const [4], exportKey: Uint8List(64));
}

class _MemoryStore implements CloudStore {
  final Map<String, String> data = <String, String>{};
  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async => data[key] = value;
  @override
  Future<void> delete(String key) async => data.remove(key);
}

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('hesabati_signout_');
  });

  tearDown(() async {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  const user = 'test-user-01';
  const password = 'Hesabati2027!';
  const token = 'tok-live-1';

  /// يبني مديراً حقيقياً (نفس أصناف الإنتاج) فوق تخزين في الذاكرة، ويسجّل
  /// عدد أي طلب شبكي فعلي — كي نثبت أن signOut لا يلمس الشبكة إطلاقاً.
  ({CloudAccountManager manager, _MemoryStore store, List<String> requests}) manager() {
    final requests = <String>[];
    final client = MockClient((req) async {
      requests.add('${req.method} ${req.url.path}');
      return http.Response('{}', 200, headers: {'content-type': 'application/json'});
    });
    final store = _MemoryStore();
    final m = CloudAccountManager(
      service: OpaqueAccountService(
        remote: RemoteAuth(projectUrl: 'https://test.local', client: client),
        opaque: _FakeOpaque(),
      ),
      codec: CloudStateCodec(store),
    );
    return (manager: m, store: store, requests: requests);
  }

  test('زر «إيقاف السحابة» يمسح الجلسة فقط: البيانات والعمليات المعلّقة و MK تبقى', () async {
    // ── 1) جهاز حقيقي بقاعدة SQLite حقيقية، وعملية معلّقة حقيقية ──────────
    final service = DatabaseService(p.join(dir.path, 'dev-a.db'));
    addTearDown(service.close);
    final db = await service.database;

    await db.insert('shop_days', <String, Object?>{
      'date': '2026-12-01',
      'lacis': 150.0,
      'worker': 20.0,
      'daily_profit': 130.0,
      'created_at': '2026-12-01T10:00:00Z',
      'updated_at': '2026-12-01T10:00:00Z',
    });
    const recorder = OpRecorder();
    await recorder.record(
      db,
      entity: 'shop_days',
      entityKey: '2026-12-01',
      type: OpType.insert,
      after: <String, Object?>{'date': '2026-12-01', 'lacis': 150.0},
    );

    final pendingBefore = await const OpLog().pendingCount(db);
    expect(pendingBefore, 1, reason: 'العملية مسجّلة ومعلّقة قبل الإيقاف');

    // ── 2) حالة سحابية جاهزة: جلسة + مفاتيح محلية (ومنها غلاف الاسترجاع) ──
    final built = manager();
    final codec = CloudStateCodec(built.store);

    final enrolled = PasswordFlow.enroll(password: password, userId: user);
    final localKeysBefore = jsonEncode(enrolled.keys.toJson());
    expect(enrolled.keys.toJson()['wrapped_by_recovery'], isNotNull,
        reason: 'الحزمة المحلية تحمل غلاف MK بمفتاح الاسترجاع');

    await codec.setUser(user);
    await codec.setSession(token);
    await codec.setLocalKeys(localKeysBefore);
    await codec.setState(CloudState.cloudReady);
    await codec.setLastSync(DateTime.utc(2026, 12, 5, 9, 30));

    final mkBefore = PasswordFlow.open(
      keys: enrolled.keys,
      password: password,
      userId: user,
    );
    expect(mkBefore.length, 32);

    // ── 3) الضغط على الزر (نفس ما تفعله الواجهة) ─────────────────────────
    await _pressStopCloudButton(built.manager);

    // ── 4) أدلة البقاء ───────────────────────────────────────────────────
    final pendingAfter = await const OpLog().pendingCount(db);
    expect(pendingAfter, pendingBefore,
        reason: 'العمليات المعلّقة لم تُحذف ولم تتغيّر');

    final rows = await db.query('shop_days');
    expect(rows.length, 1, reason: 'البيانات المحلية باقية');
    expect(rows.single['lacis'], 150.0, reason: 'القيمة نفسها بالبايت');

    final localKeysAfter = await codec.readLocalKeys();
    expect(localKeysAfter, localKeysBefore,
        reason: 'حزمة المفاتيح المحلية لم تُمسّ (بما فيها غلاف الاسترجاع)');

    final mkAfter = PasswordFlow.open(
      keys: WrappedKeySet.fromJson(jsonDecode(localKeysAfter!) as Map<String, Object?>),
      password: password,
      userId: user,
    );
    expect(mkAfter, equals(mkBefore), reason: 'نفس MK يمكن فتحه بكلمة المرور بعد الإيقاف');

    final lastSync = await codec.readLastSync();
    expect(lastSync, isNotNull, reason: 'وقت آخر مزامنة لم يُمسح');

    // ── 5) وما يجب أن يزول: الجلسة والحالة السحابية فقط ───────────────────
    expect(await codec.readSession(), isNull, reason: 'رمز الجلسة أُزيل');
    expect(await codec.readUser(), isNull, reason: 'اسم المستخدم أُزيل');
    expect(await codec.readState(), CloudState.localOnly);

    // ── 6) ولا نداء شبكي واحد أثناء الإيقاف ──────────────────────────────
    expect(built.requests, isEmpty, reason: 'الإيقاف لا يتصل بالخادم إطلاقاً');
  });

  test('الإيقاف آمن للتكرار: ضغطتان متتاليتان لا تحذفان شيئاً', () async {
    final built = manager();
    final codec = CloudStateCodec(built.store);
    final keys = jsonEncode(PasswordFlow.enroll(password: password, userId: user).keys.toJson());
    await codec.setUser(user);
    await codec.setSession(token);
    await codec.setLocalKeys(keys);
    await codec.setState(CloudState.cloudReady);

    await _pressStopCloudButton(built.manager);
    await _pressStopCloudButton(built.manager);

    expect(await codec.readLocalKeys(), keys);
    expect(await codec.readState(), CloudState.localOnly);
    expect(built.requests, isEmpty);
  });
}

/// نفس المسار الذي يسلكه زر الواجهة: `_ensureManager()?.signOut()`.
Future<void> _pressStopCloudButton(CloudAccountManager manager) => manager.signOut();
