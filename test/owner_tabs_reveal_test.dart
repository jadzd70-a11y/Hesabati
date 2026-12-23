import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/main.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/ui/widgets.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/fake_supabase.dart';

/// R54 — إثبات إصلاح «التبويبان لا يظهران» من طرف الواجهة:
/// بعد فتح التطبيق بحساب محفوظ (بلا شاشة دخول) يجب أن تُقلع المزامنة،
/// يُسأل الخادم عن المالك، ويظهر تبويبا «الترقيم» و«السلع» — ولحساب غير مالك
/// لا يظهر أي منهما.
void main() {
  late Directory tmp;
  late FakeSupabase server;
  late SupabaseRestClient rest;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_owner_tabs_');
    AppLanguage.instance.setLang(AppLang.ar);
    server = FakeSupabase()..userId = 'owner-uid';
    await server.start();
    rest = SupabaseRestClient(
      config: SupabaseConfig(url: server.url, anonKey: 'anon'),
    );
  });

  tearDown(() async {
    AppLanguage.instance.setLang(AppLang.ar);
    await server.stop();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// يجهّز جهازاً فيه حساب محلي مفتوح + جلسة سحابية محفوظة (حالة الهاتف بعد
  /// إعادة التشغيل: لا شاشة دخول، لكن الجلسة موجودة).
  Future<AuthRepository> phoneWithCloudSession() async {
    final auth = AuthRepository(tmp.path);
    await auth.register(name: 'أحمد الإدريسي', phone: '0612345678', pin: '1234');
    final account = auth.unlockedAccount!;
    final service = DatabaseService(auth.ledgerPathFor(account.id));
    await service.database;
    await AccountService(rest: rest, db: service).register(
      email: 'a@b.com',
      password: 'كلمة-قوية-1',
      deviceName: 'هاتف',
      iterations: 600,
    );
    return auth;
  }

  Future<void> bootAndSettle(WidgetTester tester, AuthRepository auth) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(HesabatiApp(auth: auth, cloudRest: rest));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    // التحقق يجري على شبكة حقيقية (خادم محلي) ⇒ نمنح I/O وقتاً فعلياً.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 700)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  /// إغلاق الشجرة كي لا يبقى مؤقّت مزامنة معلّقاً في نهاية الاختبار.
  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 100));
  }

  Finder navText(String label) => find.descendant(
        of: find.byType(HesabatiBottomBar),
        matching: find.text(label),
      );

  testWidgets('مالك: يظهر تبويبا «الترقيم» و«السلع» بعد فتح التطبيق مباشرة',
      (tester) async {
    server.ownerIdentityUserId = 'owner-uid';
    final auth = await phoneWithCloudSession();

    await bootAndSettle(tester, auth);

    expect(find.byType(HesabatiBottomBar), findsOneWidget);
    expect(navText('الترقيم'), findsOneWidget,
        reason: 'تبويب لوحة الترقيم يجب أن يظهر للمالك دون أي تدخّل');
    expect(navText('السلع'), findsOneWidget);
    expect(navText('المحل'), findsOneWidget);
    // الدالة سُئلت على الخادم فعلاً.
    expect(server.rpcIsOwnerCalls, greaterThan(0));
    await closeApp(tester);
  });

  testWidgets('مالك حتى لو كانت دالة is_owner غير متاحة في النسخة (مسار الجدول)',
      (tester) async {
    server.ownerIdentityUserId = 'owner-uid';
    server.rpcIsOwnerMissing = true;
    final auth = await phoneWithCloudSession();

    await bootAndSettle(tester, auth);

    expect(navText('الترقيم'), findsOneWidget);
    expect(navText('السلع'), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('حساب غير مالك: لا يظهر أي من التبويبين', (tester) async {
    server.ownerIdentityUserId = null;
    final auth = await phoneWithCloudSession();

    await bootAndSettle(tester, auth);

    expect(find.byType(HesabatiBottomBar), findsOneWidget);
    expect(navText('الترقيم'), findsNothing);
    expect(navText('السلع'), findsNothing);
    expect(navText('المحل'), findsOneWidget);
    await closeApp(tester);
  });
}
