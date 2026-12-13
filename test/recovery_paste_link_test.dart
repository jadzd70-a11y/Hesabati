import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/ui/auth/forgot_password_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// شاشة «نسيت الكود السري؟»: بعد إرسال الرابط يجب أن يظهر مسار صريح
/// (لصق الرابط) يفتح جلسة الاسترجاع — حتى إن لم يفتح الرابط التطبيق تلقائياً.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets('بعد الإرسال: حقل لصق الرابط + زر متابعة يفتح جلسة الاسترجاع',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final server = FakeSupabase()..strictUsers = true;
    await server.start();
    addTearDown(server.stop);

    late AuthRepository auth;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_paste_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      auth = AuthRepository(dir.path);
    });

    const email = 'paste@example.com';
    final token = server.addRecoveryLinkToken(email);
    // الحساب موجود مسبقاً في الخادم الوهمي حتى تُقبل الجلسة.
    await tester.runAsync(() async {
      final rest = SupabaseRestClient(
        config: SupabaseConfig(url: server.url, anonKey: 'anon-key'),
        timeout: const Duration(seconds: 5),
      );
      await rest.signUp(email: email, password: 'OrigPass123');
    });

    SupabaseSession? captured;
    await tester.pumpWidget(MaterialApp(
      home: ForgotPasswordScreen(
        auth: auth,
        config: SupabaseConfig(url: server.url, anonKey: 'anon-key'),
        onAuthenticated: (_) async {},
        onRecoverySession: (s) => captured = s,
      ),
    ));

    // 1) قبل الإرسال: لا حقل لصق ولا خانات كود.
    expect(find.text('الصق رابط الرسالة هنا'), findsNothing);
    expect(find.text('متابعة إلى شاشة الكود الجديد'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);

    // 2) إرسال الطلب (شبكة حقيقية إلى الخادم الوهمي).
    await tester.enterText(find.byType(TextField), email);
    await tester.runAsync(() async {
      await tester.tap(find.text('إرسال رابط الاستعادة'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();
    await tester.pump();

    expect(find.text('أرسلنا الرابط إلى بريدك'), findsOneWidget);
    expect(find.text('الصق رابط الرسالة هنا'), findsWidgets);
    expect(find.text('متابعة إلى شاشة الكود الجديد'), findsOneWidget);

    // 3) لصق رابط رسالة Supabase ثم المتابعة ⇒ جلسة استرجاع.
    await tester.enterText(
      find.byType(TextField).last,
      '${server.url}/auth/v1/verify?token=$token&type=recovery',
    );
    await tester.runAsync(() async {
      await tester.tap(find.text('متابعة إلى شاشة الكود الجديد'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
    });
    await tester.pump();

    expect(captured, isNotNull, reason: 'لم تُفتح جلسة استرجاع من الرابط الملصوق');
    expect(captured!.userId, isNotEmpty);
    expect(captured!.email, email);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
