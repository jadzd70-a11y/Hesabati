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
import 'package:hesabati/ui/owner/plates_screen.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// R55 — تثبيت التصميم المعتمد للصفحتين (المرجع البصري): الترويسة الخضراء،
/// شريط الإحصاءات الواحد، زر الإضافة العريض، لوحة الترقيم المرسومة، شبكة
/// السلع بعمودين مع أزرار تعديل/حذف، والشريط السفلي للملخّص.
///
/// الاختبار يبني الشاشتين على قاعدة حقيقية ببيانات مزروعة ويرفض أي تجاوز
/// تخطيط (RenderFlex overflow) لأنه يُسجَّل كخطأ في الاختبار.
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
    final id = await repo.createJob(const PlateJobDraft(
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
      plateNo: '98765-1',
      quality: PlateQuality.germanLayer,
      total: 1500,
      paid: 800,
    ));
    await repo.addPayment(jobUuid: second, date: '2027-01-09', amount: 700);
    expect(id, isNotEmpty);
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
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('لوحة الترقيم: العناصر الأساسية للتصميم المعتمد ظاهرة', (tester) async {
    await seedPlates();
    await pumpScreen(tester, OwnerPlatesScreen(service: service, ownerUid: 'owner-uid'));

    // الترويسة
    expect(find.byType(OwnerPageHeader), findsOneWidget);
    expect(find.text('لوحة ترقيم السيارات'), findsOneWidget);
    // شريط الإحصاءات الأربعة
    expect(find.byType(OwnerStatsStrip), findsOneWidget);
    expect(find.text('عدد العمليات'), findsOneWidget);
    expect(find.text('المجموع الكلي'), findsOneWidget);
    expect(find.text('المقبوض'), findsOneWidget);
    expect(find.text('المتبقي'), findsOneWidget);
    // زر الإضافة العريض
    expect(find.byType(OwnerPrimaryAction), findsOneWidget);
    expect(find.text('إضافة عملية جديدة'), findsOneWidget);
    // بطاقات العمليات: لوحة مرسومة + زبون + CIN + الجودة + الحالة
    expect(find.byType(MoroccanPlateBadge), findsNWidgets(2));
    expect(find.text('12345'), findsOneWidget);
    expect(find.text('أحمد الزهراوي'), findsOneWidget);
    expect(find.text('BJ123456'), findsOneWidget);
    expect(find.textContaining('طبع قشر فرنسية'), findsWidgets);
    expect(find.text('مدفوع بالكامل'), findsWidgets);
    // شريط الملخّص
    expect(find.byType(OwnerSummaryBar), findsOneWidget);
    expect(find.textContaining('إجمالي العمليات: 2'), findsOneWidget);
  });

  testWidgets('السلع: شبكة بعمودين + أزرار تعديل/حذف + ملخّص', (tester) async {
    await seedGoods();
    await pumpScreen(tester, OwnerGoodsScreen(service: service, ownerUid: 'owner-uid'));

    expect(find.byType(OwnerPageHeader), findsOneWidget);
    expect(find.text('السلع'), findsWidgets);
    expect(find.text('هاتف سامسونغ A55'), findsOneWidget);
    expect(find.text('غسالة أوتوماتيكية'), findsOneWidget);
    expect(find.text('5,500.00 DH'), findsOneWidget);
    // حالة المخزون: متوفر + منخفض
    expect(find.text('متوفر'), findsWidgets);
    expect(find.text('مخزون منخفض'), findsWidgets);
    // أزرار البطاقة
    expect(find.byType(OwnerSoftButton), findsNWidgets(4));
    expect(find.text('تعديل'), findsNWidgets(2));
    expect(find.text('حذف'), findsNWidgets(2));
    // الفلاتر
    expect(find.byType(OwnerChip), findsWidgets);
    expect(find.text('الكل'), findsWidgets);
    // الملخّص
    expect(find.byType(OwnerSummaryBar), findsOneWidget);
    expect(find.textContaining('إجمالي السلع: 2'), findsOneWidget);
  });

  testWidgets('غير المالك: الصفحتان مقفلتان بلا بيانات', (tester) async {
    await seedPlates();
    await pumpScreen(tester, OwnerPlatesScreen(service: service, ownerUid: null));
    expect(find.text('خاصّة بمالك التطبيق'), findsOneWidget);
    expect(find.byType(OwnerPrimaryAction), findsNothing);
    expect(find.byType(MoroccanPlateBadge), findsNothing);
  });
}
