import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/recovery_gateway.dart';
import 'package:hesabati/ui/auth/forgot_password_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// شاشة «نسيت الكود السري؟»: بعد الإرسال يجب أن يظهر **مسار صريح**
/// (لصق رابط الرسالة) يفتح جلسة الاسترجاع، حتى إن لم يفتح الرابط التطبيق.
///
/// الشبكة مزيفة هنا (قناة محقونة) — التبادل الحقيقي مع Supabase مُختبَر في
/// `test/email_account_flow_test.dart` وفي اختبار المشروع الحقيقي.
class _FakeGateway extends RecoveryGateway {
  _FakeGateway({required super.config});

  final List<String> sent = <String>[];
  String? receivedLink;

  @override
  Future<void> sendRecoveryLink(String email) async {
    sent.add(email);
  }

  @override
  Future<SupabaseSession> sessionFromLink(Uri uri) async {
    receivedLink = uri.toString();
    return const SupabaseSession(
      userId: 'user-paste',
      email: 'paste@example.com',
      accessToken: 'at',
      refreshToken: 'rt',
    );
  }
}

class _ExpiredGateway extends RecoveryGateway {
  _ExpiredGateway({required super.config});

  @override
  Future<void> sendRecoveryLink(String email) async {}

  @override
  Future<SupabaseSession> sessionFromLink(Uri uri) async {
    throw const AccountException('انتهت صلاحية رابط الاسترجاع أو استُخدم سابقاً.');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  Future<AuthRepository> makeAuth(WidgetTester tester) async {
    late AuthRepository auth;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_paste_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      auth = AuthRepository(dir.path);
    });
    return auth;
  }

  testWidgets('بعد الإرسال: حقل لصق + زر متابعة يسلّم جلسة الاسترجاع',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final auth = await makeAuth(tester);
    final gateway = _FakeGateway(
      config: const SupabaseConfig(url: 'https://example.supabase.co', anonKey: 'k'),
    );
    SupabaseSession? captured;

    await tester.pumpWidget(MaterialApp(
      home: ForgotPasswordScreen(
        auth: auth,
        config: gateway.config,
        gateway: gateway,
        onAuthenticated: (_) async {},
        onRecoverySession: (s) => captured = s,
      ),
    ));
    await tester.pump();

    // 1) قبل الإرسال: لا حقل لصق ولا خانات رمز — حقل واحد فقط (البريد).
    expect(find.text('الصق رابط الرسالة هنا'), findsNothing);
    expect(find.text('متابعة إلى شاشة الكود الجديد'), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.textContaining('رمز التحقق'), findsNothing);

    // 2) إرسال الطلب.
    await tester.enterText(find.byType(TextField), 'paste@example.com');
    await tester.tap(find.text('إرسال رابط الاستعادة'));
    await tester.pump();
    await tester.pump();

    expect(gateway.sent, <String>['paste@example.com']);
    expect(find.text('أرسلنا الرابط إلى بريدك'), findsOneWidget);
    expect(find.text('الصق رابط الرسالة هنا'), findsWidgets);
    expect(find.text('متابعة إلى شاشة الكود الجديد'), findsOneWidget);

    // 3) لصق الرابط ثم المتابعة ⇒ جلسة تصل إلى بوابة التطبيق.
    await tester.enterText(
      find.byType(TextField).last,
      'https://example.supabase.co/auth/v1/verify?token=abcdefabcdefabcdef12&type=recovery',
    );
    await tester.tap(find.text('متابعة إلى شاشة الكود الجديد'));
    await tester.pump();
    await tester.pump();

    expect(captured, isNotNull, reason: 'لم تُفتح جلسة الاسترجاع من الرابط');
    expect(captured!.userId, 'user-paste');
    expect(gateway.receivedLink, contains('/auth/v1/verify'));

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('رابط منتهٍ: رسالة واضحة ولا انتقال إلى شاشة الكود', (tester) async {
    await tester.binding.setSurfaceSize(const Size(430, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final auth = await makeAuth(tester);
    final gateway = _ExpiredGateway(
      config: const SupabaseConfig(url: 'https://example.supabase.co', anonKey: 'k'),
    );
    var delivered = 0;

    await tester.pumpWidget(MaterialApp(
      home: ForgotPasswordScreen(
        auth: auth,
        config: gateway.config,
        gateway: gateway,
        onAuthenticated: (_) async {},
        onRecoverySession: (_) => delivered++,
      ),
    ));
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'paste@example.com');
    await tester.tap(find.text('إرسال رابط الاستعادة'));
    await tester.pump();
    await tester.pump();

    await tester.enterText(
      find.byType(TextField).last,
      'https://example.supabase.co/auth/v1/verify?token=deadbeefdeadbeef1234&type=recovery',
    );
    await tester.tap(find.text('متابعة إلى شاشة الكود الجديد'));
    await tester.pump();
    await tester.pump();

    expect(delivered, 0);
    expect(find.textContaining('انتهت صلاحية'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
