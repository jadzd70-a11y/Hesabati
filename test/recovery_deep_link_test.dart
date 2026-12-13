import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/ui/auth/recovery_link_screen.dart';
import 'package:hesabati/main.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// التحقق من مسار الاسترجاع بالرابط **داخل التطبيق**:
/// قناة الأصل (Deep Link) تُرجع رابط Supabase، فيجب أن تظهر شاشة
/// «كود سري جديد» — بلا أي حقل OTP رقمي.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  const channel = MethodChannel('hesabati/oauth');

  String buildLink() {
    final header =
        base64Url.encode(utf8.encode('{"alg":"none"}')).replaceAll('=', '');
    final payload = base64Url
        .encode(utf8.encode(jsonEncode(<String, Object?>{
          'sub': 'user-deep-link',
          'email': 'deep@example.com',
        })))
        .replaceAll('=', '');
    // رابط صفحة التسليم على HTTPS (المسار الجديد) + المخطط المخصّص (توافق).
    // الشكل الحقيقي بعد الإصلاح: App Link على نطاق نملكه، بشرطة نهائية.
    return 'https://jadzd70-a11y.github.io/auth-callback/'
        '#access_token=$header.$payload.sig&refresh_token=r1&type=recovery';
  }

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('رابط الاسترجاع يفتح شاشة الكود الجديد (بلا OTP)', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late AuthRepository auth;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_deeplink_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      auth = AuthRepository(dir.path);
    });

    var delivered = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'consume') return null;
      if (delivered) return null;
      delivered = true;
      return buildLink();
    });

    await tester.pumpWidget(HesabatiApp(auth: auth, recoveryVerifier: (_) async {}));
    await tester.pump();

    // تظهر شاشة الدخول أولاً، ثم يلتقط المراقب الرابط.
    expect(find.text('تسجيل الدخول'), findsWidgets);
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();

    expect(find.text('كود سري جديد'), findsOneWidget);
    expect(find.text('تأكيد كلمة المرور الجديدة'), findsOneWidget);
    expect(find.text('حفظ كلمة المرور'), findsOneWidget);
    // الواجهة: حقلان فقط + زر — بلا أي حقل مفتاح استرداد.
    expect(find.byType(TextField), findsNWidgets(2));
    expect(find.textContaining('مفتاح الاسترداد'), findsNothing);
    expect(find.textContaining('مفتاح استرداد'), findsNothing);
    // ولا رمز تحقق رقمي.
    expect(find.textContaining('رمز التحقق'), findsNothing);
    expect(find.textContaining('OTP'), findsNothing);

    // رجوع: يعود إلى تسجيل الدخول.
    await tester.tap(find.text('رجوع لتسجيل الدخول'));
    await tester.pump();
    expect(find.text('كود سري جديد'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('المخطط المخصّص ما زال يفتح شاشة الكود (توافق)', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late AuthRepository auth;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_deeplink3_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      auth = AuthRepository(dir.path);
    });

    var delivered = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'consume') return null;
      if (delivered) return null;
      delivered = true;
      return buildLink().replaceFirst(
        'https://jadzd70-a11y.github.io/auth-callback/',
        'ma.hesabati.preview://auth-callback',
      );
    });

    await tester.pumpWidget(HesabatiApp(auth: auth, recoveryVerifier: (_) async {}));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();

    expect(find.text('كود سري جديد'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('رابط منتهي يعرض رسالة واضحة ولا يفتح شاشة الكود', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late AuthRepository auth;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_deeplink2_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      auth = AuthRepository(dir.path);
    });

    var delivered = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'consume') return null;
      if (delivered) return null;
      delivered = true;
      // الشكل الحقيقي بعد الإصلاح: App Link على نطاق نملكه، بشرطة نهائية.
    return 'https://jadzd70-a11y.github.io/auth-callback/'
          '#error=otp_expired&error_description=Invalid+or+has+expired&type=recovery';
    });

    await tester.pumpWidget(HesabatiApp(auth: auth, recoveryVerifier: (_) async {}));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();

    expect(find.text('كود سري جديد'), findsNothing);
    expect(find.textContaining('انتهت صلاحية'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('جلسة مرفوضة من الخادم: خطأ واضح ولا شاشة كود (لا تغيير كلمة)', (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late AuthRepository auth;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_deeplink4_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      auth = AuthRepository(dir.path);
    });

    var delivered = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'consume') return null;
      if (delivered) return null;
      delivered = true;
      return buildLink();
    });

    await tester.pumpWidget(HesabatiApp(
      auth: auth,
      recoveryVerifier: (_) async => throw const AccountException(
        'رابط الاستعادة غير صالح أو انتهت صلاحيته. اطلب رابطاً جديداً.',
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pump();

    expect(find.text('كود سري جديد'), findsNothing,
        reason: 'لا يجوز عرض شاشة تغيير الكود بجلسة غير مؤكدة');
    expect(find.byType(RecoveryLinkScreen), findsNothing,
        reason: 'شاشة تغيير الكود ممنوعة قبل تأكيد الجلسة');
    expect(find.text('حفظ الكود'), findsNothing);
    expect(find.textContaining('انتهت صلاحيته'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });
}
