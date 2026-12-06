import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/main.dart';
import 'package:hesabati/ui/auth/login_screen.dart';
import 'package:hesabati/ui/main_shell.dart';
import 'package:hesabati/ui/widgets.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// S3: صف الجلسة في قاعدة البيانات ليس دليلاً كافياً لفتح الدفتر.
/// بعد إعادة تشغيل التطبيق (عملية جديدة بلا حالة ذاكرة) يجب طلب الرمز من جديد.
void main() {
  late Directory tmp;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_session_gate_');
    AppLanguage.instance.setLang(AppLang.ar);
  });

  tearDown(() async {
    AppLanguage.instance.setLang(AppLang.ar);
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  void sizeView(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('جلسة قديمة موجودة لا تفتح الدفتر عند الإقلاع', (tester) async {
    sizeView(tester);

    final first = AuthRepository(tmp.path);
    await first.register(name: 'أحمد', phone: '0612345678', pin: '1234');
    expect(await first.sessionUserId(), isNotNull, reason: 'التسجيل ينشئ جلسة');
    await first.close();

    // عملية «جديدة»: نفس الملفات، لكن بلا أي حالة في الذاكرة.
    final restarted = AuthRepository(tmp.path);
    expect(await restarted.sessionUserId(), isNotNull, reason: 'صف الجلسة ما زال في القاعدة');
    expect(restarted.isUnlockedThisRun, isFalse);

    await tester.pumpWidget(HesabatiApp(auth: restarted));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(MainShell), findsNothing);

    await restarted.close();
  });

  testWidgets('الرمز الخاطئ لا يفتح الدفتر، والصحيح يفتحه', (tester) async {
    sizeView(tester);

    final seed = AuthRepository(tmp.path);
    await seed.register(name: 'أحمد', phone: '0612345678', pin: '1234');
    await seed.close();

    final auth = AuthRepository(tmp.path);
    await tester.pumpWidget(HesabatiApp(auth: auth));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));

    await tester.enterText(fields.at(0), '0612345678');
    await tester.enterText(fields.at(1), '0000');
    await tester.tap(find.byType(PrimaryButton));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(MainShell), findsNothing, reason: 'رمز خاطئ يجب ألا يفتح الدفتر');
    expect(find.byType(LoginScreen), findsOneWidget);

    await tester.enterText(fields.at(1), '1234');
    await tester.tap(find.byType(PrimaryButton));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(MainShell), findsOneWidget, reason: 'الرمز الصحيح يفتح لوحة القيادة');

    await auth.close();
  });
}
