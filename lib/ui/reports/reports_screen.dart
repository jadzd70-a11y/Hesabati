import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/reports_repository.dart';
import '../widgets.dart';

/// التقارير — يوم / أسبوع / شهر / سنة
class ReportsScreen extends StatefulWidget {
  final DatabaseService service;
  final VoidCallback onDashboard;
  const ReportsScreen({super.key, required this.service, required this.onDashboard});

  @override
  State<ReportsScreen> createState() => ReportsScreenState();
}

class ReportsScreenState extends State<ReportsScreen> {
  late final ReportsRepository _reports;
  String _period = 'month';
  ShopReport? _shop;
  HomeReport? _home;
  BankReport? _bank;
  SavingsReport? _savings;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reports = ReportsRepository(widget.service);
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
    if (!mounted) return;
    setState(() {
      _shop = shop;
      _home = home;
      _bank = bank;
      _savings = savings;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    return SectionScaffold(
      title: S.reportsTitle,
      onHomePressed: widget.onDashboard,
      trailing: const LanguageToggle(compact: true, light: true),
      body: RefreshIndicator(
        color: kEmerald,
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
          children: [
            // مبدّل الفترة
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: const Color(0x14033629)),
              ),
              child: Row(
                children: [
                  _periodChip('day', S.periodDay),
                  _periodChip('week', S.periodWeek),
                  _periodChip('month', S.periodMonth),
                  _periodChip('year', S.periodYear),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (_loading)
              const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator(color: kEmerald)))
            else ...[
              _shopCard(),
              const SizedBox(height: 12),
              _homeCard(),
              const SizedBox(height: 12),
              _bankCard(),
              const SizedBox(height: 12),
              _savingsCard(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _periodChip(String key, String label) {
    final selected = _period == key;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() {
          _period = key;
          _load();
        }),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            gradient: selected ? kBrandGradient : null,
            color: selected ? null : Colors.transparent,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13,
              color: selected ? kGold : kMuted,
            ),
          ),
        ),
      ),
    );
  }

  Widget _cardShell({required IconData icon, required String title, required List<Widget> rows}) {
    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeader(icon: icon, title: title),
          const SizedBox(height: 12),
          ...rows,
        ],
      ),
    );
  }

  Widget _row(String label, double value, {bool strong = false, Color? color, bool raw = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.5),
      child: Row(
        children: [
          Expanded(
            child: Text(label,
                style: TextStyle(color: kMuted, fontSize: 12.5, fontWeight: strong ? FontWeight.w700 : FontWeight.w500)),
          ),
          Text(
            raw ? value.toStringAsFixed(0) : fmtMoney(value),
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontWeight: strong ? FontWeight.w800 : FontWeight.w700,
              fontSize: strong ? 15 : 13,
              color: color ?? kEmeraldDark,
            ),
          ),
        ],
      ),
    );
  }

  Widget _shopCard() {
    final s = _shop!;
    return _cardShell(
      icon: Icons.storefront_rounded,
      title: S.shopReport,
      rows: [
        _row(S.daysCount, s.daysCount.toDouble(), raw: true),
        _row(S.lacisTotal, s.lacisTotal),
        _row(S.workerTotal, s.workerTotal),
        _row(S.shopExpensesTotal, s.expensesTotal),
        _row(S.goodsTotalLabel, s.goodsTotal),
        _row(S.dailyProfitTotal, s.dailyProfitTotal),
        const Divider(),
        _row(S.netTotal, s.netTotal, strong: true, color: kGood),
      ],
    );
  }

  Widget _homeCard() {
    final h = _home!;
    return _cardShell(
      icon: Icons.home_rounded,
      title: S.homeReport,
      rows: [
        _row(S.fromShopTotal, h.fromShop),
        _row(S.otherIncomeTotal, h.otherIncome),
        _row(S.homeExpensesTotal, h.expenses),
        _row(S.homePurchasesTotal, h.purchases),
        _row(S.bankDepositsTotal, h.deposits),
        _row(S.bankWithdrawalsTotal, h.withdrawals),
        const Divider(),
        _row(S.savingsInPeriod, h.savingsIn),
        _row(S.savingsOutPeriod, h.savingsOut),
      ],
    );
  }

  Widget _bankCard() {
    final b = _bank!;
    return _cardShell(
      icon: Icons.account_balance_rounded,
      title: S.bankReport,
      rows: [
        _row(S.bankDepositsTotal, b.deposits),
        _row(S.bankWithdrawalsTotal, b.withdrawals),
        _row(S.settlementsTotal, b.settlements),
        _row(S.pendingAdded, b.pendingAdded),
        const Divider(),
        _row(S.pendingNow, b.pendingNow, strong: true, color: kEmerald),
      ],
    );
  }

  Widget _savingsCard() {
    final s = _savings!;
    return _cardShell(
      icon: Icons.savings_rounded,
      title: S.savingsReport,
      rows: [
        _row(S.savingsInPeriod, s.deposits),
        _row(S.savingsOutPeriod, s.withdrawals),
        const Divider(),
        _row(S.savingsBalanceNow, s.balanceNow, strong: true, color: const Color(0xFF8A6D1B)),
      ],
    );
  }
}
