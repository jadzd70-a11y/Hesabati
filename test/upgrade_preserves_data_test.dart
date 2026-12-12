import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:hesabati/data/app_database.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/data/backup_repository.dart';
import 'package:hesabati/data/ledger_repository.dart';
import 'package:hesabati/data/shop_repository.dart';
import 'package:hesabati/sync/op_log.dart';
import 'package:hesabati/sync/op_recorder.dart';

/// مرحلة A — اختبارات «تثبيت التحديث فوق التثبيت يحافظ على كل البيانات»
///
/// تحاكي هذه الاختبارات دورة التحديث الكاملة في عزلة تامة:
///   1) بناء قاعدة ببيانات حقيقية لكل أنواع الجداول في «النسخة القديمة».
///   2) إغلاق الاتصالات كلياً (لحظة تثبيت النسخة الجديدة).
///   3) فتح نفس الملفات بكود الإصدار الجديد (fresh instances).
///   4) التحقق حرفياً من بقاء كل صف وكل قيمة وكل سجل.
///
/// ولا تلمس هذه الاختبارات أي بيانات للمستخدم أو للتطبيق المثبت — مجلد مؤقت فقط.
void main() {
  late Directory tmp;
  late Directory dataDir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('hesabati_upgrade_');
    dataDir = Directory(p.join(tmp.path, 'databases'));
    await dataDir.create(recursive: true);
  });

  tearDown(() async {
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  /// بذر قاعدة «النسخة القديمة» بكل أنواع البيانات عبر الواجهات العامة للتطبيق
  Future<({int accountId, String ledgerPath})> seedPopulatedInstall(String name, String phone, String pin) async {
    final auth = AuthRepository(dataDir.path);
    final reg = await auth.register(name: name, phone: phone, pin: pin);
    expect(reg.ok, isTrue, reason: 'تعذر تسجيل الحساب التجريبي: ${reg.errorCode}');
    final account = reg.account!;
    final ledgerPath = auth.ledgerPathFor(account.id);

    final service = DatabaseService(ledgerPath);
    final shop = ShopRepository(service);
    final ledger = LedgerRepository(service);

    // دفتر المحل
    await shop.saveDay(date: '2026-11-15', lacisToday: 6000, worker: 150, dailyProfit: 1400);
    await shop.addExpense('2026-11-15', 275.5, 'قهوة للعمال');
    await shop.addGoods('2026-11-15', 1200, 'سلع خضار');

    // دفتر البيت
    await ledger.addHomeOtherIncome('2026-11-15', 350, 'دخل إضافي');
    await ledger.addHomeExpense('2026-11-15', 120, 'كراء');
    await ledger.addHomePurchase('2026-11-16', 210, 'مشتريات بيت');
    await ledger.addHomeGoods('2026-11-16', 95, 'سلع بيت');

    // الأرصدة الافتتاحية والمدخرات والبنك والمعلق
    await ledger.setOpening('shop', 10000);
    await ledger.setOpening('home', 3000);
    await ledger.setOpening('bank', 500);
    await ledger.setOpening('savings', 1500);
    await ledger.setOpeningStartDate('2026-11-01');
    await ledger.bankDeposit(date: '2026-11-15', amount: 500, note: 'إيداع بنك');
    await ledger.savingsDeposit(date: '2026-11-16', amount: 300, note: 'ادخار الشهر');
    await ledger.savingsWithdraw(date: '2026-11-17', amount: 100, note: 'سحب جزئي');
    await ledger.pendingAdd(date: '2026-11-16', amount: 180, note: 'معلق عند الزبون');
    await ledger.pendingSettle(date: '2026-11-17', amount: 80, note: 'تسوية جزئية');

    await service.close();
    await auth.close();
    return (accountId: account.id, ledgerPath: ledgerPath);
  }

  /// لقطة لكل الجداول الـ 11 + عدّ السجلات + القيم الحرجة
  Future<Map<String, dynamic>> snapshot(DatabaseService service) async {
    final db = await service.database;
    Future<int> count(String table) async {
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $table');
      return (rows.first['c'] as num).toInt();
    }

    Future<double> sum(String table, String col) async {
      final rows = await db.rawQuery('SELECT COALESCE(SUM($col), 0) AS s FROM $table');
      return (rows.first['s'] as num).toDouble();
    }

    final snap = <String, dynamic>{};
    for (final table in DatabaseService.ledgerTables) {
      snap['count:$table'] = await count(table);
    }
    snap['sum:shop_expenses.amount'] = await sum('shop_expenses', 'amount');
    snap['sum:shop_goods.amount'] = await sum('shop_goods', 'amount');
    snap['sum:home_income.amount'] = await sum('home_income', 'amount');
    snap['sum:home_expenses.amount'] = await sum('home_expenses', 'amount');
    snap['sum:home_purchases.amount'] = await sum('home_purchases', 'amount');
    snap['sum:home_goods.amount'] = await sum('home_goods', 'amount');
    snap['sum:transfers.amount'] = await sum('transfers', 'amount');
    snap['shop_days:date'] = (await db.query('shop_days', columns: ['date'])).map((r) => r['date']).toList();
    snap['meta:opening_start_date'] =
        (await db.query('meta', columns: ['value'], where: "key = 'opening_start_date'", limit: 1))
            .map((r) => r['value'])
            .toList();
    return snap;
  }

  test('1) تثبيت «التحديث» (إعادة فتح بنفس اللفات في نفس المسار) يبقي كل الجداول والصفوف القيم', () async {
    final seed = await seedPopulatedInstall('أحمد الإدريسي', '0612345678', '1234');

    // لقطة قبل «التحديث» — تحاكى قراءة التطبيق القديم للبيانات
    final beforeService = DatabaseService(seed.ledgerPath);
    final beforeLedger = LedgerRepository(beforeService);
    final before = await snapshot(beforeService);
    final beforeShop = ShopRepository(beforeService);
    final beforeBalances = (
      shop: await beforeShop.shopBalance(),
      home: await beforeLedger.homeBalance(),
      bank: await beforeLedger.bankBalance(),
      savings: await beforeLedger.savingsBalance(),
      pending: await beforeLedger.pendingBalance(),
      openings: await beforeLedger.allOpenings(),
    );
    final auditBefore = (await beforeService.database).rawQuery('SELECT COUNT(*) AS c FROM audit_log').then((r) => (r.first['c'] as num).toInt());
    await beforeService.close();

    // «تثبيت النسخة الجديدة فوق المثبّت» يحدث على مرحلتين متتاليتين، كما في الواقع:
    // (أ) جلسة تسجيل دخول فعّالة قبل التحديث — بعد إعادة فتح جديد (محاكاة إقلاع ما بعد التحديث) تبقى كما هي
    final authLogin = AuthRepository(dataDir.path);
    final badLogin = await authLogin.login(phone: '0612345678', pin: '9999');
    expect(badLogin.ok, isFalse);
    final goodLogin = await authLogin.login(phone: '0612345678', pin: '1234');
    expect(goodLogin.ok, isTrue);
    expect(await authLogin.sessionUserId(), seed.accountId);
    await authLogin.close(); // «قتل» التطبيق كما يفعل التحديث الحقيقي

    final auth2 = AuthRepository(dataDir.path);
    expect(await auth2.sessionUserId(), seed.accountId,
        reason: 'جلسة تسجيل الدخول اندثرت أثناء التحديث');

    final afterService = DatabaseService(auth2.ledgerPathFor(seed.accountId));
    final afterLedger = LedgerRepository(afterService);
    final after = await snapshot(afterService);

    // 1) كل الصفوف موجودة حرفياً (عددها ومجموعها) — جمع أي اختلافات في رسالة قصيرة تصلح لحدود سجلات CI
    final diffs = <String>[];
    for (final table in DatabaseService.ledgerTables) {
      if (after['count:$table'] != before['count:$table']) {
        diffs.add('$table:c ${before['count:$table']}->${after['count:$table']}');
      }
    }
    for (final key in before.keys.where((k) => k.startsWith('sum:'))) {
      if (after[key] != before[key]) {
        diffs.add('${key.substring(4)}:sum ${before[key]}->${after[key]}');
      }
    }
    if (after['shop_days:date'].toString() != before['shop_days:date'].toString()) {
      diffs.add('shop_days:date ${before['shop_days:date']}->${after['shop_days:date']}');
    }
    if (after['meta:opening_start_date'].toString() != before['meta:opening_start_date'].toString()) {
      diffs.add('meta:opening_start_date ${before['meta:opening_start_date']}->${after['meta:opening_start_date']}');
    }

    // 2) كل الأرصدة والقيم الحرجة متطابقة
    final afterShop = ShopRepository(afterService);
    final afterOpenings = await afterLedger.allOpenings();
    Future<void> chk(String label, Future<num> Function() value, num expected) async {
      try {
        final actual = await value();
        if (actual != expected) diffs.add('$label: $expected->$actual');
      } catch (e) {
        diffs.add('$label:ERR ${e is HesabatiException ? e.message : e.toString().substring(0, 60)}');
      }
    }
    await chk('shopBalance', () => afterShop.shopBalance(), beforeBalances.shop);
    await chk('homeBalance', () => afterLedger.homeBalance(), beforeBalances.home);
    await chk('bankBalance', () => afterLedger.bankBalance(), beforeBalances.bank);
    await chk('savingsBalance', () => afterLedger.savingsBalance(), beforeBalances.savings);
    await chk('pendingBalance', () => afterLedger.pendingBalance(), beforeBalances.pending);
    if (afterOpenings.shop != beforeBalances.openings.shop) diffs.add('open.shop ${beforeBalances.openings.shop}->${afterOpenings.shop}');
    if (afterOpenings.home != beforeBalances.openings.home) diffs.add('open.home ${beforeBalances.openings.home}->${afterOpenings.home}');
    if (afterOpenings.bank != beforeBalances.openings.bank) diffs.add('open.bank ${beforeBalances.openings.bank}->${afterOpenings.bank}');
    if (afterOpenings.savings != beforeBalances.openings.savings) diffs.add('open.savings ${beforeBalances.openings.savings}->${afterOpenings.savings}');
    if (afterOpenings.startDate != beforeBalances.openings.startDate) diffs.add('open.start ${beforeBalances.openings.startDate}->${afterOpenings.startDate}');

    // 3) سجل التدقيق (audit_log) لم يُمسّ ولا صُفّر
    final auditAfter = (await afterService.database).rawQuery('SELECT COUNT(*) AS c FROM audit_log').then((r) => (r.first['c'] as num).toInt());
    final auditCountBefore = await auditBefore;
    if (await auditAfter != auditCountBefore) diffs.add('audit_log: $auditCountBefore->${await auditAfter}');

    if (diffs.isNotEmpty) {
      fail('DATA CHANGED AFTER UPDATE-SIMULATION: ${diffs.join(' | ')}');
    }

    await afterService.close();
    await auth2.close();
  });

  test('2) تكرّر الفتح مراراً (محاكاة عدة تشغيلات أثناء الترقية) لا يغيّر أي بيان', () async {
    final seed = await seedPopulatedInstall('فاطمة الزهراء', '0622223334', '4321');

    for (var i = 0; i < 3; i++) {
      final service = DatabaseService(seed.ledgerPath);
      final ledger = LedgerRepository(service);
      final shopBefore = await ShopRepository(service).shopBalance();
      final homeBefore = await ledger.homeBalance();
      expect(await ledger.savingsBalance(), greaterThanOrEqualTo(0));
      expect(shopBefore, greaterThan(0));
      expect(homeBefore, greaterThan(0));
      await service.close();
    }

    final service = DatabaseService(seed.ledgerPath);
    final snap = await snapshot(service);
    expect(snap['count:shop_days'], 1);
    expect(snap['count:shop_expenses'], 1);
    expect(snap['count:shop_goods'], 1);
    expect(snap['count:home_income'], 1); // دخل إضافي لدفتر البيت
    expect(snap['count:home_expenses'], 1);
    expect(snap['count:home_purchases'], 1);
    expect(snap['count:home_goods'], 1);
    expect(snap['count:openings'], 4);
    expect(snap['count:transfers'], greaterThanOrEqualTo(4));
    expect(snap['sum:shop_expenses.amount'], 275.5);
    expect(snap['meta:opening_start_date'], ['2026-11-01']);
    await service.close();
  });

  test('3) فشل «نقل/استبدال» القاعدة أثناء التحديث يبقي البيانات الأصلية سليمة 100%', () async {
    final seed = await seedPopulatedInstall('سارة بنعمر', '0633334445', '5678');

    final live = DatabaseService(seed.ledgerPath);
    final liveLedger = LedgerRepository(live);
    final before = await snapshot(live);
    final beforeHome = await liveLedger.homeBalance();

    // (أ) ملف SQLite صالح لكنه ليس دفتر حساباتي (مثلاً قاعدة حسابات فقط) يجب أن يُرفض بلا أي أثر على القاعدة الحية
    final foreignDir = Directory(p.join(tmp.path, 'foreign'))..createSync(recursive: true);
    final foreignPath = p.join(foreignDir.path, 'foreign.db');
    final foreign = await openDatabase(foreignPath, version: 1, onCreate: (db, _) async {
      await db.execute('CREATE TABLE accounts (id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT NOT NULL, phone TEXT NOT NULL UNIQUE, pin_hash TEXT NOT NULL, salt TEXT NOT NULL, fail_count INTEGER NOT NULL DEFAULT 0, locked_until TEXT, created_at TEXT NOT NULL)');
    });
    await foreign.close();
    await expectLater(
      live.replaceWithFile(foreignPath),
      throwsA(isA<HesabatiException>()),
      reason: 'يجب رفض ملف غريب قبل لمس القاعدة الحية',
    );
    final afterReject = await snapshot(live);
    expect(afterReject.keys.map((k) => '$k=${afterReject[k]}').toSet(),
        before.keys.map((k) => '$k=${before[k]}').toSet());
    expect(await liveLedger.homeBalance(), beforeHome);

    // (ب) ملف مقصوص/تالف (نصف ملف SQLite) يجب أن يُرفض أيضاً، والبيانات الأصلية تبقى
    final corruptPath = p.join(tmp.path, 'corrupt.db');
    final whole = await File(seed.ledgerPath).readAsBytes();
    await File(corruptPath).writeAsBytes(whole.sublist(0, 200), flush: true);
    await expectLater(
      live.replaceWithFile(corruptPath),
      throwsA(isA<HesabatiException>()),
      reason: 'يجب رفض ملف تالف قبل لمس القاعدة الحية',
    );
    final afterCorrupt = await snapshot(live);
    expect(afterCorrupt['count:shop_days'], before['count:shop_days']);
    expect(afterCorrupt['sum:transfers.amount'], before['sum:transfers.amount']);
    expect(await liveLedger.homeBalance(), beforeHome);

    // (ج) الاسترجاع من نسخة احتياطية فاسدة يفشل بأمان عبر مسار النسخة الاحتياطية نفسه،
    // وأن النسخة الحيّة (التي دخلها المستخدم بعد «التحديث») تبقى كما هي
    final backup = BackupRepository(live);
    final bogusJson = File(p.join(tmp.path, 'bogus.json'));
    await bogusJson.writeAsString('{"app":"hesabati","version":1,"tables":{"shop_days":[{"date":"2026-11-15","lacis":"ليس رقماً"}]}}', flush: true);
    await expectLater(
      backup.restoreFromFile(bogusJson.path, safetyDir: p.join(tmp.path, 'safety')),
      throwsA(anything),
      reason: 'نسخة JSON فاسدة يجب أن تفشل وتعود للنسخة الأصلية',
    );
    final afterRollback = await snapshot(live);
    expect(afterRollback['count:shop_days'], before['count:shop_days']);
    expect(afterRollback['sum:home_expenses.amount'], before['sum:home_expenses.amount']);
    expect(await liveLedger.homeBalance(), beforeHome);

    await live.close();
  });

  test('تحديث التطبيق: رابط الحساب السحابي والعمليات غير المرفوعة تبقى بعد إعادة الفتح',
      () async {
    final seed =
        await seedPopulatedInstall('سعاد بناني', '0622222222', '4321');

    // الجهاز مربوط بحساب سحابي برقم الهاتف، وفيه عملية لم تُرفع بعد (بلا إنترنت).
    final auth = AuthRepository(dataDir.path);
    final account = await auth.findByPhone('0622222222');
    expect(account, isNotNull);
    await auth.bindCloudLink(
      accountId: account!.id,
      cloudUserId: 'cloud-user-upgrade-1',
      cloudLoginEmail: 'p212622222222@phone.hesabati.app',
    );

    final service = DatabaseService(seed.ledgerPath);
    final db = await service.database;
    await OpRecorder().record(
      db,
      entity: 'shop_days',
      entityKey: '2026-12-01',
      type: OpType.insert,
      after: <String, Object?>{
        'date': '2026-12-01',
        'lacis': 100.0,
        'worker': 0.0,
        'daily_profit': 100.0,
        'created_at': '2026-12-01T08:00:00Z',
        'updated_at': '2026-12-01T08:00:00Z',
      },
    );
    final pendingBefore = await const OpLog().pendingCount(db);
    expect(pendingBefore, greaterThan(0),
        reason: 'العمليات المعلّقة لم تُسجّل أبداً');
    await service.close();
    await auth.close();

    // «تحديث التطبيق»: كل الاتصالات أُغلقت ثم فُتحت من جديد بنفس المسارات.
    final auth2 = AuthRepository(dataDir.path);
    final account2 = await auth2.findByPhone('0622222222');
    expect(account2, isNotNull, reason: 'الحساب المحلي اختفى بعد التحديث');
    expect(await auth2.sessionUserId(), seed.accountId,
        reason: 'الجلسة المحلية لم تصمد');

    final link = await auth2.cloudLink(account2!.id);
    expect(link, isNotNull, reason: 'رابط الحساب السحابي فُقد — سيطلب الدخول من جديد');
    expect(link!['cloud_user_id'], 'cloud-user-upgrade-1');
    expect(link['cloud_login_email'], 'p212622222222@phone.hesabati.app');

    final service2 = DatabaseService(auth2.ledgerPathFor(account2.id));
    final db2 = await service2.database;
    expect(await const OpLog().pendingCount(db2), pendingBefore,
        reason: 'العمليات غير المرفوعة ضاعت أثناء التحديث');

    final after = await snapshot(service2);
    expect(after['count:shop_days'], 1,
        reason: 'عمليات الدفتر تغيّرت بعد التحديث');
    expect(after['sum:home_expenses.amount'], 120.0);

    await service2.close();
    await auth2.close();
  });
}
