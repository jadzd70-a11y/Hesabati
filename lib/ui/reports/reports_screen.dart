import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/ledger_repository.dart';
import '../../data/reports_repository.dart';
import '../../data/shop_repository.dart';
import '../widgets.dart';

/// صفحة التقارير الموحّدة — مجموع المداخيل، مجموع المصاريف، الربح الصافي، الأرصدة الحالية، والتقرير اليومي والشهري
class ReportsScreen extends StatefulWidget {
  final DatabaseService service;
  final VoidCallback onDashboard;
  final VoidCallback? onOpenSettings;

  const ReportsScreen({
    super.key,
    required this.service,
    required this.onDashboard,
    this.onOpenSettings,
  });

  @override
  State<ReportsScreen> createState() => ReportsScreenState();
}

class ReportsScreenState extends State<ReportsScreen> {
  late final ReportsRepository _reports;
  late final ShopRepository _shopRepo;
  late final LedgerRepository _ledgerRepo;

  String _period = 'month'; // 'day', 'week', 'month', 'year'
  int _section = 0; // 0 = المحل, 1 = البيت, 2 = البنك

  ShopReport? _shop;
  HomeReport? _home;
  BankReport? _bank;
  SavingsReport? _savings;

  double _shopNow = 0;
  double _homeNow = 0;
  double _bankNow = 0;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reports = ReportsRepository(widget.service);
    _shopRepo = ShopRepository(widget.service);
    _ledgerRepo = LedgerRepository(widget.service);
    _load();
  }

  Future<void> reload() => _load();

  Future<void> _load() async {
    setState(() => _loading = true);
    final range = periodRange(_period);
    final shop = await _reports.shopReport(range.from, range.to);
    final home = await _reports.homeReport(range.from, range.to);
    final bank = await _reports.bankReport(range.from, range.to);
    final savings = await _reports.savingsReport(range.from, range.to);
    final shopNow = await _shopRepo.shopBalance();
    final homeNow = await _ledgerRepo.homeBalance();
    final bankNow = await _ledgerRepo.bankBalance();
    if (!mounted) return;
    setState(() {
      _shop = shop;
      _home = home;
      _bank = bank;
      _savings = savings;
      _shopNow = shopNow;
      _homeNow = homeNow;
      _bankNow = bankNow;
      _loading = false;
    });
  }

  void _setPeriod(String p) {
    if (_period == p) return;
    setState(() => _period = p);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);

    return Scaffold(
      backgroundColor: night ? kNightBg : kIvory,
      body: Column(
        children: [
          UnifiedPageHeader(
            title: S.reportsTitle,
            icon: Icons.bar_chart_rounded,
            onLeading: widget.onDashboard,
            leadingIcon: Icons.grid_view_rounded,
            leadingTooltip: S.dashboardTitle,
            onSettings: widget.onOpenSettings,
            bottomChild: _buildSectionTabs(),
          ),
          Expanded(
            child: RefreshIndicator(
              color: kEmerald,
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 14, 14, 26),
                children: [
                  if (_loading)
                    const Padding(
                      padding: EdgeInsets.all(40),
                      child: Center(child: CircularProgressIndicator(color: kEmerald)),
                    )
                  else ...[
                    // 1) بطاقة الملخص الرئيسي (مجموع المداخيل / مجموع المصاريف / الربح الصافي)
                    _buildMainSummaryCard(context),
                    const SizedBox(height: 12),

                    // 2) تفاصيل الفئة المختارة
                    _buildDetailedBreakdownCard(context),
                    const SizedBox(height: 12),

                    // 3) الأرصدة الحالية (رصيد المحل، رصيد البيت، رصيد البنك، رصيد المدخرات)
                    _buildCurrentBalancesCard(context),
                    const SizedBox(height: 16),

                    // 4) أزرار التقرير اليومي والتقرير الشهري البارزة (كما في التصميم المرجعي)
                    Row(
                      children: [
                        Expanded(
                          child: _periodActionPill(
                            keyName: 'day',
                            label: S.dailyReportBtn,
                            icon: Icons.calendar_today_rounded,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _periodActionPill(
                            keyName: 'month',
                            label: S.monthlyReportBtn,
                            icon: Icons.bar_chart_rounded,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    // مبدّل الفترات الإضافية (الأسبوع / السنة) للحفاظ على كل الميزات الحالية
                    Row(
                      children: [
                        Expanded(
                          child: _subPeriodChip('week', S.periodWeek),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _subPeriodChip('year', S.periodYear),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTabs() {
    final labels = [S.shopReport, S.homeReport, S.bankReport];
    return Row(
      children: [
        for (var i = 0; i < labels.length; i++) ...[
          if (i > 0) const SizedBox(width: 8),
          Expanded(
            child: GestureDetector(
              onTap: () => setState(() => _section = i),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _section == i
                      ? kGoldLight
                      : const Color(0xFF022B21).withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: _section == i
                        ? kGoldLight
                        : kIvory.withValues(alpha: 0.18),
                  ),
                ),
                child: Text(
                  labels[i],
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                    color: _section == i ? kEmeraldDark : kIvory,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildMainSummaryCard(BuildContext context) {
    final night = nightOf(context);
    final String headerTitle;
    final double totalIncome;
    final double totalExpenses;
    final double netValue;

    if (_section == 0) {
      final s = _shop!;
      headerTitle = S.shopSummaryHeader;
      totalIncome = s.grossIncome;
      totalExpenses = s.totalOutflows;
      netValue = s.netTotal;
    } else if (_section == 1) {
      final h = _home!;
      headerTitle = S.homeSummaryHeader;
      totalIncome = h.totalIncome;
      totalExpenses = h.totalOutflows;
      netValue = h.netFlow;
    } else {
      final b = _bank!;
      headerTitle = S.bankSummaryHeader;
      totalIncome = b.deposits;
      totalExpenses = b.withdrawals;
      netValue = b.deposits - b.withdrawals;
    }

    return PremiumCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 16),
            decoration: BoxDecoration(
              color: night ? kNightGoldSoft : const Color(0xFFF3EAD3),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(19)),
            ),
            child: Text(
              headerTitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 15,
                color: night ? kNightText : kEmeraldDark,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: Column(
              children: [
                _metricSummaryRow(
                  context,
                  label: S.totalIncomesRow,
                  amount: totalIncome,
                  icon: Icons.trending_up_rounded,
                  iconColor: darkSafeGood(context),
                  amountColor: darkSafeGood(context),
                ),
                const Divider(height: 18),
                _metricSummaryRow(
                  context,
                  label: S.totalExpensesRow,
                  amount: totalExpenses,
                  icon: Icons.payments_rounded,
                  iconColor: darkSafeBad(context),
                  amountColor: darkSafeBad(context),
                ),
                const Divider(height: 18),
                _metricSummaryRow(
                  context,
                  label: S.netTotal,
                  amount: netValue,
                  icon: Icons.emoji_events_rounded,
                  iconColor: const Color(0xFFC29024),
                  amountColor: netValue < 0 ? darkSafeBad(context) : darkSafeGood(context),
                  bold: true,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricSummaryRow(
    BuildContext context, {
    required String label,
    required double amount,
    required IconData icon,
    required Color iconColor,
    required Color amountColor,
    bool bold = false,
  }) {
    final night = nightOf(context);
    return Row(
      children: [
        Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: iconColor.withValues(alpha: 0.13),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Icon(icon, color: iconColor, size: 21),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: bold ? 14.5 : 13.5,
              color: night ? kNightText : kEmeraldDark,
            ),
          ),
        ),
        Text(
          fmtMoney(amount),
          textDirection: TextDirection.ltr,
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: bold ? 16.5 : 15,
            color: amountColor,
          ),
        ),
      ],
    );
  }

  Widget _buildDetailedBreakdownCard(BuildContext context) {
    if (_section == 0) {
      final s = _shop!;
      return PremiumCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _detailRow(context, S.daysCount, s.daysCount.toDouble(), raw: true),
            _detailRow(context, S.lacisTotal, s.lacisTotal),
            _detailRow(context, S.workerTotal, s.workerTotal),
            _detailRow(context, S.shopExpensesTotal, s.expensesTotal),
            _detailRow(context, S.goodsTotalLabel, s.goodsTotal),
            _detailRow(context, S.dailyProfitTotal, s.dailyProfitTotal),
          ],
        ),
      );
    }
    if (_section == 1) {
      final h = _home!;
      return PremiumCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _detailRow(context, S.fromShopTotal, h.fromShop),
            _detailRow(context, S.otherIncomeTotal, h.otherIncome),
            _detailRow(context, S.homeExpensesTotal, h.expenses + h.bankExpenses),
            _detailRow(context, S.homePurchasesTotal, h.purchases),
            _detailRow(context, S.homeGoodsCard, h.goods),
            const Divider(height: 16),
            _detailRow(context, S.savingsInPeriod, h.savingsIn),
            _detailRow(context, S.savingsOutPeriod, h.savingsOut),
          ],
        ),
      );
    }
    final b = _bank!;
    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _detailRow(context, S.bankDepositsTotal, b.deposits),
          _detailRow(context, S.bankWithdrawalsTotal, b.withdrawals),
          _detailRow(context, S.bankOpOutToHome, b.withdrawToHome),
          _detailRow(context, S.bankOpOutToGoods, b.withdrawToGoods),
          _detailRow(context, S.bankOpOutToExpenses, b.withdrawToExpenses),
        ],
      ),
    );
  }

  Widget _detailRow(BuildContext context, String label, double value, {bool raw = false}) {
    final night = nightOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: night ? kNightMuted : kMuted,
              ),
            ),
          ),
          Text(
            raw ? value.toStringAsFixed(0) : fmtMoney(value),
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w800,
              color: night ? kNightText : kEmeraldDark,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCurrentBalancesCard(BuildContext context) {
    final night = nightOf(context);
    return PremiumCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(vertical: 11, horizontal: 16),
            decoration: BoxDecoration(
              color: night ? kNightGoldSoft : const Color(0xFFF3EAD3),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(19)),
            ),
            child: Text(
              S.currentBalancesHeader,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 15,
                color: night ? kNightText : kEmeraldDark,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            child: Column(
              children: [
                _balanceRow(context, Icons.storefront_rounded, S.shopBalanceNowLabel, _shopNow),
                const Divider(height: 16),
                _balanceRow(context, Icons.home_rounded, S.homeBalanceNowLabel, _homeNow),
                const Divider(height: 16),
                _balanceRow(context, Icons.account_balance_rounded, S.bankBalanceNowLabel, _bankNow),
                const Divider(height: 16),
                _balanceRow(
                  context,
                  Icons.savings_rounded,
                  S.savingsBalanceNow,
                  _savings?.balanceNow ?? 0,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _balanceRow(BuildContext context, IconData icon, String label, double amount) {
    final night = nightOf(context);
    return Row(
      children: [
        Icon(icon, size: 22, color: night ? kNightEmerald : kEmerald),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13.5,
              color: night ? kNightText : kEmeraldDark,
            ),
          ),
        ),
        Text(
          fmtMoney(amount),
          textDirection: TextDirection.ltr,
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 15,
            color: darkSafeGood(context),
          ),
        ),
      ],
    );
  }

  Widget _periodActionPill({
    required String keyName,
    required String label,
    required IconData icon,
  }) {
    final selected = _period == keyName;
    return SizedBox(
      height: 50,
      child: FilledButton.icon(
        onPressed: () => _setPeriod(keyName),
        icon: Icon(icon, size: 18, color: selected ? kGoldLight : kIvory),
        label: Text(label),
        style: FilledButton.styleFrom(
          backgroundColor: selected ? kEmeraldDark : kEmerald.withValues(alpha: 0.88),
          foregroundColor: selected ? kGoldLight : kWhite,
          side: selected ? const BorderSide(color: kGoldLight, width: 1.5) : null,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
          textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
        ),
      ),
    );
  }

  Widget _subPeriodChip(String keyName, String label) {
    final night = nightOf(context);
    final selected = _period == keyName;
    return GestureDetector(
      onTap: () => _setPeriod(keyName),
      child: Container(
        height: 40,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: selected
              ? kGoldLight
              : (night ? kNightSurface : kWhite),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: selected
                ? kGold
                : (night ? kNightBorder : const Color(0x22033629)),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 12.5,
            color: selected ? kEmeraldDark : (night ? kNightMuted : kMuted),
          ),
        ),
      ),
    );
  }
}
