import 'dart:ffi';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/keyring.dart';
import 'package:hesabati/data/opaque_account_service.dart';
import 'package:hesabati/data/opaque_ffi_client.dart';
import 'package:hesabati/data/password_flow.dart';
import 'package:hesabati/data/remote_auth.dart';
import 'package:hesabati/ui/auth/password_screen.dart';
import 'package:integration_test/integration_test.dart';

import 'support/local_opaque_server.dart';

// مسار التسجيل والدخول الحقيقي من الواجهة على Android Emulator:
// PasswordScreen → OpaqueAccountService → OpaqueFfiClient (Rust) → HTTP 127.0.0.1
// → خادم OPAQUE داخل العملية (نصف الخادم من نفس المكتبة). لا بيانات إنتاج.

const String kUser = 'user-7f3a';
const String kPassword = 'Hesabati2027x';
const String kWrongPassword = 'Hesabati2027y';

late DynamicLibrary _lib;
late LocalOpaqueServer _server;
late OpaqueAccountService _service;

DynamicLibrary _openLib() {
  for (final name in <String>['libopaque_poc.so', 'libopaque_poc.dylib', 'opaque_poc.dll']) {
    try {
      return DynamicLibrary.open(name);
    } catch (_) {}
  }
  throw StateError('native OPAQUE library missing');
}

/// يفتح الشاشة ويعيد نتيجة الـpop (true عند النجاح).
Future<Object?> _openScreen(
  WidgetTester tester, {
  WrappedKeySet? existing,
  void Function(WrappedKeySet keys, String recoveryKeyText)? onCreated,
  void Function(Uint8List mk)? onUnlocked,
}) async {
  Object? result;
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (ctx) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () async {
              result = await Navigator.of(ctx).push<Object?>(MaterialPageRoute<Object?>(
                builder: (_) => PasswordScreen(
                  userId: kUser,
                  existing: existing,
                  service: _service,
                  onCreated: onCreated,
                  onUnlocked: onUnlocked,
                ),
              ));
            },
            child: const Text('فتح الشاشة'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('فتح الشاشة'));
  await tester.pumpAndSettle();
  return result;
}

Future<void> _enterPassword(WidgetTester tester, String pwd, {bool confirm = false}) async {
  await tester.enterText(find.byType(TextField).at(0), pwd);
  if (confirm) await tester.enterText(find.byType(TextField).at(1), pwd);
  await tester.pump();
}

/// ينتظر حتى يظهر شيء (شبكة + FFI) دون الاعتماد على `pumpAndSettle` وحده.
Future<void> _pumpUntil(WidgetTester tester, Finder finder, {int rounds = 60}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (finder.evaluate().isNotEmpty) return;
  }
}

/// ينتظر حتى تتحقق دالة شرط (للعمليات غير المرئية مثل فتح MK).
Future<void> _pumpUntilTrue(WidgetTester tester, bool Function() done,
    {int rounds = 80}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    if (done()) return;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late WrappedKeySet createdKeys;

  setUpAll(() async {
    _lib = _openLib();
    _server = await LocalOpaqueServer.start(_lib);
    _service = OpaqueAccountService(
      remote: RemoteAuth(projectUrl: _server.projectUrl),
      opaque: OpaqueFfiClient(library: _lib),
    );
  });

  tearDownAll(() async {
    await _server.stop();
  });

  testWidgets('1) كلمة مرور لا تحقق السياسة تُرفض قبل الشبكة', (tester) async {
    final before = _server.requests;
    await _openScreen(tester);
    await _enterPassword(tester, 'abc1', confirm: true);
    await tester.tap(find.text('إنشاء وحماية MK'));
    await tester.pumpAndSettle();

    expect(find.text('كلمة المرور أقصر من 10 محارف'), findsOneWidget);
    expect(_server.requests, before, reason: 'السياسة محلية: لا طلب شبكة إطلاقاً');
  });

  testWidgets('2) إنشاء حساب عبر OPAQUE الحقيقي + مفتاح استرجاع', (tester) async {
    final before = _server.requests;
    await _openScreen(
      tester,
      onCreated: (keys, recovery) => createdKeys = keys,
    );
    await _enterPassword(tester, kPassword, confirm: true);
    await tester.tap(find.text('إنشاء وحماية MK'));
    await _pumpUntil(tester, find.text('مفتاح الاسترجاع — اكتبه الآن'));

    expect(find.text('مفتاح الاسترجاع — اكتبه الآن'), findsOneWidget);
    expect(_server.requests, greaterThan(before), reason: 'التسجيل مرّ بالخادم فعلاً');

    await tester.tap(find.text('كتبته في مكان آمن'));
    await tester.pumpAndSettle();
  });

  testWidgets('3) الدخول بكلمة المرور الصحيحة يفتح MK', (tester) async {
    Uint8List? unlocked;
    await _openScreen(
      tester,
      existing: createdKeys,
      onUnlocked: (mk) => unlocked = mk,
    );
    await _enterPassword(tester, kPassword);
    await tester.tap(find.text('فتح'));
    await _pumpUntilTrue(tester, () => unlocked != null);

    expect(unlocked, isNotNull, reason: 'MK فُتحت بعد موافقة الخادم');
    expect(unlocked!.length, 32);
    // نفس MK التي تُفتح محلياً بنفس كلمة المرور: لا مسار ثانٍ للمفاتيح.
    final local = PasswordFlow.open(keys: createdKeys, password: kPassword, userId: kUser);
    expect(unlocked, equals(local));
  });

  testWidgets('4) كلمة مرور خاطئة تُرفض ولا تفتح MK', (tester) async {
    Uint8List? unlocked;
    await _openScreen(
      tester,
      existing: createdKeys,
      onUnlocked: (mk) => unlocked = mk,
    );
    await _enterPassword(tester, kWrongPassword);
    await tester.tap(find.text('فتح'));
    await _pumpUntil(tester, find.text('كلمة المرور غير صحيحة'));

    expect(find.text('كلمة المرور غير صحيحة'), findsOneWidget);
    expect(unlocked, isNull, reason: 'لا مفتاح عند الرفض');
  });

  testWidgets('5) رفض الخادم لـKE3 يمنع فتح MK', (tester) async {
    Uint8List? unlocked;
    _server.rejectLoginFinish = true;
    addTearDown(() => _server.rejectLoginFinish = false);
    await _openScreen(
      tester,
      existing: createdKeys,
      onUnlocked: (mk) => unlocked = mk,
    );
    await _enterPassword(tester, kPassword);
    await tester.tap(find.text('فتح'));
    await tester.pump();
    await _pumpUntilTrue(tester, () => find.text('جارٍ العمل…').evaluate().isEmpty);

    expect(unlocked, isNull, reason: 'MK لا تُفتح قبل نجاح مصادقة الخادم');
  });
}
