import 'package:sqflite/sqflite.dart';

import '../core/formatters.dart';
import '../services/profit_calculator.dart';
import 'app_database.dart';
import 'ledger_repository.dart';
import 'shop_repository.dart';

/// تصنيف العملية المالي لتمييز المدخول الحقيقي عن المصروف وعن التحويل الداخلي
enum ReportOpCategory { income, expense, transfer }

/// قيد عملية موحّد لسجل العمليات الشامل في صفحة التقارير (بدون أي تكرار)
class ReportOperationItem {
  final int? id;
  final String sourceTable;
  final String transferKind;
  final String date;
  final String createdAt;
  final String primarySection; // 'shop' | 'home' | 'bank' | 'savings'
  final Set<String> relatedSections; // لفلترة كل قسم بدقة دون مضاعفة السجل العام
  final ReportOpCategory category;
  final String typeAr;
  final String typeFr;
  final String? routeAr;
  final String? routeFr;
  final double amount;
  final String? note;
  final bool editable;

  const ReportOperationItem({
    required this.id,
    required this.sourceTable,
    this.transferKind = '',
    required this.date,
    required this.createdAt,
    required this.primarySection,
    required this.relatedSections,
    required this.category,
    required this.typeAr,
    required this.typeFr,
    this.routeAr,
    this.routeFr,
    required this.amount,
    this.note,
    this.editable = true,
  });

  bool get isTransfer => category == ReportOpCategory.transfer || routeAr != null;
}

/// عمود بيانات في الرسم البياني المالي المقارن
class ReportChartBucket {
  final String label;
  final String fromIso;
  final String toIso;
  final double incomes;
  final double expenses;
  final double net;
  final bool isHighlighted;

  const ReportChartBucket({
    required this.label,
    required this.fromIso,
    required this.toIso,
    required this.incomes,
    required this.expenses,
    required this.net,
    this.isHighlighted = false,
  });
}

/// تقرير المحل للفترة — مطابق تماماً لمعادلة دفتر المحل المعتمدة
class ShopReport {
  final int daysCount;
  final double lacisTotal;
  final double lastLacisInPeriod;
  final double prevLacisAtStart;
  final double workerTotal;
  final double expensesTotal;
  final double goodsTotal;
  final double dailyProfitTotal;
  final double netTotal;
  final double shopBalanceNow;

  const ShopReport({
    required this.daysCount,
    required this.lacisTotal,
    this.lastLacisInPeriod = 0,
    this.prevLacisAtStart = 0,
    required this.workerTotal,
    required this.expensesTotal,
    required this.goodsTotal,
    required this.dailyProfitTotal,
    required this.netTotal,
    this.shopBalanceNow = 0,
  });

  double get totalOutflows => workerTotal + expensesTotal + goodsTotal;

  /// المبيعات والمداخيل المحققة في المحل خلال الفترة (مطابقة لمعادلة المحل المعتمدة دون مضاعفة المصاريف)
  double get salesAndIncomes => netTotal > 0 ? netTotal : 0.0;

  /// للتوافق الخلفي مع أي استدعاء سابق
  double get grossIncome => netTotal + totalOutflows;
}

class HomeReport {
  final double fromShop;
  final double otherIncome;
  final double expenses;
  final double bankExpenses;
  final double purchases;
  final double goods;
  final double deposits;
  final double withdrawals;
  final double savingsIn;
  final double savingsOut;

  const HomeReport({
    required this.fromShop,
    required this.otherIncome,
    required this.expenses,
    this.bankExpenses = 0,
    required this.purchases,
    this.goods = 0,
    required this.deposits,
    required this.withdrawals,
    required this.savingsIn,
    required this.savingsOut,
  });

  double get totalIncome => fromShop + otherIncome;
  double get totalOutflows => expenses + bankExpenses + purchases + goods;
  double get netFlow => totalIncome - totalOutflows;
}

class BankReport {
  final double deposits;
  final double withdrawals;
  final double withdrawToHome;
  final double withdrawToGoods;
  final double withdrawToExpenses;
  final double settlements;
  final double pendingAdded;
  final double pendingNow;

  const BankReport({
    required this.deposits,
    required this.withdrawals,
    this.withdrawToHome = 0,
    this.withdrawToGoods = 0,
    this.withdrawToExpenses = 0,
    required this.settlements,
    required this.pendingAdded,
    required this.pendingNow,
  });

  double get totalInflows => deposits + settlements;
  double get netFlow => totalInflows - withdrawals;
}

class SavingsReport {
  final double deposits;
  final double withdrawals;
  final double balanceNow;

  const SavingsReport({
    required this.deposits,
    required this.withdrawals,
    required this.balanceNow,
  });

  double get netPeriodMove => deposits - withdrawals;
}

/// الحزمة الكاملة للتقرير المالي الشامل — أرصدة حقيقية + ملخص بدون تكرار التحويلات + رسم بياني + سجل كامل
class ComprehensiveReportBundle {
  final String fromIso;
  final String toIso;
  final ShopReport shop;
  final HomeReport home;
  final BankReport bank;
  final SavingsReport savings;

  final double shopBalanceNow;
  final double homeBalanceNow;
  final double bankBalanceNow;
  final double savingsBalanceNow;

  final List<ReportChartBucket> chartBuckets;
  final List<ReportOperationItem> operations;

  const ComprehensiveReportBundle({
    required this.fromIso,
    required this.toIso,
    required this.shop,
    required this.home,
    required this.bank,
    required this.savings,
    required this.shopBalanceNow,
    required this.homeBalanceNow,
    required this.bankBalanceNow,
    required this.savingsBalanceNow,
    required this.chartBuckets,
    required this.operations,
  });

  /// مجموع الأموال والأرصدة الحالية الحقيقية دون أي تكرار للتحويلات الداخلية
  double get totalCurrentWealth =>
      shopBalanceNow + homeBalanceNow + bankBalanceNow + savingsBalanceNow;

  /// مجموع المداخيل الحقيقية للفترة (عائدات المحل + مداخيل البيت الخارجية فقط، دون احتساب التحويلات الداخلية)
  double get totalRealIncomes =>
      (shop.netTotal > 0 ? shop.netTotal : 0.0) + home.otherIncome;

  /// مجموع المصاريف الفعلية للفترة (المحل + البيت، دون مضاعفة السحوبات البنكية المباشرة للمصاريف/السلع)
  double get totalRealExpenses => shop.totalOutflows + home.totalOutflows;

  /// صافي الربح العام للفترة (مجموع المداخيل الفعلية − مجموع المصاريف الفعلية، مع بقاء صافي ربح المحل داخل تقرير المحل مطابقاً لدفتر المحل)
  double get netProfitOverall => totalRealIncomes - totalRealExpenses;
}

/// مستودع التقارير المالية الشاملة — جميع البيانات من قاعدة SQLite الحقيقية حصراً
class ReportsRepository {
  final DatabaseService _service;
  ReportsRepository(this._service);

  Future<double> _sum(
    DatabaseExecutor db,
    String table,
    String from,
    String to, {
    String? kind,
  }) async {
    final where = kind == null ? 'date BETWEEN ? AND ?' : 'kind = ? AND date BETWEEN ? AND ?';
    final args = kind == null ? [from, to] : [kind, from, to];
    final rows = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS s FROM $table WHERE $where',
      args,
    );
    return (rows.first['s'] as num).toDouble();
  }

  /// بناء سلسلة صافي ربح المحل اليومي بدقة على كامل قاعدة البيانات لضمان مطابقة `prevLacis` 100%
  Future<_ShopTimeline> _computeShopTimeline(DatabaseExecutor db) async {
    final opRows = await db.query('openings', columns: ['amount'], where: "box = 'shop'", limit: 1);
    final shopOpening = opRows.isEmpty ? 0.0 : (opRows.first['amount'] as num).toDouble();

    final allDays = await db.query('shop_days', orderBy: 'date ASC');
    final expByDateRows = await db.rawQuery(
      'SELECT date, COALESCE(SUM(amount), 0) AS s FROM shop_expenses GROUP BY date',
    );
    final goodsByDateRows = await db.rawQuery(
      'SELECT date, COALESCE(SUM(amount), 0) AS s FROM shop_goods GROUP BY date',
    );

    final expByDate = <String, double>{
      for (final r in expByDateRows) r['date'] as String: (r['s'] as num).toDouble(),
    };
    final goodsByDate = <String, double>{
      for (final r in goodsByDateRows) r['date'] as String: (r['s'] as num).toDouble(),
    };

    final dayEntries = <String, _ShopDayCalc>{};
    double prevLacis = shopOpening;
    for (final row in allDays) {
      final date = row['date'] as String;
      final lacis = (row['lacis'] as num).toDouble();
      final worker = (row['worker'] as num).toDouble();
      final profit = (row['daily_profit'] as num).toDouble();
      final exp = expByDate[date] ?? 0.0;
      final goods = goodsByDate[date] ?? 0.0;
      final net = ProfitCalculator.netProfit(
        lacisToday: lacis,
        worker: worker,
        expensesTotal: exp,
        goodsTotal: goods,
        dailyProfit: profit,
        prevLacis: prevLacis,
      );
      dayEntries[date] = _ShopDayCalc(
        date: date,
        lacis: lacis,
        prevLacis: prevLacis,
        worker: worker,
        cashToday: profit,
        expenses: exp,
        goods: goods,
        net: net,
      );
      prevLacis = lacis;
    }

    final shopBalanceNow = allDays.isEmpty ? shopOpening : (allDays.last['lacis'] as num).toDouble();
    return _ShopTimeline(
      shopOpening: shopOpening,
      shopBalanceNow: shopBalanceNow,
      savedDays: dayEntries,
      expByDate: expByDate,
      goodsByDate: goodsByDate,
    );
  }

  double _shopNetInRange(_ShopTimeline timeline, String from, String to) {
    final matchingSaved = timeline.savedDays.values
        .where((d) => d.date.compareTo(from) >= 0 && d.date.compareTo(to) <= 0)
        .toList();

    if (matchingSaved.isEmpty && from == to) {
      final exp = timeline.expByDate[from] ?? 0.0;
      final goods = timeline.goodsByDate[from] ?? 0.0;
      if (exp == 0 && goods == 0) return 0.0;
      double prev = timeline.shopOpening;
      for (final d in timeline.savedDays.values) {
        if (d.date.compareTo(from) < 0) {
          prev = d.lacis;
        } else {
          break;
        }
      }
      return ProfitCalculator.netProfit(
        lacisToday: 0,
        worker: 0,
        expensesTotal: exp,
        goodsTotal: goods,
        dailyProfit: 0,
        prevLacis: prev,
      );
    }

    double netSum = 0.0;
    for (final d in matchingSaved) {
      netSum += d.net;
    }
    // إضافة أي مصروفات/سلع في تواريخ ضمن النطاق لم يُحفظ لها سطر في shop_days بعد
    for (final entry in timeline.expByDate.entries) {
      if (entry.key.compareTo(from) >= 0 &&
          entry.key.compareTo(to) <= 0 &&
          !timeline.savedDays.containsKey(entry.key)) {
        netSum += entry.value;
      }
    }
    for (final entry in timeline.goodsByDate.entries) {
      if (entry.key.compareTo(from) >= 0 &&
          entry.key.compareTo(to) <= 0 &&
          !timeline.savedDays.containsKey(entry.key)) {
        netSum += entry.value;
      }
    }
    return netSum;
  }

  Future<ShopReport> shopReport(String from, String to) async {
    final db = await _service.database;
    final days = await db.rawQuery(
      '''SELECT COUNT(*) AS c,
                COALESCE(SUM(lacis), 0) AS lacis,
                COALESCE(SUM(worker), 0) AS worker,
                COALESCE(SUM(daily_profit), 0) AS profit
         FROM shop_days WHERE date BETWEEN ? AND ?''',
      [from, to],
    );
    final day = days.first;
    final daysCount = (day['c'] as num).toInt();
    final lacisTotal = (day['lacis'] as num).toDouble();
    final workerTotal = (day['worker'] as num).toDouble();
    final dailyProfitTotal = (day['profit'] as num).toDouble();
    final expensesTotal = await _sum(db, 'shop_expenses', from, to);
    final goodsTotal = await _sum(db, 'shop_goods', from, to);

    final timeline = await _computeShopTimeline(db);
    final matchingSaved = timeline.savedDays.values
        .where((d) => d.date.compareTo(from) >= 0 && d.date.compareTo(to) <= 0)
        .toList();

    double prevLacisAtStart = timeline.shopOpening;
    for (final d in timeline.savedDays.values) {
      if (d.date.compareTo(from) < 0) {
        prevLacisAtStart = d.lacis;
      } else {
        break;
      }
    }

    final lastLacisInPeriod = matchingSaved.isEmpty ? 0.0 : matchingSaved.last.lacis;

    final double netTotal;
    if (from == to) {
      // ليوم واحد (مثل تقرير اليوم): يطابق ShopRepository.getDay(from) بنسبة 100%
      final shopRepo = ShopRepository(_service);
      final dayView = await shopRepo.getDay(from);
      netTotal = dayView.net;
    } else {
      netTotal = _shopNetInRange(timeline, from, to);
    }

    return ShopReport(
      daysCount: daysCount,
      lacisTotal: lacisTotal,
      lastLacisInPeriod: lastLacisInPeriod,
      prevLacisAtStart: prevLacisAtStart,
      workerTotal: workerTotal,
      expensesTotal: expensesTotal,
      goodsTotal: goodsTotal,
      dailyProfitTotal: dailyProfitTotal,
      netTotal: netTotal,
      shopBalanceNow: timeline.shopBalanceNow,
    );
  }

  Future<HomeReport> homeReport(String from, String to) async {
    final db = await _service.database;
    final homeGoodsCash = await _sum(db, 'home_goods', from, to);
    final bankGoods = await _sum(db, 'transfers', from, to, kind: 'bank_to_goods');
    final bankExpenses = await _sum(db, 'transfers', from, to, kind: 'bank_to_expenses');
    return HomeReport(
      fromShop: await _sum(db, 'transfers', from, to, kind: 'shop_to_home'),
      otherIncome: await _sum(db, 'home_income', from, to),
      expenses: await _sum(db, 'home_expenses', from, to),
      bankExpenses: bankExpenses,
      purchases: await _sum(db, 'home_purchases', from, to),
      goods: homeGoodsCash + bankGoods,
      deposits: await _sum(db, 'transfers', from, to, kind: 'home_to_bank'),
      withdrawals: await _sum(db, 'transfers', from, to, kind: 'bank_to_home'),
      savingsIn: await _sum(db, 'transfers', from, to, kind: 'home_to_savings'),
      savingsOut: await _sum(db, 'transfers', from, to, kind: 'savings_to_home'),
    );
  }

  Future<BankReport> bankReport(String from, String to) async {
    final db = await _service.database;
    final ledger = LedgerRepository(_service);
    final toHome = await _sum(db, 'transfers', from, to, kind: 'bank_to_home');
    final toGoods = await _sum(db, 'transfers', from, to, kind: 'bank_to_goods');
    final toExpenses = await _sum(db, 'transfers', from, to, kind: 'bank_to_expenses');
    return BankReport(
      deposits: await _sum(db, 'transfers', from, to, kind: 'home_to_bank'),
      withdrawals: toHome + toGoods + toExpenses,
      withdrawToHome: toHome,
      withdrawToGoods: toGoods,
      withdrawToExpenses: toExpenses,
      settlements: await _sum(db, 'transfers', from, to, kind: 'pending_settle'),
      pendingAdded: await _sum(db, 'transfers', from, to, kind: 'pending_in'),
      pendingNow: await ledger.pendingBalance(),
    );
  }

  Future<SavingsReport> savingsReport(String from, String to) async {
    final db = await _service.database;
    final ledger = LedgerRepository(_service);
    return SavingsReport(
      deposits: await _sum(db, 'transfers', from, to, kind: 'home_to_savings'),
      withdrawals: await _sum(db, 'transfers', from, to, kind: 'savings_to_home'),
      balanceNow: await ledger.savingsBalance(),
    );
  }

  /// تحميل الحزمة الكاملة للتقارير الشاملة في استدعاء موحّد
  Future<ComprehensiveReportBundle> loadComprehensive({
    required DateTime fromDate,
    required DateTime toDate,
    required String periodKind,
  }) async {
    final fromIso = isoDate(fromDate);
    final toIso = isoDate(toDate);

    final shopRepo = ShopRepository(_service);
    final ledgerRepo = LedgerRepository(_service);

    final shop = await shopReport(fromIso, toIso);
    final home = await homeReport(fromIso, toIso);
    final bank = await bankReport(fromIso, toIso);
    final savings = await savingsReport(fromIso, toIso);

    final shopNow = await shopRepo.shopBalance();
    final homeNow = await ledgerRepo.homeBalance();
    final bankNow = await ledgerRepo.bankBalance();
    final savingsNow = savings.balanceNow;

    final chartBuckets = await buildChartSeries(
      fromDate: fromDate,
      toDate: toDate,
      periodKind: periodKind,
    );
    final operations = await operationsInPeriod(fromIso, toIso);

    return ComprehensiveReportBundle(
      fromIso: fromIso,
      toIso: toIso,
      shop: shop,
      home: home,
      bank: bank,
      savings: savings,
      shopBalanceNow: shopNow,
      homeBalanceNow: homeNow,
      bankBalanceNow: bankNow,
      savingsBalanceNow: savingsNow,
      chartBuckets: chartBuckets,
      operations: operations,
    );
  }

  /// بناء أعمدة الرسم البياني المالي المقارن (المداخيل مقابل المصاريف) حسب الفترة المختارة
  Future<List<ReportChartBucket>> buildChartSeries({
    required DateTime fromDate,
    required DateTime toDate,
    required String periodKind,
  }) async {
    final db = await _service.database;
    final timeline = await _computeShopTimeline(db);

    Future<ReportChartBucket> makeBucket(
      String label,
      DateTime start,
      DateTime end, {
      bool highlight = false,
    }) async {
      final f = isoDate(start);
      final t = isoDate(end);
      final shopNet = _shopNetInRange(timeline, f, t);
      final shopWorkerRows = await db.rawQuery(
        'SELECT COALESCE(SUM(worker), 0) AS s FROM shop_days WHERE date BETWEEN ? AND ?',
        [f, t],
      );
      final shopWorker = (shopWorkerRows.first['s'] as num).toDouble();
      final shopExp = await _sum(db, 'shop_expenses', f, t);
      final shopGoods = await _sum(db, 'shop_goods', f, t);
      final homeOtherInc = await _sum(db, 'home_income', f, t);
      final homeExp = await _sum(db, 'home_expenses', f, t);
      final bankExp = await _sum(db, 'transfers', f, t, kind: 'bank_to_expenses');
      final homePurch = await _sum(db, 'home_purchases', f, t);
      final homeGoods = await _sum(db, 'home_goods', f, t);
      final bankGoods = await _sum(db, 'transfers', f, t, kind: 'bank_to_goods');

      final homeOut = homeExp + bankExp + homePurch + homeGoods + bankGoods;
      final shopOut = shopWorker + shopExp + shopGoods;

      final incomes = (shopNet > 0 ? shopNet : 0.0) + homeOtherInc;
      final expenses = shopOut + homeOut;
      final net = shopNet + homeOtherInc - homeOut;

      return ReportChartBucket(
        label: toWesternDigits(label),
        fromIso: f,
        toIso: t,
        incomes: incomes,
        expenses: expenses,
        net: net,
        isHighlighted: highlight,
      );
    }

    final buckets = <ReportChartBucket>[];
    final cleanFrom = DateTime(fromDate.year, fromDate.month, fromDate.day);
    final cleanTo = DateTime(toDate.year, toDate.month, toDate.day);

    if (periodKind == 'day') {
      // المقارنة اليومية: آخر 7 أيام تنتهي باليوم المختار مع إبراز اليوم الحالي بالذهبي
      for (int offset = 6; offset >= 0; offset--) {
        final d = cleanTo.subtract(Duration(days: offset));
        final lbl = '${formatWeekdayShort(d.weekday)} ${d.day}';
        buckets.add(await makeBucket(lbl, d, d, highlight: offset == 0));
      }
      return buckets;
    }

    if (periodKind == 'week') {
      // المقارنة الأسبوعية: أيام الأسبوع الـ 7 من الاثنين إلى الأحد
      final monday = cleanFrom;
      for (int i = 0; i < 7; i++) {
        final d = monday.add(Duration(days: i));
        final isToday = d.year == cleanTo.year && d.month == cleanTo.month && d.day == cleanTo.day;
        final lbl = '${formatWeekdayShort(d.weekday)} ${d.day}';
        buckets.add(await makeBucket(lbl, d, d, highlight: isToday));
      }
      return buckets;
    }

    if (periodKind == 'month') {
      // المقارنة الشهرية: تقسيم الشهر إلى أسابيع متتالية واضحة
      final year = cleanTo.year;
      final month = cleanTo.month;
      final lastDay = DateTime(year, month + 1, 0).day;
      final ranges = <(int, int)>[
        (1, 7),
        (8, 14),
        (15, 21),
        (22, 28),
        if (lastDay > 28) (29, lastDay),
      ];
      for (final (sDay, eDay) in ranges) {
        final sDate = DateTime(year, month, sDay);
        final eDate = DateTime(year, month, eDay > lastDay ? lastDay : eDay);
        final containsCurrent = !cleanTo.isBefore(sDate) && !cleanTo.isAfter(eDate);
        buckets.add(
          await makeBucket('$sDay-$eDay', sDate, eDate, highlight: containsCurrent),
        );
      }
      return buckets;
    }

    if (periodKind == 'year') {
      // المقارنة السنوية: أشهر السنة الـ 12 بالأشهر العربية المغربية المعتمدة
      final year = cleanTo.year;
      for (int m = 1; m <= 12; m++) {
        final sDate = DateTime(year, m, 1);
        final eDate = DateTime(year, m + 1, 0);
        buckets.add(
          await makeBucket(
            formatMonthShort(m),
            sDate,
            eDate,
            highlight: m == cleanTo.month,
          ),
        );
      }
      return buckets;
    }

    // فترة مخصصة من تاريخ إلى تاريخ
    final totalDays = cleanTo.difference(cleanFrom).inDays + 1;
    if (totalDays <= 10) {
      for (int i = 0; i < totalDays; i++) {
        final d = cleanFrom.add(Duration(days: i));
        buckets.add(
          await makeBucket(
            '${d.day}/${d.month}',
            d,
            d,
            highlight: i == totalDays - 1,
          ),
        );
      }
      return buckets;
    }

    if (totalDays <= 62) {
      DateTime cursor = cleanFrom;
      while (!cursor.isAfter(cleanTo)) {
        final endSlice = cursor.add(const Duration(days: 6));
        final actualEnd = endSlice.isAfter(cleanTo) ? cleanTo : endSlice;
        buckets.add(
          await makeBucket(
            '${cursor.day}/${cursor.month}',
            cursor,
            actualEnd,
            highlight: actualEnd == cleanTo,
          ),
        );
        cursor = actualEnd.add(const Duration(days: 1));
      }
      return buckets;
    }

    DateTime cursor = DateTime(cleanFrom.year, cleanFrom.month, 1);
    while (!cursor.isAfter(cleanTo)) {
      final sDate = cursor.isBefore(cleanFrom) ? cleanFrom : cursor;
      final monthEnd = DateTime(cursor.year, cursor.month + 1, 0);
      final eDate = monthEnd.isAfter(cleanTo) ? cleanTo : monthEnd;
      buckets.add(
        await makeBucket(
          formatMonthShort(cursor.month),
          sDate,
          eDate,
          highlight: cursor.year == cleanTo.year && cursor.month == cleanTo.month,
        ),
      );
      cursor = DateTime(cursor.year, cursor.month + 1, 1);
    }
    return buckets;
  }

  /// سجل العمليات الكامل للفترة [from .. to] مرتباً من الأحدث للأقدم بدون أي تكرار
  Future<List<ReportOperationItem>> operationsInPeriod(String from, String to) async {
    final db = await _service.database;
    final items = <ReportOperationItem>[];

    // 1) أجور العامل المسجلة في أيام المحل (دون تكرار daily_profit لأنه يظهر كتحويل وحيد في transfers)
    final shopDays = await db.query(
      'shop_days',
      where: 'date BETWEEN ? AND ? AND worker > 0',
      whereArgs: [from, to],
      orderBy: 'date DESC',
    );
    for (final r in shopDays) {
      final date = r['date'] as String;
      final worker = (r['worker'] as num).toDouble();
      items.add(
        ReportOperationItem(
          id: null,
          sourceTable: 'shop_days_worker',
          date: date,
          createdAt: (r['updated_at'] ?? r['created_at'] ?? date).toString(),
          primarySection: 'shop',
          relatedSections: const {'shop'},
          category: ReportOpCategory.expense,
          typeAr: 'أجرة العامل',
          typeFr: 'Salaire ouvrier',
          amount: worker,
          note: null,
          editable: true,
        ),
      );
    }

    // 2) مصاريف المحل
    final shopExpRows = await db.query(
      'shop_expenses',
      where: 'date BETWEEN ? AND ?',
      whereArgs: [from, to],
      orderBy: 'date DESC, id DESC',
    );
    for (final r in shopExpRows) {
      items.add(
        ReportOperationItem(
          id: (r['id'] as num).toInt(),
          sourceTable: 'shop_expenses',
          date: r['date'] as String,
          createdAt: (r['created_at'] ?? r['date']).toString(),
          primarySection: 'shop',
          relatedSections: const {'shop'},
          category: ReportOpCategory.expense,
          typeAr: 'مصاريف المحل',
          typeFr: 'Dépenses boutique',
          amount: (r['amount'] as num).toDouble(),
          note: r['note'] as String?,
        ),
      );
    }

    // 3) مشتريات سلع المحل
    final shopGoodsRows = await db.query(
      'shop_goods',
      where: 'date BETWEEN ? AND ?',
      whereArgs: [from, to],
      orderBy: 'date DESC, id DESC',
    );
    for (final r in shopGoodsRows) {
      items.add(
        ReportOperationItem(
          id: (r['id'] as num).toInt(),
          sourceTable: 'shop_goods',
          date: r['date'] as String,
          createdAt: (r['created_at'] ?? r['date']).toString(),
          primarySection: 'shop',
          relatedSections: const {'shop'},
          category: ReportOpCategory.expense,
          typeAr: 'مشتريات السلع',
          typeFr: 'Achats marchandises',
          amount: (r['amount'] as num).toDouble(),
          note: r['note'] as String?,
        ),
      );
    }

    // 4) المداخيل الأخرى للبيت (مدخول حقيقي خارجي)
    final homeIncRows = await db.query(
      'home_income',
      where: 'date BETWEEN ? AND ?',
      whereArgs: [from, to],
      orderBy: 'date DESC, id DESC',
    );
    for (final r in homeIncRows) {
      items.add(
        ReportOperationItem(
          id: (r['id'] as num).toInt(),
          sourceTable: 'home_income',
          date: r['date'] as String,
          createdAt: (r['created_at'] ?? r['date']).toString(),
          primarySection: 'home',
          relatedSections: const {'home'},
          category: ReportOpCategory.income,
          typeAr: 'مدخول آخر للبيت',
          typeFr: 'Autre revenu maison',
          amount: (r['amount'] as num).toDouble(),
          note: r['note'] as String?,
        ),
      );
    }

    // 5) مصاريف البيت النقدية
    final homeExpRows = await db.query(
      'home_expenses',
      where: 'date BETWEEN ? AND ?',
      whereArgs: [from, to],
      orderBy: 'date DESC, id DESC',
    );
    for (final r in homeExpRows) {
      items.add(
        ReportOperationItem(
          id: (r['id'] as num).toInt(),
          sourceTable: 'home_expenses',
          date: r['date'] as String,
          createdAt: (r['created_at'] ?? r['date']).toString(),
          primarySection: 'home',
          relatedSections: const {'home'},
          category: ReportOpCategory.expense,
          typeAr: 'مصاريف البيت',
          typeFr: 'Dépenses maison',
          amount: (r['amount'] as num).toDouble(),
          note: r['note'] as String?,
        ),
      );
    }

    // 6) مشتريات البيت
    final homePurchRows = await db.query(
      'home_purchases',
      where: 'date BETWEEN ? AND ?',
      whereArgs: [from, to],
      orderBy: 'date DESC, id DESC',
    );
    for (final r in homePurchRows) {
      items.add(
        ReportOperationItem(
          id: (r['id'] as num).toInt(),
          sourceTable: 'home_purchases',
          date: r['date'] as String,
          createdAt: (r['created_at'] ?? r['date']).toString(),
          primarySection: 'home',
          relatedSections: const {'home'},
          category: ReportOpCategory.expense,
          typeAr: 'مشتريات البيت',
          typeFr: 'Achats maison',
          amount: (r['amount'] as num).toDouble(),
          note: r['note'] as String?,
        ),
      );
    }

    // 7) سلع ومؤونة البيت النقدية
    final homeGoodsRows = await db.query(
      'home_goods',
      where: 'date BETWEEN ? AND ?',
      whereArgs: [from, to],
      orderBy: 'date DESC, id DESC',
    );
    for (final r in homeGoodsRows) {
      items.add(
        ReportOperationItem(
          id: (r['id'] as num).toInt(),
          sourceTable: 'home_goods',
          date: r['date'] as String,
          createdAt: (r['created_at'] ?? r['date']).toString(),
          primarySection: 'home',
          relatedSections: const {'home'},
          category: ReportOpCategory.expense,
          typeAr: 'سلع ومؤونة البيت',
          typeFr: 'Provisions maison',
          amount: (r['amount'] as num).toDouble(),
          note: r['note'] as String?,
        ),
      );
    }

    // 8) جدول التحويلات والعمليات البنكية والمدخرات (كل صف يظهر مرة واحدة فقط في السجل العام)
    final transferRows = await db.query(
      'transfers',
      where: 'date BETWEEN ? AND ?',
      whereArgs: [from, to],
      orderBy: 'date DESC, id DESC',
    );
    for (final r in transferRows) {
      final id = (r['id'] as num).toInt();
      final kind = r['kind'] as String;
      final date = r['date'] as String;
      final createdAt = (r['created_at'] ?? date).toString();
      final amount = (r['amount'] as num).toDouble();
      final note = r['note'] as String?;

      switch (kind) {
        case 'shop_to_home':
          items.add(
            ReportOperationItem(
              id: id,
              sourceTable: 'transfers',
              transferKind: kind,
              date: date,
              createdAt: createdAt,
              primarySection: 'shop',
              relatedSections: const {'shop', 'home', 'transfers'},
              category: ReportOpCategory.transfer,
              typeAr: 'تحويل كاش المحل للبيت',
              typeFr: 'Transfert cash boutique → maison',
              routeAr: 'المحل ← البيت',
              routeFr: 'Boutique → Maison',
              amount: amount,
              note: note,
            ),
          );
          break;
        case 'home_to_bank':
          items.add(
            ReportOperationItem(
              id: id,
              sourceTable: 'transfers',
              transferKind: kind,
              date: date,
              createdAt: createdAt,
              primarySection: 'bank',
              relatedSections: const {'home', 'bank', 'transfers'},
              category: ReportOpCategory.transfer,
              typeAr: 'إيداع في البنك',
              typeFr: 'Dépôt en banque',
              routeAr: 'البيت ← البنك',
              routeFr: 'Maison → Banque',
              amount: amount,
              note: note,
            ),
          );
          break;
        case 'bank_to_home':
          items.add(
            ReportOperationItem(
              id: id,
              sourceTable: 'transfers',
              transferKind: kind,
              date: date,
              createdAt: createdAt,
              primarySection: 'bank',
              relatedSections: const {'bank', 'home', 'transfers'},
              category: ReportOpCategory.transfer,
              typeAr: 'سحب من البنك',
              typeFr: 'Retrait bancaire',
              routeAr: 'البنك ← البيت',
              routeFr: 'Banque → Maison',
              amount: amount,
              note: note,
            ),
          );
          break;
        case 'bank_to_goods':
          items.add(
            ReportOperationItem(
              id: id,
              sourceTable: 'transfers',
              transferKind: kind,
              date: date,
              createdAt: createdAt,
              primarySection: 'bank',
              relatedSections: const {'bank', 'home', 'transfers'},
              category: ReportOpCategory.expense,
              typeAr: 'سحب بنكي للسلع',
              typeFr: 'Retrait banque → Marchandises',
              routeAr: 'البنك ← مشتريات السلع',
              routeFr: 'Banque → Marchandises',
              amount: amount,
              note: note,
            ),
          );
          break;
        case 'bank_to_expenses':
          items.add(
            ReportOperationItem(
              id: id,
              sourceTable: 'transfers',
              transferKind: kind,
              date: date,
              createdAt: createdAt,
              primarySection: 'bank',
              relatedSections: const {'bank', 'home', 'transfers'},
              category: ReportOpCategory.expense,
              typeAr: 'سحب بنكي للمصاريف',
              typeFr: 'Retrait banque → Dépenses',
              routeAr: 'البنك ← المصاريف',
              routeFr: 'Banque → Dépenses',
              amount: amount,
              note: note,
            ),
          );
          break;
        case 'home_to_savings':
          items.add(
            ReportOperationItem(
              id: id,
              sourceTable: 'transfers',
              transferKind: kind,
              date: date,
              createdAt: createdAt,
              primarySection: 'savings',
              relatedSections: const {'savings', 'home', 'transfers'},
              category: ReportOpCategory.transfer,
              typeAr: 'إضافة إلى المدخرات',
              typeFr: 'Ajout à l’épargne',
              routeAr: 'البيت ← المدخرات',
              routeFr: 'Maison → Épargne',
              amount: amount,
              note: note,
            ),
          );
          break;
        case 'savings_to_home':
          items.add(
            ReportOperationItem(
              id: id,
              sourceTable: 'transfers',
              transferKind: kind,
              date: date,
              createdAt: createdAt,
              primarySection: 'savings',
              relatedSections: const {'savings', 'home', 'transfers'},
              category: ReportOpCategory.transfer,
              typeAr: 'سحب من المدخرات',
              typeFr: 'Retrait d’épargne',
              routeAr: 'المدخرات ← البيت',
              routeFr: 'Épargne → Maison',
              amount: amount,
              note: note,
            ),
          );
          break;
        case 'pending_settle':
          items.add(
            ReportOperationItem(
              id: id,
              sourceTable: 'transfers',
              transferKind: kind,
              date: date,
              createdAt: createdAt,
              primarySection: 'bank',
              relatedSections: const {'bank', 'transfers'},
              category: ReportOpCategory.transfer,
              typeAr: 'تسوية رصيد منتظر للبنك',
              typeFr: 'Règlement vers banque',
              routeAr: 'المنتظر ← البنك',
              routeFr: 'En attente → Banque',
              amount: amount,
              note: note,
            ),
          );
          break;
        default:
          break;
      }
    }

    items.sort((a, b) {
      final byDate = b.date.compareTo(a.date);
      if (byDate != 0) return byDate;
      return b.createdAt.compareTo(a.createdAt);
    });
    return items;
  }
}

class _ShopDayCalc {
  final String date;
  final double lacis;
  final double prevLacis;
  final double worker;
  final double cashToday;
  final double expenses;
  final double goods;
  final double net;

  const _ShopDayCalc({
    required this.date,
    required this.lacis,
    required this.prevLacis,
    required this.worker,
    required this.cashToday,
    required this.expenses,
    required this.goods,
    required this.net,
  });
}

class _ShopTimeline {
  final double shopOpening;
  final double shopBalanceNow;
  final Map<String, _ShopDayCalc> savedDays;
  final Map<String, double> expByDate;
  final Map<String, double> goodsByDate;

  const _ShopTimeline({
    required this.shopOpening,
    required this.shopBalanceNow,
    required this.savedDays,
    required this.expByDate,
    required this.goodsByDate,
  });
}
