import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/core/i18n.dart';
import 'package:hesabati/core/theme.dart';
import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/goods_repository.dart';
import 'package:hesabati/data/plates_repository.dart';
import 'package:hesabati/ui/owner/goods_screen.dart';
import 'package:hesabati/ui/owner/owner_widgets.dart';
import 'package:hesabati/ui/owner/plate_job_form.dart';
import 'package:hesabati/ui/owner/plates_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R55 — تثبيت التصميم المعتمد للصفحتين (المرجع البصري): الترويسة الخضراء،
/// شريط الإحصاءات الواحد، زر الإضافة العريض، لوحة الترقيم المرسومة، شبكة
/// السلع بعمودين مع أزرار تعديل/حذف، والشريط السفلي للملخّص.
///
/// ملاحظة: قاعدة البيانات حقيقية (sqflite FFI)، لذلك كل تهيئة/انتظار للقرص
/// يجري داخل `tester.runAsync` كي لا يتوقّف الاختبار على ساعة وهمية.
void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  late Directory dir;
  late DatabaseService service;

  setUp(() async {
    AppLanguage.instance.setLang(AppLang.ar);
    dir = await Directory.systemTemp.createTemp('hesabati_owner_design_');
    service = DatabaseService(p.join(dir.path, 'design.db'));
    await service.database;
  });

  tearDown(() async {
    AppLanguage.instance.setLang(AppLang.ar);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<void> seedPlates() async {
    final repo = PlatesRepository(service, ownerUid: 'owner-uid');
    await repo.createJob(const PlateJobDraft(
      date: '2027-01-10',
      customerName: 'أحمد الزهراوي',
      cin: 'BJ123456',
      plateNo: '12345 | 6',
      quality: PlateQuality.frenchPaint,
      total: 2000,
      paid: 2000,
    ));
    final second = await repo.createJob(const PlateJobDraft(
      date: '2027-01-09',
      customerName: 'فاطمة المنصوري',
      cin: 'CD654321',
      plateNo: '98765 | 1',
      quality: PlateQuality.germanLayer,
      total: 1500,
      paid: 800,
    ));
    await repo.addPayment(jobUuid: second, date: '2027-01-09', amount: 200);
  }

  Future<void> seedGoods() async {
    final repo = GoodsRepository(service, ownerUid: 'owner-uid');
    await repo.createItem(const GoodsDraft(
      name: 'هاتف سامسونغ A55',
      category: 'إلكترونيات',
      purchasePrice: 4800,
      salePrice: 5500,
      qty: 3,
    ));
    await repo.createItem(const GoodsDraft(
      name: 'غسالة أوتوماتيكية',
      category: 'منزلية',
      purchasePrice: 3200,
      salePrice: 3800,
      qty: 1,
      lowStock: 2,
    ));
  }

  Future<void> pumpScreen(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.5;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: buildHesabatiTheme(),
      debugShowCheckedModeBanner: false,
      home: screen,
    ));
    await tester.pump();
    // نمنح قراءات القرص وقتاً حقيقياً ثم نعيد البناء.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 160)));
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> closeScreen(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets('لوحة الترقيم: دفتر العمليات + بحث وفلاتر + زر عملية جديدة', (tester) async {
    await tester.runAsync(seedPlates);
    await pumpScreen(tester, OwnerPlatesScreen(service: service, ownerUid: 'owner-uid'));

    expect(find.byType(OwnerPageHeader), findsOneWidget);
    expect(find.text('لوحة الترقيم'), findsOneWidget);
    // أيقونة الإعدادات ظاهرة في الترويسة.
    expect(find.byIcon(Icons.settings_rounded), findsOneWidget);
    // زر واضح وكبير لإضافة عملية.
    expect(find.textContaining('عملية جديدة'), findsWidgets);
    // البحث والفلاتر.
    expect(find.textContaining('ابحث بالاسم'), findsOneWidget);
    expect(find.text('سيارات'), findsOneWidget);
    expect(find.text('دراجات'), findsOneWidget);
    // بطاقات العمليات مع اللوحة المرسومة.
    expect(find.byType(MoroccanPlateBadge), findsWidgets);
    expect(find.text('أحمد الزهراوي'), findsOneWidget);
    expect(find.textContaining('BJ123456'), findsWidgets);
    expect(find.text('العمليات المسجّلة'), findsOneWidget);
    // لا استمارة داخل الصفحة الرئيسية.
    expect(find.text('نوع المركبة'), findsNothing);
    expect(find.text('كاج بلوغو'), findsNothing);

    await closeScreen(tester);
  });

  testWidgets('استمارة عملية جديدة: أقسام واضحة ومعاينة وعدد اللوحات', (tester) async {
    await tester.runAsync(seedPlates);
    await pumpScreen(tester, OwnerPlatesScreen(service: service, ownerUid: 'owner-uid'));

    await tester.tap(find.textContaining('عملية جديدة').first);
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 140)));
      await tester.pump(const Duration(milliseconds: 80));
    }

    expect(find.text('نوع المركبة'), findsOneWidget);
    expect(find.text('معلومات الزبون'), findsOneWidget);
    expect(find.text('معلومات اللوحة'), findsOneWidget);
    expect(find.byType(MoroccanPlateBadge), findsWidgets);
    expect(find.textContaining('عدد اللوحات: 2'), findsWidgets);

    final scrollable = find
        .descendant(
          of: find.byType(PlateJobFormScreen),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
        find.text('اختيار اللوحة والكاج'), 250,
        scrollable: scrollable);
    await tester.pump();
    expect(find.text('اختيار اللوحة والكاج'), findsOneWidget);
    expect(find.text('بدون كاج'), findsWidgets);
    expect(find.text('مع كاج'), findsWidgets);
    expect(find.byKey(const Key('cage_without')), findsOneWidget);
    expect(find.byKey(const Key('cage_with')), findsOneWidget);

    await tester.scrollUntilVisible(
        find.textContaining('ملخص الاستهلاك من المخزون'), 250,
        scrollable: scrollable);
    await tester.pump();
    expect(find.textContaining('ملخص الاستهلاك من المخزون'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('الحساب والأداءات'), 250, scrollable: scrollable);
    await tester.pump();
    expect(find.text('الحساب والأداءات'), findsOneWidget);

    await closeScreen(tester);
  });

  testWidgets('الاستمارة: ماركة + 5 أرقام + حروف + عمالة تظهر في المعاينة', (tester) async {
    await tester.runAsync(seedPlates);
    await pumpScreen(tester, OwnerPlatesScreen(service: service, ownerUid: 'owner-uid'));

    await tester.tap(find.textContaining('عملية جديدة').first);
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 140)));
      await tester.pump(const Duration(milliseconds: 80));
    }

    // 1) الماركة: القائمة تُفتح والاختيار يظهر.
    await tester.tap(find.byKey(const Key('plate_brand')));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.byKey(const Key('brand_Dacia')), findsOneWidget);
    await tester.tap(find.byKey(const Key('brand_Dacia')));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('Dacia'), findsOneWidget);

    // 2) 5 أرقام فقط: الحروف والرموز والزيادة تُرفض فوراً.
    await tester.enterText(find.byKey(const Key('plate_digits')), '12a3456');
    await tester.pump();
    expect(tester.widget<TextFormField>(find.byKey(const Key('plate_digits'))).controller!.text,
        '12345');
    expect(find.text('12345'), findsWidgets); // في المعاينة

    // 3) الحروف: اختيار عربي ⇒ لاتيني تلقائي.
    await tester.tap(find.byKey(const Key('plate_letters')));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    await tester.tap(find.byKey(const Key('letter_A')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('letter_B')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('letter_C')));
    await tester.pump();
    await tester.tap(find.text('تأكيد'));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 120)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.textContaining('A B C'), findsWidgets);

    // 4) العمالة: حقل مستقل يقبل رقمين فقط.
    await tester.enterText(find.byKey(const Key('plate_prefecture')), '123');
    await tester.pump();
    expect(
      tester.widget<TextFormField>(find.byKey(const Key('plate_prefecture'))).controller!.text,
      '12',
    );
    expect(find.text('12'), findsWidgets);

    await closeScreen(tester);
  });

  testWidgets('السلع: المنتجات هي العنصر البارز وبلا بطاقات أصناف في الرئيسية', (tester) async {
    await tester.runAsync(seedGoods);
    await pumpScreen(tester, OwnerGoodsScreen(service: service, ownerUid: 'owner-uid'));

    expect(find.byType(OwnerPageHeader), findsOneWidget);
    expect(find.text('السلع'), findsWidgets);
    // إعدادات + إدارة الأصناف + جميع الأصناف (تصفية) موجودة.
    expect(find.byIcon(Icons.settings_rounded), findsOneWidget);
    expect(find.textContaining('إدارة الأصناف'), findsWidgets);
    expect(find.textContaining('جميع الأصناف'), findsWidgets);
    // المنتجات ظاهرة مباشرة في الصفحة الرئيسية.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.text('هاتف سامسونغ A55'), findsOneWidget);
    expect(find.text('غسالة أوتوماتيكية'), findsOneWidget);
    expect(find.byType(OwnerSoftButton), findsNWidgets(4));
    // ⛔ لا مجلدات أصناف ولا شجرة في الصفحة الرئيسية.
    expect(find.textContaining('المفاتيح ولوازمها'), findsNothing);
    expect(find.textContaining('الأقفال والحدادة'), findsNothing);
    expect(find.byTooltip('فتح الفروع'), findsNothing);
    expect(find.byTooltip('إغلاق الفروع'), findsNothing);
    await tester.scrollUntilVisible(find.textContaining('إحصائيات المخزون'), 300,
        scrollable: find.byType(Scrollable).first);
    expect(find.textContaining('إحصائيات المخزون'), findsWidgets);

    await closeScreen(tester);
  });

  testWidgets('غير المالك: الصفحتان مقفلتان بلا بيانات', (tester) async {
    await tester.runAsync(seedPlates);
    await pumpScreen(tester, OwnerPlatesScreen(service: service, ownerUid: null));

    expect(find.text('خاصّة بمالك التطبيق'), findsOneWidget);
    expect(find.byType(OwnerPrimaryAction), findsNothing);
    expect(find.byType(MoroccanPlateBadge), findsNothing);

    await closeScreen(tester);
  });

  testWidgets('السلع: ثلاثة أقسام (السلع/الترقيم/الكاج) لنفس المخزون', (tester) async {
    await tester.runAsync(seedGoods);
    await pumpScreen(tester, OwnerGoodsScreen(service: service, ownerUid: 'owner-uid'));

    expect(find.byKey(const Key('goods_section_goods')), findsOneWidget);
    expect(find.byKey(const Key('goods_section_plates')), findsOneWidget);
    expect(find.byKey(const Key('goods_section_cages')), findsOneWidget);

    // الافتراضي «السلع»: المنتجات العامة ظاهرة.
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.text('هاتف سامسونغ A55'), findsOneWidget);

    // التبديل إلى «الترقيم» يعرض منتجات الترقيم فقط (نفس القاعدة).
    await tester.tap(find.byKey(const Key('goods_section_plates')));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('هاتف سامسونغ A55'), findsNothing);

    await tester.tap(find.byKey(const Key('goods_section_cages')));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.byKey(const Key('goods_section_cages')), findsOneWidget);

    // العودة إلى «السلع» تُرجع المنتجات العامة (نفس المخزون).
    await tester.tap(find.byKey(const Key('goods_section_goods')));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.text('هاتف سامسونغ A55'), findsOneWidget);

    await closeScreen(tester);
  });

  testWidgets('السلع: استمارة الترقيم بلا حقل وحدة وبحقول نوع اللوحة والتركيب', (tester) async {
    await tester.runAsync(seedGoods);
    await pumpScreen(tester, OwnerGoodsScreen(service: service, ownerUid: 'owner-uid'));

    await tester.tap(find.byKey(const Key('goods_section_plates')));
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    await tester.scrollUntilVisible(
      find.textContaining('إضافة نوع لوحة'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.textContaining('إضافة نوع لوحة'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 250)));
    await tester.pump(const Duration(milliseconds: 80));

    expect(find.text('نوعية اللوحة'), findsOneWidget);
    expect(find.text('نوع المركبة'), findsOneWidget);
    expect(find.textContaining('ثمن التركيب'), findsOneWidget);
    // ⛔ لا حقل وحدة القياس إطلاقاً.
    expect(find.text('وحدة القياس'), findsNothing);
    expect(find.textContaining('وحدة'), findsNothing);

    await closeScreen(tester);
  });
}
