import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/opaque_account_service.dart';
import 'package:hesabati/data/remote_auth.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// بديل مطابق للعقد: يقبل كلمة المرور الصحيحة ويولّد مفتاح تصدير مشتقاً منها.
class FakeOpaque implements OpaqueClient {
  final List<String> calls = [];
  int _n = 0;

  @override
  Future<({String state, List<int> ke1})> registerStart(String password) async {
    calls.add('regStart');
    return (state: 'rs-${++_n}', ke1: [1, 2, 3]);
  }

  @override
  Future<({List<int> upload, Uint8List exportKey})> registerFinish({
    required String state,
    required String password,
    required List<int> ke2,
  }) async {
    calls.add('regFinish');
    return (upload: [4, 5], exportKey: Uint8List.fromList(password.codeUnits.take(32).toList()));
  }

  @override
  Future<({String state, List<int> ke1})> loginStart(String password) async {
    calls.add('logStart');
    return (state: 'ls-${++_n}', ke1: [7, 8]);
  }

  @override
  Future<({List<int> ke3, Uint8List exportKey})> loginFinish({
    required String state,
    required String password,
    required List<int> ke2,
  }) async {
    calls.add('logFinish');
    return (ke3: [9, 9], exportKey: Uint8List.fromList(password.codeUnits.take(32).toList()));
  }
}

void main() {
  late List<String> bodies;

  OpaqueAccountService service(FakeOpaque fake, {int finishStatus = 200}) {
    bodies = [];
    final client = MockClient((req) async {
      bodies.add(req.body);
      if (req.url.path.endsWith('/register/finish')) {
        return http.Response(jsonEncode({'ok': true}), 200);
      }
      if (req.url.path.endsWith('/login/start')) {
        return http.Response(jsonEncode({'flow': 'f-1', 'msg': [5, 5]}), 200);
      }
      if (req.url.path.endsWith('/login/finish')) {
        return http.Response(
          jsonEncode({'ok': finishStatus == 200}),
          finishStatus,
        );
      }
      return http.Response(jsonEncode({'msg': [4, 4]}), 200);
    });
    return OpaqueAccountService(
      remote: RemoteAuth(projectUrl: 'https://p.supabase.co', client: client),
      opaque: fake,
    );
  }

  test('إنشاء الحساب يمشي في التسلسل الصحيح ويعيد غلافاً ومفتاح استرجاع', () async {
    final fake = FakeOpaque();
    final r = await service(fake).createAccount(user: 'u1', password: 'Hesabati2027x');
    expect(fake.calls, ['regStart', 'regFinish']);
    expect(r.keys.wrappedByPassword.isNotEmpty, isTrue);
    expect(r.recoveryKeyText.isNotEmpty, isTrue);
    expect(r.exportKey.length, greaterThan(0));
  });

  test('تسجيل الدخول لا يفتح MK قبل موافقة الخادم', () async {
    final fake = FakeOpaque();
    final svc = service(fake);
    final created = await svc.createAccount(user: 'u1', password: 'Hesabati2027x');
    final mk = await svc.signIn(user: 'u1', password: 'Hesabati2027x', keys: created.keys);
    expect(mk.length, 32);
    expect(fake.calls, ['regStart', 'regFinish', 'logStart', 'logFinish']);
  });

  test('رفض الخادم يمنع فتح الحساب', () async {
    final fake = FakeOpaque();
    final svc = service(fake, finishStatus: 409);
    final created = await svc.createAccount(user: 'u1', password: 'Hesabati2027x');
    await expectLater(
      svc.signIn(user: 'u1', password: 'Hesabati2027x', keys: created.keys),
      throwsA(isA<OpaqueAuthError>()),
    );
  });

  test('كلمة المرور الخاطئة لا تفتح MK حتى لو قبل الخادم الشكل', () async {
    final fake = FakeOpaque();
    final svc = service(fake);
    final created = await svc.createAccount(user: 'u1', password: 'Hesabati2027x');
    await expectLater(
      svc.signIn(user: 'u1', password: 'WrongPass2027', keys: created.keys),
      throwsA(isA<OpaqueAuthError>()),
    );
  });

  test('لا كلمة مرور ولا MK ولا KEK في أي جسم طلب', () async {
    final fake = FakeOpaque();
    final svc = service(fake);
    final created = await svc.createAccount(user: 'u1', password: 'Hesabati2027x');
    await svc.signIn(user: 'u1', password: 'Hesabati2027x', keys: created.keys);
    for (final b in bodies) {
      final low = b.toLowerCase();
      for (final secret in ['hesabati2027x', 'mk', 'kek', 'export', 'password']) {
        expect(low.contains(secret), isFalse, reason: 'leaked: $secret in $b');
      }
      expect(low.contains(created.keys.wrappedByPassword.toLowerCase()), isFalse,
          reason: 'the MK wrap must never leave the device');
    }
  });

  test('انقطاع الشبكة يُترجم إلى خطأ واضح لا إلى فتح حساب', () async {
    final fake = FakeOpaque();
    final client = MockClient((req) async => throw http.ClientException('offline'));
    final svc = OpaqueAccountService(
      remote: RemoteAuth(projectUrl: 'https://p.supabase.co', client: client),
      opaque: fake,
    );
    await expectLater(
      svc.createAccount(user: 'u1', password: 'Hesabati2027x'),
      throwsA(anything),
    );
  });
}
