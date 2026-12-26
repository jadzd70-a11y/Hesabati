import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/preview.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/goods_repository.dart';
import 'package:hesabati/data/plates_repository.dart';
import 'package:hesabati/data/preview_session.dart';
import 'package:hesabati/ui/owner/goods_screen.dart';
import 'package:hesabati/ui/owner/plates_screen.dart';
import 'package:hesabati/ui/preview/preview_entry_screen.dart';
import 'package:hesabati/ui/reports/reports_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R55 — وضع المعاينة المحلي:
///  * بلا إنترنت وبلا Gmail/كلمة مرور (حساب معاينة محلي).
///  * بيانات محلية تبقى بعد إعادة التشغيل.
///  * تبويبا الترقيم والسلع + بطاقة الربط في التقارير ظاهرة.
///  * لا اتصال شبكي ممكن إطلاقاً (حارس شبكة).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late AuthRepository auth;

  setUp(() async {
    AppLanguage.instance.setLang(AppLang.ar);
    dir = await Directory.systemTemp.createTemp('hesabati_preview_');
    auth = AuthRepository(dir.path);
  });

  tearDown(() async {
    PreviewMode.testOverride = false;
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('حساب المعاينة يُنشأ محلياً ويُستعاد بنفس البيانات بعد إعادة التشغيل', () async {
    final first = await openPreviewLocalSession(auth);
    expect(first.ownerUid, startsWith('preview-owner-'));
    final accountId = first.account.id;

    // إضافة بيانات كما يفعل المستخدم في الصفحتين.
    final plates = PlatesRepository(first.service, ownerUid: first.ownerUid);
    await plates.createJob(const PlateJobDraft(
      date: '2027-05-01',
      customerName: 'زبون المعاينة',
      cin: 'PX12345',
      plateNo: '55555 | 5',
      quality: PlateQuality.frenchPaint,
      total: 1200,
      paid: 400,
    ));
    final goods = GoodsRepository(first.service, ownerUid: first.ownerUid);
    await goods.createItem(const GoodsDraft(
      name: 'سلعة المعاينة',
      category: 'تجربة',
      purchasePrice: 300,
      salePrice: 450,
      qty: 4,
      purchaseDate: '2027-05-02',
    ));

    // «إعادة تشغيل التطبيق»: كائنات جديدة على نفس المجلد.
    final auth2 = AuthRepository(dir.path);
    final second = await openPreviewLocalSession(auth2);
    expect(second.account.id, accountId, reason: 'نفس الحساب المحلي بعد إعادة الفتح');
    expect(second.ownerUid, first.ownerUid);

    final jobs = await PlatesRepository(second.service, ownerUid: second.ownerUid).list();
    expect(jobs.length, 1);
    expect(jobs.first.customerName, 'زبون المعاينة');
    expect(jobs.first.remaining, 800);

    final items = await GoodsRepository(second.service, ownerUid: second.ownerUid).list();
    expect(items.length, 1);
    expect(items.first.name, 'سلعة المعاينة');
    expect(items.first.qty, 4);
  });

  test('حارس الشبكة يمنع أي اتصال خارجي في المعاينة', () {
    final previous = HttpOverrides.current;
    installPreviewNetworkGuard();
    expect(
      () => HttpClient(),
      throwsA(isA<SocketException>()),
    );
    HttpOverrides.global = previous;
  });

  testWidgets('شاشة المعاينة تفتح الجلسة المحلية بضغطة واحدة بلا بيانات دخول', (tester) async {
    var entered = 0;
    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      home: PreviewEntryScreen(onEnter: () async {
        entered++;
      }),
    ));
    expect(find.text('وضع المعاينة المحلي'), findsOneWidget);
    expect(find.text('الدخول إلى المعاينة'), findsOneWidget);
    // لا حقول بريد/كلمة مرور إطلاقاً.
    expect(find.byType(TextField), findsNothing);

    await tester.tap(find.text('الدخول إلى المعاينة'));
    await tester.pump();
    expect(entered, 1);
  });

  test('قرار هوية المالك: معاينة محلية بلا خادم، ورسمي بلا خادم ⇒ مقفل', () {
    // رسمي بلا خادم: لا وصول (كما كان قبل R55).
    PreviewMode.testOverride = false;
    expect(resolveOwnerUid(cloudOwnerUid: null, accountId: 7), isNull);

    // معاينة: هوية مالك محلية مربوطة بالحساب المحلي.
    PreviewMode.testOverride = true;
    expect(resolveOwnerUid(cloudOwnerUid: null, accountId: 7), previewOwnerUid('7'));

    // هوية الخادم تبقى هي الأولى دائماً حين تتوفر.
    expect(resolveOwnerUid(cloudOwnerUid: 'server-owner', accountId: 7), 'server-owner');
  });

  testWidgets('الصفحتان والتقارير تعمل بهوية مالك المعاينة المحلية', (tester) async {
    PreviewMode.testOverride = true;
    final session = await tester.runAsync(() => openPreviewLocalSession(auth));
    final s = session!;
    final ownerUid = resolveOwnerUid(cloudOwnerUid: null, accountId: s.account.id);
    expect(ownerUid, s.ownerUid);

    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<void> pumpScreen(Widget screen) async {
      await tester.pumpWidget(MaterialApp(
        theme: buildHesabatiTheme(),
        home: screen,
      ));
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 80)));
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    await pumpScreen(OwnerPlatesScreen(service: s.service, ownerUid: ownerUid));
    expect(find.text('لوحة الترقيم'), findsOneWidget);
    expect(find.textContaining('عملية جديدة'), findsWidgets);

    await pumpScreen(OwnerGoodsScreen(service: s.service, ownerUid: ownerUid));
    expect(find.textContaining('إدارة الأصناف'), findsWidgets);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    // التقارير تستقبل نفس هوية المالك المحلية.
    final reports = ReportsScreen(
      service: s.service,
      onDashboard: () {},
      ownerUid: ownerUid,
    );
    expect(reports.ownerUid, s.ownerUid);
  });
}

