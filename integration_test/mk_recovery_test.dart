import 'dart:convert';
import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:hesabati/data/key_wrap.dart';
import 'package:hesabati/data/opaque_account_service.dart';
import 'package:hesabati/data/opaque_ffi_client.dart';
import 'package:hesabati/data/password_flow.dart';
import 'package:hesabati/data/remote_auth.dart';
import 'package:integration_test/integration_test.dart';

import 'support/local_opaque_server.dart';

// استرجاع MK على «تثبيت ثانٍ» من غلاف سحابي، ضمن بيئة الاختبار المعزولة.
// الجهاز ب يملك: كلمة المرور + export_key من مصافحته. لا يملك MK ابتداءً.

const String kUser = 'user-b2c9';
const String kUser2 = 'user-other';
const String kPassword = 'Hesabati2027x';
const String kWrong = 'Hesabati2027z';

DynamicLibrary _openLib() {
  for (final name in <String>['libopaque_poc.so', 'libopaque_poc.dylib', 'opaque_poc.dll']) {
    try {
      return DynamicLibrary.open(name);
    } catch (_) {}
  }
  throw StateError('native OPAQUE library missing');
}

OpaqueAccountService _device(DynamicLibrary lib, LocalOpaqueServer server) => OpaqueAccountService(
      remote: RemoteAuth(projectUrl: server.projectUrl),
      opaque: OpaqueFfiClient(library: lib),
    );

Future<void> _putWrap(LocalOpaqueServer server, String user, String wrap) async {
  final res = await http.post(
    Uri.parse('${server.projectUrl}/functions/v1/hesabati-opaque/wrap/put'),
    headers: const {'content-type': 'application/json'},
    body: jsonEncode({'user': user, 'wrap': wrap}),
  );
  expect(res.statusCode, 200);
}

Future<String?> _getWrap(LocalOpaqueServer server, String user) async {
  final res = await http.post(
    Uri.parse('${server.projectUrl}/functions/v1/hesabati-opaque/wrap/get'),
    headers: const {'content-type': 'application/json'},
    body: jsonEncode({'user': user}),
  );
  if (res.statusCode != 200) return null;
  return (jsonDecode(res.body) as Map<String, dynamic>)['wrap'] as String?;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late DynamicLibrary lib;
  late LocalOpaqueServer server;

  setUpAll(() async {
    lib = _openLib();
    server = await LocalOpaqueServer.start(lib);
  });

  tearDownAll(() async => server.stop());

  testWidgets('1) الجهاز أ: حساب + غلاف MK من export_key', (tester) async {
    final a = _device(lib, server);
    final created = await a.createAccount(user: kUser, password: kPassword);
    final mk = PasswordFlow.open(keys: created.keys, password: kPassword, userId: kUser);

    final signed = await a.signInWithExport(user: kUser, password: kPassword, keys: created.keys);
    expect(signed.mk, equals(mk), reason: 'MK نفسها بعد مصادقة OPAQUE');
    expect(signed.exportKey.length, 64);

    final wrap = MkWrap.wrapFromExport(masterKey: mk, exportKey: signed.exportKey, userId: kUser);
    await _putWrap(server, kUser, wrap);

    final stored = server.storedWraps[kUser]!;
    expect(stored.contains(base64Encode(mk)), isFalse,
        reason: 'الخادم لا يرى MK، فقط غلافاً مشفّراً');
    expect(stored.contains(mk.take(8).map((b) => b.toRadixString(16)).join()), isFalse);
  });

  testWidgets('2) الجهاز ب (تثبيت ثانٍ): استرجاع MK من الغلاف', (tester) async {
    final a = _device(lib, server);
    final created = await a.createAccount(user: kUser, password: kPassword);
    final mkA = PasswordFlow.open(keys: created.keys, password: kPassword, userId: kUser);

    // الجهاز أ: مصادقة OPAQUE ثم لفّ MK بمفتاح مشتق من export_key الخاص به.
    // (إعادة التسجيل تغيّر export_key، فالغلاف يُبنى دائماً من التسجيل الحالي.)
    final aSigned = await a.signInWithExport(user: kUser, password: kPassword, keys: created.keys);
    await _putWrap(server, kUser,
        MkWrap.wrapFromExport(masterKey: mkA, exportKey: aSigned.exportKey, userId: kUser));

    // الجهاز ب لا يملك WrappedKeySet المحلي: يعتمد على الغلاف السحابي فقط.
    final b = _device(lib, server);
    final wrap = await _getWrap(server, kUser);
    expect(wrap, isNotNull);

    // الجهاز ب يشتق مفتاحه من مصافحته هو (بدون أياغلفة محلية).
    final bLogin = await b.opaque.loginStart(kPassword);
    final began = await b.remote.loginStart(user: kUser, ke1: bLogin.ke1);
    expect(began, isNotNull);
    final fin = await b.opaque.loginFinish(
        state: bLogin.state, password: kPassword, ke2: began!.ke2);
    expect(await b.remote.loginFinish(flow: began.flow, ke3: fin.ke3), isTrue);
    expect(fin.exportKey, equals(aSigned.exportKey),
        reason: 'export_key متطابق بين تثبيتين لنفس كلمة المرور (خاصية OPAQUE)');

    final mk = MkWrap.unwrapFromExport(
        blob: wrap!, exportKey: fin.exportKey, userId: kUser);
    expect(mk.length, 32);
    expect(mk, equals(mkA), reason: 'نفس MK التي على الجهاز أ');
  });

  testWidgets('3) مستخدم آخر لا يستطيع فتح غلاف غيره', (tester) async {
    final wrap = await _getWrap(server, kUser);
    expect(wrap, isNotNull);
    final other = _device(lib, server);
    await other.createAccount(user: kUser2, password: kPassword);
    final login = await other.opaque.loginStart(kPassword);
    final began = await other.remote.loginStart(user: kUser2, ke1: login.ke1);
    final fin = await other.opaque.loginFinish(
        state: login.state, password: kPassword, ke2: began!.ke2);

    expect(
      () => MkWrap.unwrapFromExport(blob: wrap!, exportKey: fin.exportKey, userId: kUser),
      throwsA(anything),
      reason: 'سياق الهوية يمنع فتح غلاف مستخدم آخر',
    );
    expect(await _getWrap(server, kUser2), isNull, reason: 'لا غلاف للمستخدم الثاني');
  });

  testWidgets('4) كلمة مرور خاطئة على الجهاز ب: لا export_key ولا MK', (tester) async {
    final b = _device(lib, server);
    final start = await b.opaque.loginStart(kWrong);
    final began = await b.remote.loginStart(user: kUser, ke1: start.ke1);
    expect(began, isNotNull);
    await expectLater(
      b.opaque.loginFinish(state: start.state, password: kWrong, ke2: began!.ke2),
      throwsA(isA<OpaqueAuthError>()),
    );
  });
}
