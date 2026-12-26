import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'plates_goods_tab.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/ledger_repository.dart';
import '../../data/reports_repository.dart';
import '../../data/shop_repository.dart';
import '../widgets.dart';
import '../owner/owner_accounting_card.dart';

/// صفحة التقارير المالية الشاملة — تجمع المحل والبيت والبنك والمدخرات في مكان واحد
/// مع الرسم البياني المقارن وسجل العمليات الكامل الموحّد بالأرقام اللاتينية (0123456789)
class ReportsScreen extends StatefulWidget {
  final DatabaseService service;
  final VoidCallback onDashboard;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onDataChanged;

  /// هوية المالك الموثّقة — عند وجودها تُعرض بطاقة ربط الترقيم والسلع.
  final String? ownerUid;

  /// التبويب الابتدائي (0 الشامل، 5 الترقيم والسلع).
  final int initialTab;

  const ReportsScreen({
    super.key,
    required this.service,
    required this.onDashboard,
    this.onOpenSettings,
    this.onDataChanged,
    this.ownerUid,
    this.initialTab = 0,
  });

  @override
  State<ReportsScreen> createState() => ReportsScreenState();
}

class ReportsScreenState extends State<ReportsScreen> {
  static const Color _kCardSurface = Color(0xFFFFFEFA);
  static const Color _kCardBorder = Color(0xFFE4DEC9);
  static const Color _kGoldBright = Color(0xFFF0CC6E);
  static const Color _kGoldFrame = Color(0xFFD8AF49);
  static const Color _kTransferAmber = Color(0xFFB8841E);

  late final ReportsRepository _reports;
  late final ShopRepository _shopRepo;
  late final LedgerRepository _ledgerRepo;

  /// التبويب النشط: 0 = الشامل (الافتراضي)، 1 = المحل، 2 = البيت، 3 = البنك،
  /// 4 = المدخرات، 5 = الترقيم والسلع
  late int _tab = widget.initialTab;

  /// الفترة الزمنية: 'day' | 'week' | 'month' | 'year' | 'custom'
  String _period = 'month';
  DateTime _customFrom = DateTime(DateTime.now().year, DateTime.now().month, 1);
  DateTime _customTo = DateTime.now();

  /// فلتر سجل العمليات الكامل: 'all' | 'shop' | 'home' | 'bank' | 'savings' | 'transfers'
  String _logFilter = 'all';
  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';

  ComprehensiveReportBundle? _bundle;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reports = ReportsRepository(widget.service);
    _shopRepo = ShopRepository(widget.service);
    _ledgerRepo = LedgerRepository(widget.service);
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> reload() => _load();

  ({String from, String to, DateTime fromDate, DateTime toDate}) get _activeRange {
    if (_period == 'custom') {
      return customPeriodRange(_customFrom, _customTo);
    }
    return periodRange(_period);
  }

  Future<void> _load() async {
    if (mounted) setState(() => _loading = true);
    final r = _activeRange;
    final bundle = await _reports.loadComprehensive(
      fromDate: r.fromDate,
      toDate: r.toDate,
      periodKind: _period,
    );
    if (!mounted) return;
    setState(() {
      _bundle = bundle;
      _loading = false;
    });
  }

  void _selectPeriod(String next) {
    if (next == 'custom') {
      if (_period != 'custom') {
        final cur = _activeRange;
        setState(() {
          _customFrom = cur.fromDate;
          _customTo = cur.toDate;
          _period = 'custom';
        });
        _load();
      } else {
        _pickCustomDateRange();
      }
      return;
    }
    if (_period == next) return;
    setState(() => _period = next);
    _load();
  }

  Future<void> _pickCustomDateRange() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2018),
      lastDate: DateTime(now.year + 2, 12, 31),
      initialDateRange: DateTimeRange(
        start: _customFrom.isAfter(_customTo) ? _customTo : _customFrom,
        end: _customFrom.isAfter(_customTo) ? _customFrom : _customTo,
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _customFrom = picked.start;
        _customTo = picked.end;
        _period = 'custom';
      });
      await _load();
    }
  }

  Future<void> _pickSingleCustomBound({required bool isFrom}) async {
    final now = DateTime.now();
    final initial = isFrom ? _customFrom : _customTo;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2018),
      lastDate: DateTime(now.year + 2, 12, 31),
    );
    if (picked != null && mounted) {
      setState(() {
        if (isFrom) {
          _customFrom = picked;
          if (_customFrom.isAfter(_customTo)) _customTo = _customFrom;
        } else {
          _customTo = picked;
          if (_customTo.isBefore(_customFrom)) _customFrom = _customTo;
        }
        _period = 'custom';
      });
      await _load();
    }
  }

  Future<void> _editOperation(ReportOperationItem op) async {
    final isAr = AppLanguage.instance.value == AppLang.ar;
    final title = isAr ? op.typeAr : op.typeFr;

    if (op.sourceTable == 'shop_days_worker') {
      final dayView = await _shopRepo.getDay(op.date);
      if (!mounted) return;
      final val = await showSingleValueDialog(
        context,
        title: title,
        icon: Icons.person_rounded,
        initialValue: dayView.worker,
      );
      if (val == null) return;
      await _shopRepo.saveDay(
        date: op.date,
        lacisToday: dayView.lacisToday,
        worker: val,
        dailyProfit: dayView.cashToday,
      );
      await _load();
      widget.onDataChanged?.call();
      return;
    }

    if (op.sourceTable == 'transfers' && op.transferKind == 'shop_to_home') {
      final entry = LedgerEntry(
        id: op.id,
        date: op.date,
        amount: op.amount,
        note: op.note,
      );
      // تحويل «محل ← بيت» ليس قيداً مستقلاً: تعديل قيمته = تعديل «كاش اليوم»
      // نفسه (المصدر الوحيد)، ولا يُسمح بحذف معلومة اليوم من هنا.
      await showEditEntryDialog(
        context,
        title: S.cashTodayCard,
        entry: entry,
        onUpdate: (newAmount, newNote) async {
          await _shopRepo.saveCashToday(
            date: op.date,
            cashToday: newAmount,
            note: newNote,
          );
          await _load();
          widget.onDataChanged?.call();
        },
      );
      return;
    }

    if (op.id == null) return;
    final id = op.id!;
    final entry = LedgerEntry(
      id: id,
      date: op.date,
      amount: op.amount,
      note: op.note,
    );

    await showEditEntryDialog(
      context,
      title: title,
      entry: entry,
      onUpdate: (newAmount, newNote) async {
        switch (op.sourceTable) {
          case 'shop_expenses':
            await _shopRepo.updateExpense(id, newAmount, newNote);
            break;
          case 'shop_goods':
            await _shopRepo.updateGoods(id, newAmount, newNote);
            break;
          case 'home_income':
            await _ledgerRepo.updateHomeOtherIncome(id, newAmount, newNote);
            break;
          case 'home_expenses':
            await _ledgerRepo.updateHomeExpense(id, newAmount, newNote);
            break;
          case 'home_purchases':
            await _ledgerRepo.updateHomePurchase(id, newAmount, newNote);
            break;
          case 'home_goods':
            await _ledgerRepo.updateHomeGoods(id, newAmount, newNote);
            break;
          case 'transfers':
            await _ledgerRepo.updateTransferEntry(id, newAmount, newNote);
            break;
        }
        await _load();
        widget.onDataChanged?.call();
      },
      onDelete: () async {
        switch (op.sourceTable) {
          case 'shop_expenses':
            await _shopRepo.deleteExpense(id);
            break;
          case 'shop_goods':
            await _shopRepo.deleteGoods(id);
            break;
          case 'home_income':
            await _ledgerRepo.deleteHomeOtherIncome(id);
            break;
          case 'home_expenses':
            await _ledgerRepo.deleteHomeExpense(id);
            break;
          case 'home_purchases':
            await _ledgerRepo.deleteHomePurchase(id);
            break;
          case 'home_goods':
            await _ledgerRepo.deleteHomeGoods(id);
            break;
          case 'transfers':
            await _ledgerRepo.deleteTransferEntry(id);
            break;
        }
        await _load();
        widget.onDataChanged?.call();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final bundle = _bundle;

    return Scaffold(
      backgroundColor: appBg(context),
      body: Column(
        children: [
          UnifiedPageHeader(
            title: S.reportsTitle,
            subtitle: S.comprehensiveSubtitle,
            icon: Icons.analytics_rounded,
            onLeading: widget.onDashboard,
            leadingIcon: Icons.grid_view_rounded,
            leadingTooltip: S.dashboardTitle,
            onSettings: widget.onOpenSettings,
            bottomChild: _buildHeaderTabs(),
          ),
          Expanded(
            child: RefreshIndicator(
              color: kEmerald,
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 28),
                children: [
                  _buildPeriodSelectorCard(context),
                  const SizedBox(height: 12),
                  if (_loading || bundle == null)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(child: CircularProgressIndicator(color: kEmerald)),
                    )
                  else if (_tab == 0)
                    ..._buildComprehensiveTab(context, bundle)
                  else if (_tab == 1)
                    ..._buildShopReportTab(context, bundle)
                  else if (_tab == 2)
                    ..._buildHomeReportTab(context, bundle)
                  else if (_tab == 3)
                    ..._buildBankReportTab(context, bundle)
                  else if (_tab == 4)
                    ..._buildSavingsReportTab(context, bundle)
                  else
                    PlatesGoodsReportTab(
                      service: widget.service,
                      ownerUid: widget.ownerUid,
                      from: _activeRange.from,
                      to: _activeRange.to,
                      periodLabel: _period,
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// شريط التنقل العلوي داخل قسم التقارير: الشامل (أولاً) + المحل + البيت + البنك + المدخرات
  Widget _buildHeaderTabs() {
    final tabs = <(String, IconData)>[
      (S.comprehensiveTab, Icons.dashboard_customize_rounded),
      (S.shopReport, Icons.storefront_rounded),
      (S.homeReport, Icons.home_rounded),
      (S.bankReport, Icons.account_balance_rounded),
      (S.savingsReport, Icons.savings_rounded),
      ('الترقيم والسلع', Icons.inventory_2_rounded),
    ];

    return Row(
      children: [
        for (int i = 0; i < tabs.length; i++) ...[
          if (i > 0) const SizedBox(width: 5),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _tab = i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _tab == i
                      ? _kGoldBright
                      : const Color(0xFF022B21).withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: _tab == i
                        ? _kGoldBright
                        : kIvory.withValues(alpha: 0.20),
                  ),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    tabs[i].$1,
                    maxLines: 1,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                      color: _tab == i ? kEmeraldDark : kIvory,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// شريط اختيار الفترة الزمنية (اليوم / الأسبوع / الشهر / السنة / فترة مخصصة من تاريخ إلى تاريخ)
  Widget _buildPeriodSelectorCard(BuildContext context) {
    final night = nightOf(context);
    final range = _activeRange;
    final options = <(String, String)>[
      ('day', S.periodDay),
      ('week', S.periodWeek),
      ('month', S.periodMonth),
      ('year', S.periodYear),
      ('custom', S.periodCustom),
    ];

    return Container(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
      decoration: BoxDecoration(
        color: night ? kNightSurface : _kCardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: night ? kNightBorder : _kCardBorder),
        boxShadow: const [
          BoxShadow(color: Color(0x10262012), blurRadius: 10, offset: Offset(0, 4)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              for (int i = 0; i < options.length; i++) ...[
                if (i > 0) const SizedBox(width: 6),
                Expanded(
                  child: GestureDetector(
                    onTap: () => _selectPeriod(options[i].$1),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      height: 36,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      decoration: BoxDecoration(
                        color: _period == options[i].$1
                            ? kEmerald
                            : (night ? kNightBg : const Color(0xFFF4EFE1)),
                        borderRadius: BorderRadius.circular(11),
                        border: Border.all(
                          color: _period == options[i].$1
                              ? _kGoldFrame
                              : Colors.transparent,
                          width: 1.2,
                        ),
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          options[i].$2,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: _period == options[i].$1
                                ? kWhite
                                : (night ? kNightText : kEmeraldDark),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          if (_period == 'custom')
            Row(
              children: [
                Expanded(
                  child: _customDateButton(
                    context,
                    label: S.fromDateLabel,
                    date: range.fromDate,
                    onTap: () => _pickSingleCustomBound(isFrom: true),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _customDateButton(
                    context,
                    label: S.toDateLabel,
                    date: range.toDate,
                    onTap: () => _pickSingleCustomBound(isFrom: false),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: S.chooseCustomPeriod,
                  onPressed: _pickCustomDateRange,
                  icon: const Icon(Icons.date_range_rounded, color: kEmerald, size: 21),
                ),
              ],
            )
          else
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.event_note_rounded,
                  size: 15,
                  color: night ? kNightGold : const Color(0xFF8C6B19),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    formatDateRangeLabel(range.fromDate, range.toDate),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: night ? kNightMuted : kEmeraldDark,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _customDateButton(
    BuildContext context, {
    required String label,
    required DateTime date,
    required VoidCallback onTap,
  }) {
    final night = nightOf(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: night ? kNightBg : const Color(0xFFF6F2E6),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: night ? kNightBorder : _kCardBorder),
        ),
        child: Row(
          children: [
            Text(
              '$label: ',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: night ? kNightMuted : kMuted,
              ),
            ),
            Expanded(
              child: Text(
                formatDateShort(date),
                textDirection: TextDirection.ltr,
                textAlign: TextAlign.end,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: night ? kNightText : kEmeraldDark,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ===========================================================================
  // 1) التبويب الأول الافتراضي: التقرير الشامل
  // ===========================================================================

  List<Widget> _buildComprehensiveTab(
    BuildContext context,
    ComprehensiveReportBundle b,
  ) {
    return [
      // أولاً: بطاقات الملخص المالي العام (الأرصدة الحالية + المداخيل + المصاريف + صافي الربح)
      _buildHeroTotalWealthCard(context, b),
      const SizedBox(height: 10),
      _buildSummaryMetricsGrid(context, b),
      const SizedBox(height: 14),

      // ثانياً: تفاصيل الأموال حسب الحساب بدون تكرار التحويلات الداخلية
      _buildAccountsBalancesTableCard(context, b),
      const SizedBox(height: 14),

      // ثالثاً: الرسم البياني المالي المقارن (المداخيل بالأخضر / المصاريف بالأحمر / الإبراز بالذهبي)
      _buildFinancialChartCard(context, b),
      const SizedBox(height: 14),

      // رابعاً: سجل العمليات الكامل القابل للفلترة والمراجعة والتعديل
      _buildFullOperationsLogCard(context, b.operations),
      // ربط صفحتي المالك بالحسابات (للمالك فقط) — بلا احتساب مزدوج.
      if (widget.ownerUid != null && widget.ownerUid!.isNotEmpty) ...<Widget>[
        const SizedBox(height: 14),
        OwnerAccountingCard(
          service: widget.service,
          ownerUid: widget.ownerUid!,
          from: _activeRange.from,
          to: _activeRange.to,
        ),
      ],
    ];
  }

  Widget _buildHeroTotalWealthCard(
    BuildContext context,
    ComprehensiveReportBundle b,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF095B43), Color(0xFF053C2C)],
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: _kGoldFrame, width: 1.5),
        boxShadow: const [
          BoxShadow(color: Color(0x26033629), blurRadius: 16, offset: Offset(0, 7)),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  S.totalWealthAndBalances,
                  style: const TextStyle(
                    color: kWhite,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    fmtMoney(b.totalCurrentWealth),
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(
                      color: _kGoldBright,
                      fontSize: 28,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.3,
                    ),
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  S.totalWealthExplain,
                  style: TextStyle(
                    color: kIvory.withValues(alpha: 0.85),
                    fontSize: 10.5,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: kGold.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _kGoldFrame.withValues(alpha: 0.50)),
            ),
            child: const Icon(
              Icons.account_balance_wallet_rounded,
              color: _kGoldBright,
              size: 29,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSummaryMetricsGrid(
    BuildContext context,
    ComprehensiveReportBundle b,
  ) {
    final goodColor = darkSafeGood(context);
    final badColor = darkSafeBad(context);
    final netNegative = b.netProfitOverall < 0;

    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _buildExplainedMetricCard(
                context,
                title: S.totalIncomesRow,
                amount: b.totalRealIncomes,
                explanation: S.totalIncomesExplain,
                icon: Icons.trending_up_rounded,
                accentColor: goodColor,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _buildExplainedMetricCard(
                context,
                title: S.totalExpensesRow,
                amount: b.totalRealExpenses,
                explanation: S.totalExpensesExplain,
                icon: Icons.trending_down_rounded,
                accentColor: badColor,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        _buildExplainedMetricCard(
          context,
          title: S.netTotal,
          amount: b.netProfitOverall,
          explanation: S.netProfitExplain,
          icon: Icons.emoji_events_rounded,
          accentColor: netNegative ? badColor : const Color(0xFFB5861E),
          goldenBorder: true,
        ),
      ],
    );
  }

  Widget _buildExplainedMetricCard(
    BuildContext context, {
    required String title,
    required double amount,
    required String explanation,
    required IconData icon,
    required Color accentColor,
    bool goldenBorder = false,
  }) {
    final night = nightOf(context);
    return Container(
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: night ? kNightSurface : _kCardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: goldenBorder ? _kGoldFrame : (night ? kNightBorder : _kCardBorder),
          width: goldenBorder ? 1.4 : 1.1,
        ),
        boxShadow: const [
          BoxShadow(color: Color(0x12262012), blurRadius: 10, offset: Offset(0, 4)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: night ? kNightText : kEmeraldDark,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: accentColor, size: 19),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Text(
              fmtMoney(amount),
              textDirection: TextDirection.ltr,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: goldenBorder ? 21 : 18,
                color: accentColor,
              ),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            explanation,
            style: TextStyle(
              fontSize: 10.5,
              height: 1.35,
              color: night ? kNightMuted : kMuted,
            ),
          ),
        ],
      ),
    );
  }

  /// جدول تفاصيل الأموال حسب الحساب (المحل، البيت، البنك، المدخرات، المجموع العام)
  Widget _buildAccountsBalancesTableCard(
    BuildContext context,
    ComprehensiveReportBundle b,
  ) {
    final night = nightOf(context);
    final rows = <(String, String, double, IconData, int)>[
      (S.shopReport, S.currentBalanceInfo, b.shopBalanceNow, Icons.storefront_rounded, 1),
      (S.homeReport, S.currentBalanceInfo, b.homeBalanceNow, Icons.home_rounded, 2),
      (S.bankReport, S.currentBalanceInfo, b.bankBalanceNow, Icons.account_balance_rounded, 3),
      (S.savingsReport, S.currentBalanceInfo, b.savingsBalanceNow, Icons.savings_rounded, 4),
    ];

    return Container(
      decoration: BoxDecoration(
        color: night ? kNightSurface : _kCardSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: night ? kNightBorder : _kCardBorder, width: 1.1),
        boxShadow: const [
          BoxShadow(color: Color(0x12262012), blurRadius: 12, offset: Offset(0, 5)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 11),
            decoration: BoxDecoration(
              color: night ? kNightGoldSoft : const Color(0xFFF3EAD3),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(19)),
            ),
            child: Row(
              children: [
                const Icon(Icons.account_tree_rounded, size: 19, color: Color(0xFF8A6D1B)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    S.accountsBreakdownTitle,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                      color: night ? kNightText : kEmeraldDark,
                    ),
                  ),
                ),
              ],
            ),
          ),
          // رؤوس الأعمدة: الحساب | المعلومات | الرصيد الحالي
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            color: night ? kNightBg.withValues(alpha: 0.5) : const Color(0xFFFAF7EE),
            child: Row(
              children: [
                Expanded(
                  flex: 4,
                  child: Text(
                    S.colAccount,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: night ? kNightMuted : kMuted,
                    ),
                  ),
                ),
                Expanded(
                  flex: 4,
                  child: Text(
                    S.colInfo,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: night ? kNightMuted : kMuted,
                    ),
                  ),
                ),
                Expanded(
                  flex: 5,
                  child: Text(
                    S.colCurrentBalance,
                    textAlign: TextAlign.end,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: night ? kNightMuted : kMuted,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: _kCardBorder),
          for (final row in rows) ...[
            InkWell(
              onTap: () => setState(() => _tab = row.$5),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                child: Row(
                  children: [
                    Expanded(
                      flex: 4,
                      child: Row(
                        children: [
                          Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: kEmerald.withValues(alpha: 0.11),
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: Icon(row.$4, size: 16, color: night ? kNightEmerald : kEmerald),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              row.$1,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 13,
                                color: night ? kNightText : kEmeraldDark,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 4,
                      child: Text(
                        row.$2,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: night ? kNightMuted : kMuted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 5,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          Flexible(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                fmtMoney(row.$3),
                                textDirection: TextDirection.ltr,
                                style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: 13.5,
                                  color: night ? kNightText : kEmeraldDark,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.chevron_left_rounded,
                            size: 16,
                            color: night ? kNightMuted : kMuted,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1, color: _kCardBorder),
          ],
          // صف المجموع العام المميّز بالذهبي والزمردي
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: kGoldSoft.withValues(alpha: night ? 0.15 : 0.45),
              borderRadius: const BorderRadius.vertical(bottom: Radius.circular(19)),
            ),
            child: Row(
              children: [
                Expanded(
                  flex: 4,
                  child: Text(
                    S.grandTotalLabel,
                    style: TextStyle(
                      fontWeight: FontWeight.w900,
                      fontSize: 13.5,
                      color: night ? kNightGold : kEmeraldDark,
                    ),
                  ),
                ),
                Expanded(
                  flex: 4,
                  child: Text(
                    S.sumOfBalancesInfo,
                    maxLines: 2,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: night ? kNightMuted : const Color(0xFF6E581A),
                    ),
                  ),
                ),
                Expanded(
                  flex: 5,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerEnd,
                    child: Text(
                      fmtMoney(b.totalCurrentWealth),
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 15.5,
                        color: darkSafeGood(context),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// بطاقة الرسم البياني المالي المقارن (المداخيل بالأخضر، المصاريف بالأحمر، النتائج بالذهبي)
  Widget _buildFinancialChartCard(
    BuildContext context,
    ComprehensiveReportBundle b,
  ) {
    final night = nightOf(context);
    final good = darkSafeGood(context);
    final bad = darkSafeBad(context);
    const goldHighlight = Color(0xFFC8962B);

    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: night ? kNightSurface : _kCardSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: night ? kNightBorder : _kCardBorder, width: 1.1),
        boxShadow: const [
          BoxShadow(color: Color(0x12262012), blurRadius: 12, offset: Offset(0, 5)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: kGoldSoft.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.bar_chart_rounded, size: 20, color: Color(0xFF8A6D1B)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  S.chartSectionTitle,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                    color: night ? kNightText : kEmeraldDark,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          // وسيلة إيضاح الألوان (أخضر للمداخيل، أحمر للمصاريف، ذهبي للنتيجة الصافية)
          Wrap(
            spacing: 12,
            runSpacing: 6,
            children: [
              _chartLegendDot(good, S.chartIncomesLegend, b.totalRealIncomes),
              _chartLegendDot(bad, S.chartExpensesLegend, b.totalRealExpenses),
              _chartLegendDot(goldHighlight, S.chartNetLegend, b.netProfitOverall),
            ],
          ),
          const SizedBox(height: 14),
          SizedBox(
            height: 205,
            child: b.chartBuckets.isEmpty
                ? EmptyState(icon: Icons.bar_chart_rounded, message: S.noDataPeriod)
                : CustomPaint(
                    painter: _FinancialComparisonChartPainter(
                      buckets: b.chartBuckets,
                      incomeColor: good,
                      expenseColor: bad,
                      goldColor: goldHighlight,
                      labelColor: night ? kNightMuted : kEmeraldDark,
                      gridColor: night ? kNightBorder : const Color(0xFFE7E1CE),
                    ),
                    size: Size.infinite,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _chartLegendDot(Color color, String label, double amount) {
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 4,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
        Text(
          '$label:',
          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
        ),
        Text(
          fmtMoney(amount),
          textDirection: TextDirection.ltr,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
      ],
    );
  }

  // ===========================================================================
  // 2) التقارير التفصيلية للأقسام الأربعة (المحل / البيت / البنك / المدخرات)
  // ===========================================================================

  Widget _backToComprehensiveBar() {
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: TextButton.icon(
        onPressed: () => setState(() => _tab = 0),
        icon: const Icon(Icons.arrow_back_rounded, size: 17, color: kEmerald),
        label: Text(
          S.backToComprehensive,
          style: const TextStyle(
            color: kEmerald,
            fontWeight: FontWeight.w800,
            fontSize: 12.5,
          ),
        ),
      ),
    );
  }

  /// تفاصيل تقرير المحل (مطابق 100% لمعادلة وأرقام دفتر المحل)
  List<Widget> _buildShopReportTab(
    BuildContext context,
    ComprehensiveReportBundle b,
  ) {
    final s = b.shop;
    final shopOps = b.operations.where((o) => o.relatedSections.contains('shop')).toList();

    return [
      _backToComprehensiveBar(),
      _buildSectionHeroBanner(
        title: S.shopSummaryHeader,
        primaryLabel: S.shopNetProfitLabel,
        primaryAmount: s.netTotal,
        secondaryMetrics: [(S.shopBalanceNowLabel, b.shopBalanceNow)],
        icon: Icons.storefront_rounded,
      ),
      const SizedBox(height: 12),
      _buildBreakdownCard(
        context,
        title: S.shopReport,
        subtitle: S.shopFormulaExplain,
        rows: [
          (S.lacisToday, _period == 'day' ? s.lastLacisInPeriod : s.lacisTotal, kEmeraldDark, null),
          (S.shopCashToHomeLabel, s.dailyProfitTotal, _kTransferAmber, S.internalTransferBadge),
          (S.shopSalesAndIncomesLabel, s.salesAndIncomes, darkSafeGood(context), null),
          (S.goodsPurchasesCard, s.goodsTotal, darkSafeBad(context), null),
          (S.shopExpensesCard, s.expensesTotal, darkSafeBad(context), null),
          (S.workerTotal, s.workerTotal, darkSafeBad(context), null),
          (S.prevLacis, s.prevLacisAtStart, kMuted, null),
          (S.shopNetProfitLabel, s.netTotal, s.netTotal < 0 ? darkSafeBad(context) : darkSafeGood(context), null),
        ],
        rawCountRow: (S.daysCount, s.daysCount),
      ),
      const SizedBox(height: 14),
      _buildFullOperationsLogCard(
        context,
        shopOps,
        customTitle: '${S.fullOpsLogTitle} — ${S.shopReport}',
        showSectionFilters: false,
      ),
    ];
  }

  /// تفاصيل تقرير البيت (مع التمييز الصريح بين التحويل القادم من المحل والمدخول الحقيقي للبيت)
  List<Widget> _buildHomeReportTab(
    BuildContext context,
    ComprehensiveReportBundle b,
  ) {
    final h = b.home;
    final homeOps = b.operations.where((o) => o.relatedSections.contains('home')).toList();

    return [
      _backToComprehensiveBar(),
      _buildSectionHeroBanner(
        title: S.homeSummaryHeader,
        primaryLabel: S.homeRemainingBalanceLabel,
        primaryAmount: b.homeBalanceNow,
        secondaryMetrics: [(S.otherIncomeTotal, h.otherIncome)],
        icon: Icons.home_rounded,
      ),
      const SizedBox(height: 12),
      _buildBreakdownCard(
        context,
        title: S.homeReport,
        rows: [
          (S.homeRemainingBalanceLabel, b.homeBalanceNow, darkSafeGood(context), null),
          (S.otherIncomeTotal, h.otherIncome, darkSafeGood(context), S.realIncomeBadge),
          (S.homeTransfersFromShopLabel, h.fromShop, _kTransferAmber, S.internalTransferBadge),
          (S.homeExpensesTotal, h.expenses + h.bankExpenses, darkSafeBad(context), null),
          (S.homePurchasesTotal, h.purchases, darkSafeBad(context), null),
          (S.goodsTotalLabel, h.goods, darkSafeBad(context), null),
          (S.savingsInPeriod, h.savingsIn, kEmerald, S.internalTransferBadge),
          (S.savingsOutPeriod, h.savingsOut, _kTransferAmber, S.internalTransferBadge),
        ],
      ),
      const SizedBox(height: 14),
      _buildFullOperationsLogCard(
        context,
        homeOps,
        customTitle: '${S.fullOpsLogTitle} — ${S.homeReport}',
        showSectionFilters: false,
      ),
    ];
  }

  /// تفاصيل تقرير البنك (مع الرصيد الحالي والإيداعات والسحوبات ووجهة كل سحب)
  List<Widget> _buildBankReportTab(
    BuildContext context,
    ComprehensiveReportBundle b,
  ) {
    final bk = b.bank;
    final bankOps = b.operations.where((o) => o.relatedSections.contains('bank')).toList();

    return [
      _backToComprehensiveBar(),
      _buildSectionHeroBanner(
        title: S.bankSummaryHeader,
        primaryLabel: S.bankBalanceNowLabel,
        primaryAmount: b.bankBalanceNow,
        secondaryMetrics: [
          (S.bankDepositsTotal, bk.deposits),
          (S.bankWithdrawalsTotal, bk.withdrawals),
        ],
        icon: Icons.account_balance_rounded,
      ),
      const SizedBox(height: 12),
      _buildBreakdownCard(
        context,
        title: S.bankReport,
        rows: [
          (S.bankBalanceNowLabel, b.bankBalanceNow, darkSafeGood(context), null),
          (S.bankDepositsTotal, bk.deposits, darkSafeGood(context), 'البيت ← البنك'),
          (S.bankWithdrawalsTotal, bk.withdrawals, darkSafeBad(context), null),
          (S.bankOpOutToHome, bk.withdrawToHome, _kTransferAmber, 'البنك ← البيت'),
          (S.bankOpOutToGoods, bk.withdrawToGoods, darkSafeBad(context), 'البنك ← السلع'),
          (S.bankOpOutToExpenses, bk.withdrawToExpenses, darkSafeBad(context), 'البنك ← المصاريف'),
        ],
      ),
      const SizedBox(height: 14),
      _buildFullOperationsLogCard(
        context,
        bankOps,
        customTitle: '${S.fullOpsLogTitle} — ${S.bankReport}',
        showSectionFilters: false,
      ),
    ];
  }

  /// تفاصيل تقرير المدخرات (حساب مستقل تماماً عن البنك)
  List<Widget> _buildSavingsReportTab(
    BuildContext context,
    ComprehensiveReportBundle b,
  ) {
    final sv = b.savings;
    final savingsOps = b.operations.where((o) => o.relatedSections.contains('savings')).toList();

    return [
      _backToComprehensiveBar(),
      _buildSectionHeroBanner(
        title: S.savingsReportHeader,
        primaryLabel: S.savingsBalanceNow,
        primaryAmount: b.savingsBalanceNow,
        secondaryLabel: S.savingsIndependentNote,
        icon: Icons.savings_rounded,
      ),
      const SizedBox(height: 12),
      _buildBreakdownCard(
        context,
        title: S.savingsReport,
        subtitle: S.savingsIndependentNote,
        rows: [
          (S.savingsBalanceNow, b.savingsBalanceNow, darkSafeGood(context), null),
          (S.savingsAdditionsLabel, sv.deposits, darkSafeGood(context), 'البيت ← المدخرات'),
          (S.savingsWithdrawalsLabel, sv.withdrawals, darkSafeBad(context), 'المدخرات ← البيت'),
          (
            S.savingsNetPeriodLabel,
            sv.netPeriodMove,
            sv.netPeriodMove < 0 ? darkSafeBad(context) : kEmerald,
            null,
          ),
        ],
      ),
      const SizedBox(height: 14),
      _buildFullOperationsLogCard(
        context,
        savingsOps,
        customTitle: '${S.fullOpsLogTitle} — ${S.savingsReport}',
        showSectionFilters: false,
      ),
    ];
  }

  Widget _buildSectionHeroBanner({
    required String title,
    required String primaryLabel,
    required double primaryAmount,
    String? secondaryLabel,
    List<(String, double)> secondaryMetrics = const [],
    required IconData icon,
  }) {
    final isNeg = primaryAmount < 0;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF095B43), Color(0xFF053C2C)],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: _kGoldFrame, width: 1.4),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: kIvory.withValues(alpha: 0.85),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  primaryLabel,
                  style: const TextStyle(
                    color: kWhite,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    fmtMoney(primaryAmount),
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                      color: isNeg ? const Color(0xFFFF9E88) : _kGoldBright,
                      fontSize: 26,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
                if (secondaryLabel != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    toWesternDigits(secondaryLabel),
                    style: TextStyle(
                      color: kIvory.withValues(alpha: 0.88),
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (secondaryMetrics.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Wrap(
                    spacing: 10,
                    runSpacing: 4,
                    children: [
                      for (final m in secondaryMetrics)
                        Wrap(
                          crossAxisAlignment: WrapCrossAlignment.center,
                          spacing: 4,
                          children: [
                            Text(
                              '${m.$1}:',
                              style: TextStyle(
                                color: kIvory.withValues(alpha: 0.88),
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              fmtMoney(m.$2),
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(
                                color: _kGoldBright,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              color: kGold.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _kGoldFrame.withValues(alpha: 0.5)),
            ),
            child: Icon(icon, color: _kGoldBright, size: 26),
          ),
        ],
      ),
    );
  }

  Widget _buildBreakdownCard(
    BuildContext context, {
    required String title,
    String? subtitle,
    required List<(String, double, Color, String?)> rows,
    (String, int)? rawCountRow,
  }) {
    final night = nightOf(context);
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: night ? kNightSurface : _kCardSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: night ? kNightBorder : _kCardBorder, width: 1.1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 14.5,
              color: night ? kNightText : kEmeraldDark,
            ),
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: TextStyle(
                fontSize: 11,
                height: 1.4,
                color: night ? kNightMuted : kMuted,
              ),
            ),
          ],
          const SizedBox(height: 10),
          const Divider(height: 1, color: _kCardBorder),
          if (rawCountRow != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      rawCountRow.$1,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: night ? kNightMuted : kMuted,
                      ),
                    ),
                  ),
                  Text(
                    fmtInt(rawCountRow.$2),
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      color: night ? kNightText : kEmeraldDark,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1, color: _kCardBorder),
          ],
          for (int i = 0; i < rows.length; i++) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 9),
              child: Row(
                children: [
                  Expanded(
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        Text(
                          rows[i].$1,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: night ? kNightText : kEmeraldDark,
                          ),
                        ),
                        if (rows[i].$4 != null)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: _kTransferAmber.withValues(alpha: 0.13),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              rows[i].$4!,
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.w800,
                                color: _kTransferAmber,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    fmtMoney(rows[i].$2),
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w900,
                      color: rows[i].$3,
                    ),
                  ),
                ],
              ),
            ),
            if (i < rows.length - 1) const Divider(height: 1, color: _kCardBorder),
          ],
        ],
      ),
    );
  }

  // ===========================================================================
  // 3) سجل العمليات الكامل القابل للفلترة والمراجعة والتعديل بدون تكرار
  // ===========================================================================

  Widget _buildFullOperationsLogCard(
    BuildContext context,
    List<ReportOperationItem> allOps, {
    String? customTitle,
    bool showSectionFilters = true,
  }) {
    final night = nightOf(context);
    final isAr = AppLanguage.instance.value == AppLang.ar;

    final filtered = allOps.where((op) {
      if (showSectionFilters && _logFilter != 'all') {
        if (!op.relatedSections.contains(_logFilter)) return false;
      }
      if (_searchQuery.trim().isNotEmpty) {
        final q = toWesternDigits(_searchQuery.trim().toLowerCase());
        final type = (isAr ? op.typeAr : op.typeFr).toLowerCase();
        final note = toWesternDigits(op.note ?? '').toLowerCase();
        final route = (isAr ? (op.routeAr ?? '') : (op.routeFr ?? '')).toLowerCase();
        final date = formatDateShort(parseIso(op.date));
        final amt = fmtNumber(op.amount);
        if (!type.contains(q) &&
            !note.contains(q) &&
            !route.contains(q) &&
            !date.contains(q) &&
            !amt.contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();

    final filterOptions = <(String, String)>[
      ('all', S.filterAll),
      ('shop', S.shopReport),
      ('home', S.homeReport),
      ('bank', S.bankReport),
      ('savings', S.savingsReport),
      ('transfers', S.filterTransfers),
    ];

    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: night ? kNightSurface : _kCardSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: night ? kNightBorder : _kCardBorder, width: 1.1),
        boxShadow: const [
          BoxShadow(color: Color(0x12262012), blurRadius: 12, offset: Offset(0, 5)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: kEmerald.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.receipt_long_rounded, size: 19, color: kEmerald),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  customTitle ?? S.fullOpsLogTitle,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                    color: night ? kNightText : kEmeraldDark,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: kEmerald.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  fmtInt(filtered.length),
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    color: kEmerald,
                  ),
                ),
              ),
            ],
          ),
          if (showSectionFilters) ...[
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (final f in filterOptions) ...[
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 6),
                      child: ChoiceChip(
                        selected: _logFilter == f.$1,
                        label: Text(f.$2),
                        selectedColor: _kGoldBright,
                        backgroundColor: night ? kNightBg : const Color(0xFFF5EFE0),
                        labelStyle: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w800,
                          color: _logFilter == f.$1
                              ? kEmeraldDark
                              : (night ? kNightText : kEmeraldDark),
                        ),
                        onSelected: (_) => setState(() => _logFilter = f.$1),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          const SizedBox(height: 8),
          TextField(
            controller: _searchCtrl,
            inputFormatters: const [westernDigitsInputFormatter],
            onChanged: (v) => setState(() => _searchQuery = v),
            decoration: InputDecoration(
              hintText: S.searchOpsHint,
              prefixIcon: const Icon(Icons.search_rounded, size: 19, color: kEmerald),
              suffixIcon: _searchQuery.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() => _searchQuery = '');
                      },
                    ),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
          ),
          const SizedBox(height: 10),
          const Divider(height: 1, color: _kCardBorder),
          if (filtered.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: EmptyState(
                icon: Icons.inbox_rounded,
                message: S.noDataPeriod,
              ),
            )
          else
            for (int i = 0; i < filtered.length; i++) ...[
              _buildOperationLogItem(context, filtered[i]),
              if (i < filtered.length - 1) const Divider(height: 1, color: _kCardBorder),
            ],
        ],
      ),
    );
  }

  String _sectionDisplayName(String sec) {
    return switch (sec) {
      'shop' => S.shopReport,
      'home' => S.homeReport,
      'bank' => S.bankReport,
      'savings' => S.savingsReport,
      _ => sec,
    };
  }

  Widget _buildOperationLogItem(BuildContext context, ReportOperationItem op) {
    final night = nightOf(context);
    final isAr = AppLanguage.instance.value == AppLang.ar;
    final typeTitle = isAr ? op.typeAr : op.typeFr;
    final routeText = isAr ? op.routeAr : op.routeFr;
    final cleanNote = (op.note != null && op.note!.trim().isNotEmpty)
        ? toWesternDigits(op.note!.trim())
        : null;

    final Color amountColor;
    final IconData icon;
    switch (op.category) {
      case ReportOpCategory.income:
        amountColor = darkSafeGood(context);
        icon = Icons.south_west_rounded;
        break;
      case ReportOpCategory.expense:
        amountColor = darkSafeBad(context);
        icon = Icons.north_east_rounded;
        break;
      case ReportOpCategory.transfer:
        amountColor = _kTransferAmber;
        icon = Icons.swap_horiz_rounded;
        break;
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            margin: const EdgeInsets.only(top: 2),
            decoration: BoxDecoration(
              color: amountColor.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 18, color: amountColor),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  typeTitle,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: night ? kNightText : kEmeraldDark,
                  ),
                ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    // التاريخ بصيغة 0123456789
                    Text(
                      formatDateShort(parseIso(op.date)),
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: night ? kNightMuted : kMuted,
                      ),
                    ),
                    // شارة القسم
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                      decoration: BoxDecoration(
                        color: kEmerald.withValues(alpha: 0.10),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        _sectionDisplayName(op.primarySection),
                        style: const TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: kEmerald,
                        ),
                      ),
                    ),
                    // مسار التحويل (المصدر ← الوجهة) عند وجود تحويل
                    if (routeText != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                        decoration: BoxDecoration(
                          color: _kTransferAmber.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          routeText,
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: _kTransferAmber,
                          ),
                        ),
                      ),
                  ],
                ),
                if (cleanNote != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    cleanNote,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: night ? kNightMuted : const Color(0xFF53635B),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 6),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                fmtMoney(op.amount),
                textDirection: TextDirection.ltr,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 13.5,
                  color: amountColor,
                ),
              ),
              if (op.editable)
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => _editOperation(op),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 4, left: 4, right: 4, bottom: 2),
                    child: Icon(
                      Icons.edit_rounded,
                      size: 16,
                      color: night ? kNightEmerald : kEmerald,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// رسّام الأعمدة المالي المقارن (أخضر للمداخيل، أحمر للمصاريف، إطار/نقطة ذهبية لإبراز النتائج المهمة)
class _FinancialComparisonChartPainter extends CustomPainter {
  final List<ReportChartBucket> buckets;
  final Color incomeColor;
  final Color expenseColor;
  final Color goldColor;
  final Color labelColor;
  final Color gridColor;

  _FinancialComparisonChartPainter({
    required this.buckets,
    required this.incomeColor,
    required this.expenseColor,
    required this.goldColor,
    required this.labelColor,
    required this.gridColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (buckets.isEmpty) return;

    const double topPad = 18;
    const double bottomPad = 28;
    const double leftPad = 42;
    const double rightPad = 6;
    final chartW = math.max(10.0, size.width - leftPad - rightPad);
    final chartH = math.max(10.0, size.height - topPad - bottomPad);

    double maxVal = 0;
    for (final b in buckets) {
      if (b.incomes > maxVal) maxVal = b.incomes;
      if (b.expenses > maxVal) maxVal = b.expenses;
    }
    if (maxVal <= 0) maxVal = 100;
    final niceMax = _niceCeiling(maxVal);

    final gridPaint = Paint()
      ..color = gridColor
      ..strokeWidth = 1;

    // رسم خطوط الشبكة الأفقية مع الأرقام اللاتينية 0123456789
    const int steps = 4;
    for (int i = 0; i <= steps; i++) {
      final frac = i / steps;
      final y = topPad + chartH * (1 - frac);
      canvas.drawLine(Offset(leftPad, y), Offset(size.width - rightPad, y), gridPaint);

      final v = niceMax * frac;
      final tp = TextPainter(
        text: TextSpan(
          text: _shortAxisNumber(v),
          style: TextStyle(
            color: labelColor.withValues(alpha: 0.75),
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: leftPad - 4);
      tp.paint(canvas, Offset(leftPad - tp.width - 4, y - tp.height / 2));
    }

    final n = buckets.length;
    final slotW = chartW / n;
    final barW = (slotW * 0.30).clamp(4.0, 16.0);
    final gap = (slotW * 0.06).clamp(1.5, 4.0);

    final incPaint = Paint()..color = incomeColor;
    final expPaint = Paint()..color = expenseColor;
    final goldHighlightPaint = Paint()
      ..color = goldColor.withValues(alpha: 0.13)
      ..style = PaintingStyle.fill;
    final goldBorderPaint = Paint()
      ..color = goldColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    for (int i = 0; i < n; i++) {
      final b = buckets[i];
      final cx = leftPad + slotW * (i + 0.5);
      final baseY = topPad + chartH;

      if (b.isHighlighted) {
        final bgRect = RRect.fromRectAndRadius(
          Rect.fromLTRB(
            cx - slotW * 0.44,
            topPad - 4,
            cx + slotW * 0.44,
            baseY + 2,
          ),
          const Radius.circular(8),
        );
        canvas.drawRRect(bgRect, goldHighlightPaint);
        canvas.drawRRect(bgRect, goldBorderPaint);
      }

      final incH = (b.incomes / niceMax * chartH).clamp(0.0, chartH);
      final expH = (b.expenses / niceMax * chartH).clamp(0.0, chartH);

      if (incH > 0) {
        final r = RRect.fromRectAndCorners(
          Rect.fromLTWH(cx - barW - gap / 2, baseY - incH, barW, incH),
          topLeft: const Radius.circular(5),
          topRight: const Radius.circular(5),
        );
        canvas.drawRRect(r, incPaint);
      }

      if (expH > 0) {
        final r = RRect.fromRectAndCorners(
          Rect.fromLTWH(cx + gap / 2, baseY - expH, barW, expH),
          topLeft: const Radius.circular(5),
          topRight: const Radius.circular(5),
        );
        canvas.drawRRect(r, expPaint);
      }

      // علامة ذهبية في أعلى العمود عند تحقيق فائض إيجابي بارز
      if (b.net > 0 && (b.incomes > 0 || b.expenses > 0)) {
        final topBarY = baseY - math.max(incH, expH) - 5;
        canvas.drawCircle(
          Offset(cx, math.max(topPad - 6, topBarY)),
          2.8,
          Paint()..color = goldColor,
        );
      }

      // تسمية المحور الأفقي (مع تخفيف التسميات تلقائياً إذا زادت الأعمدة عن 8)
      final showLabel = n <= 8 || i % 2 == 0 || i == n - 1 || b.isHighlighted;
      if (showLabel) {
        final lblTp = TextPainter(
          text: TextSpan(
            text: toWesternDigits(b.label),
            style: TextStyle(
              color: b.isHighlighted ? goldColor : labelColor,
              fontSize: n > 9 ? 8.5 : 9.5,
              fontWeight: b.isHighlighted ? FontWeight.w900 : FontWeight.w700,
            ),
          ),
          textDirection: TextDirection.rtl,
          maxLines: 1,
        )..layout(maxWidth: slotW * (n > 8 ? 1.8 : 0.96));
        lblTp.paint(canvas, Offset(cx - lblTp.width / 2, baseY + 6));
      }
    }
  }

  static double _niceCeiling(double v) {
    if (v <= 100) return 100;
    final mag = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
    final norm = v / mag;
    final step = norm <= 1.5
        ? 1.5
        : norm <= 2
            ? 2.0
            : norm <= 5
                ? 5.0
                : 10.0;
    return step * mag;
  }

  static String _shortAxisNumber(double v) {
    if (v == 0) return '0';
    if (v >= 1000) {
      final k = v / 1000;
      final s = k == k.roundToDouble() ? k.toStringAsFixed(0) : k.toStringAsFixed(1);
      return toWesternDigits('${s}k');
    }
    return toWesternDigits(v.toStringAsFixed(0));
  }

  @override
  bool shouldRepaint(covariant _FinancialComparisonChartPainter old) {
    return old.buckets != buckets ||
        old.incomeColor != incomeColor ||
        old.expenseColor != expenseColor;
  }
}
