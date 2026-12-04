import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../core/formatters.dart';
import '../core/i18n.dart';
import '../core/theme.dart';
import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/backup_repository.dart';
import '../data/ledger_repository.dart';
import '../data/shop_repository.dart';
import 'bank/bank_screen.dart';
import 'home_box/home_box_screen.dart';
import 'reports/reports_screen.dart';
import 'settings/settings_screen.dart';
import 'shop/shop_screen.dart';
import 'widgets.dart';

class _DashboardData {
  final double home;
  final double bank;
  final double savings;
  final double pending;
  final double shopToday;
  final double todayIncome;
  final double todayExpenses;
  final double todayNet;
  final List<OpEntry> recentOps;
  const _DashboardData({
    required this.home,
    required this.bank,
    required this.savings,
    required this.pending,
    required this.shopToday,
    required this.todayIncome,
    required this.todayExpenses,
    required this.todayNet,
    required this.recentOps,
  });
  double get total => home + bank + savings;
}

/// الغلاف الرئيسي — لوحة القيادة + ٤ أقسام دائماً عبر الشريط السفلي
class MainShell extends StatefulWidget {
  final DatabaseService service;
  final AuthRepository auth;
  final HesabatiAccount account;
  final VoidCallback onLoggedOut;
  const MainShell({
    super.key,
    required this.service,
    required this.auth,
    required this.account,
    required this.onLoggedOut,
  });

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  /// -1 = لوحة القيادة، 0..3 = الأقسام (محل، بيت، بنك، تقارير)
  int _tab = -1;
  late final LedgerRepository _ledger;
  late final ShopRepository _shop;
  late final BackupRepository _backup;
  Future<_DashboardData>? _dashboardFuture;
  bool _backingUp = false;

  @override
  void initState() {
    super.initState();
    _ledger = LedgerRepository(widget.service);
    _shop = ShopRepository(widget.service);
    _backup = BackupRepository(widget.service);
    _dashboardFuture = _loadDashboard();
  }

  Future<_DashboardData> _loadDashboard() async {
    final today = isoDate(DateTime.now());
    final results = await Future.wait<double>([
      _ledger.homeBalance(),
      _ledger.bankBalance(),
      _ledger.savingsBalance(),
      _ledger.pendingBalance(),
    ]);
    final shopView = await _shop.getDay(today);
    final homeView = await _ledger.homeDayView(today);
    final recent = await _ledger.recentOperations(limit: 6);
    final shopNet = shopView.exists ? shopView.net : 0.0;
    return _DashboardData(
      home: results[0],
      bank: results[1],
      savings: results[2],
      pending: results[3],
      shopToday: shopView.lacisToday,
      todayIncome: homeView.totalIncome + (shopView.exists ? shopView.dailyProfit : 0.0),
      todayExpenses: homeView.expenses + homeView.purchases + (shopView.exists ? shopView.expensesTotal + shopView.goodsTotal : 0.0),
      todayNet: shopNet + (homeView.totalIncome - homeView.expenses - homeView.purchases),
      recentOps: recent,
    );
  }

  void _refreshDashboard() {
    setState(() {
      _dashboardFuture = _loadDashboard();
    });
  }

  void _selectTab(int index) {
    setState(() => _tab = index);
    if (index == -1) _refreshDashboard();
  }

  void _goDashboard() => _selectTab(-1);

  Future<void> _quickBackup() async {
    if (_backingUp) return;
    setState(() => _backingUp = true);
    try {
      final dir = await getTemporaryDirectory();
      final stamp = isoDate(DateTime.now()).replaceAll('-', '');
      final path = p.join(dir.path, 'hesabati_backup_$stamp.json');
      await _backup.exportJsonTo(path);
      if (!mounted) return;
      await Share.shareXFiles([XFile(path)], subject: 'Hesabati backup');
      if (mounted) showSnack(context, S.backupShared);
    } catch (_) {
      if (mounted) showSnack(context, S.errorGeneric, isError: true);
    } finally {
      if (mounted) setState(() => _backingUp = false);
    }
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          service: widget.service,
          auth: widget.auth,
          account: widget.account,
          onLoggedOut: widget.onLoggedOut,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: nightOf(context) ? kNightBg : kIvory,
      body: IndexedStack(
        index: _tab + 1, // dashboard = 0
        children: [
          _buildDashboard(),
          ShopScreen(service: widget.service, onDashboard: _goDashboard),
          HomeBoxScreen(service: widget.service, onDashboard: _goDashboard),
          BankScreen(service: widget.service, onDashboard: _goDashboard),
          ReportsScreen(service: widget.service, onDashboard: _goDashboard),
        ],
      ),
      bottomNavigationBar: HesabatiBottomBar(activeIndex: _tab, onSelect: _selectTab),
    );
  }

  // ---------------- لوحة القيادة ----------------

  Widget _buildDashboard() {
    return FutureBuilder<_DashboardData>(
      future: _dashboardFuture,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final loading = snapshot.connectionState != ConnectionState.done;
        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _buildHeader()),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  _buildTotalCard(data, loading),
                  const SizedBox(height: 16),
                  _buildBalanceGrid(data, loading),
                  const SizedBox(height: 16),
                  _buildTodaySummary(data, loading),
                  const SizedBox(height: 16),
                  _buildRecentOps(data, loading),
                ]),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildHeader() {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(16, MediaQuery.of(context).padding.top + 14, 8, 22),
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [kEmerald, kEmeraldDark],
        ),
        borderRadius: BorderRadius.vertical(bottom: Radius.circular(30)),
      ),
      child: Row(
        children: [
          const AppLogo(size: 52, withGlow: false),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Hesabati',
                  style: TextStyle(
                    color: kGold,
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.1,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${S.greeting}، ${widget.account.name}',
                  style: TextStyle(color: kWhite.withValues(alpha: 0.82), fontSize: 11.5, fontWeight: FontWeight.w600),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const LanguageToggle(compact: true),
          IconButton(
            tooltip: S.backupAction,
            onPressed: _backingUp ? null : _quickBackup,
            icon: _backingUp
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2, color: kGold),
                  )
                : const Icon(Icons.ios_share_rounded, color: kWhite),
          ),
          IconButton(
            tooltip: S.settingsTitle,
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_rounded, color: kWhite),
          ),
        ],
      ),
    );
  }

  Widget _buildTotalCard(_DashboardData? data, bool loading) {
    final total = data?.total ?? 0;
    return PremiumCard(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: [
          Container(
            width: 54,
            height: 54,
            decoration: BoxDecoration(
              color: kGold.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Icon(Icons.account_balance_wallet_rounded, color: Color(0xFF8A6D1B), size: 28),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(S.totalsBox, style: TextStyle(fontSize: 12, color: nightOf(context) ? kNightMuted : kMuted, fontWeight: FontWeight.w700)),
                const SizedBox(height: 3),
                loading
                    ? const SizedBox(height: 26, width: 120, child: LinearProgressIndicator(minHeight: 3, color: kGold))
                    : Text(
                        fmtMoney(total),
                        textDirection: TextDirection.ltr,
                        style: TextStyle(fontSize: 24, fontWeight: FontWeight.w900, color: nightOf(context) ? kNightText : kEmeraldDark),
                      ),
              ],
            ),
          ),
          IconButton(
            onPressed: _refreshDashboard,
            icon: Icon(Icons.refresh_rounded, color: nightOf(context) ? kNightMuted : kMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildBalanceGrid(_DashboardData? data, bool loading) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double width = (constraints.maxWidth - 12) / 2;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            SizedBox(
              width: width,
              child: BalanceTile(
                icon: Icons.storefront_rounded,
                label: S.balanceShop,
                amount: data?.shopToday ?? 0,
                accent: const Color(0xFFB08423),
                onTap: () => _selectTab(0),
              ),
            ),
            SizedBox(
              width: width,
              child: BalanceTile(
                icon: Icons.home_rounded,
                label: S.balanceHome,
                amount: data?.home ?? 0,
                accent: nightOf(context) ? kNightEmerald : kEmerald,
                onTap: () => _selectTab(1),
              ),
            ),
            SizedBox(
              width: width,
              child: BalanceTile(
                icon: Icons.account_balance_rounded,
                label: S.balanceBank,
                amount: data?.bank ?? 0,
                accent: const Color(0xFF1D5C8A),
                onTap: () => _selectTab(2),
              ),
            ),
            SizedBox(
              width: width,
              child: BalanceTile(
                icon: Icons.savings_rounded,
                label: S.balanceSavings,
                amount: data?.savings ?? 0,
                accent: const Color(0xFF6C3FA0),
              ),
            ),
            SizedBox(
              width: width,
              child: BalanceTile(
                icon: Icons.credit_card_rounded,
                label: S.balanceTpe,
                amount: data?.pending ?? 0,
                accent: const Color(0xFFB0551F),
                onTap: () => _selectTab(2),
              ),
            ),
            SizedBox(
              width: width,
              child: BalanceTile(
                icon: Icons.pie_chart_rounded,
                label: S.navReports,
                amount: data?.todayNet ?? 0,
                accent: nightOf(context) ? kNightEmerald : kEmeraldDark,
                onTap: () => _selectTab(3),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildTodaySummary(_DashboardData? data, bool loading) {
    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(icon: Icons.today_rounded, title: S.todaySummary),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(child: _summaryStat(S.todayIncome, data?.todayIncome ?? 0, darkSafeGood(context))),
              Container(width: 1, height: 46, color: nightOf(context) ? kNightBorder : const Color(0x14033629)),
              Expanded(child: _summaryStat(S.todayExpenses, data?.todayExpenses ?? 0, darkSafeBad(context))),
              Container(width: 1, height: 46, color: nightOf(context) ? kNightBorder : const Color(0x14033629)),
              Expanded(child: _summaryStat(S.todayNet, data?.todayNet ?? 0, nightOf(context) ? kNightText : kEmeraldDark)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _summaryStat(String label, double amount, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10.5, color: nightOf(context) ? kNightMuted : kMuted, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 5),
          Text(
            fmtMoney(amount),
            textDirection: TextDirection.ltr,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w900, color: color),
          ),
        ],
      ),
    );
  }

  Widget _buildRecentOps(_DashboardData? data, bool loading) {
    final ops = data?.recentOps ?? const <OpEntry>[];
    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SectionHeader(icon: Icons.receipt_long_rounded, title: S.latestOperations),
          const SizedBox(height: 10),
          if (loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 22),
              child: Center(child: CircularProgressIndicator(strokeWidth: 2.4, color: kGold)),
            )
          else if (ops.isEmpty)
            EmptyState(icon: Icons.receipt_long_outlined, message: S.noOperations)
          else
            for (final op in ops) _opTile(op),
        ],
      ),
    );
  }

  Widget _opTile(OpEntry op) {
    final (icon, tint, label) = _opVisual(context, op.kind);
    String? subtitle;
    final parsed = DateTime.tryParse(op.date);
    subtitle = parsed != null ? formatDateLong(parsed) : op.date;
    if (op.note != null && op.note!.isNotEmpty) {
      subtitle = '$subtitle · ${op.note}';
    }
    return OpTile(
      icon: icon,
      tint: tint,
      title: label,
      subtitle: subtitle,
      amount: op.amount,
      showSign: true,
    );
  }

  (IconData, Color, String) _opVisual(BuildContext context, String kind) {
    final night = nightOf(context);
    final cGood = night ? const Color(0xFF5BD49A) : kGood;
    final cBad = night ? const Color(0xFFFF8A70) : kBad;
    final cMuted = night ? kNightMuted : kMuted;
    switch (kind) {
      case 'shop_profit':
        return (Icons.storefront_rounded, const Color(0xFFB08423), S.opShopProfit);
      case 'shop_expense':
        return (Icons.storefront_rounded, cBad, S.opShopExpense);
      case 'shop_goods':
        return (Icons.inventory_2_rounded, cBad, S.opShopGoods);
      case 'home_income':
        return (Icons.home_rounded, cGood, S.opHomeIncome);
      case 'home_expense':
        return (Icons.home_rounded, cBad, S.opHomeExpense);
      case 'home_purchase':
        return (Icons.shopping_bag_rounded, cBad, S.opHomePurchase);
      case 'bank_deposit':
        return (Icons.arrow_downward_rounded, cGood, S.opBankDeposit);
      case 'bank_withdrawal':
        return (Icons.arrow_upward_rounded, cBad, S.opBankWithdrawal);
      case 'pending_settle':
        return (Icons.credit_card_rounded, cGood, S.opPendingSettle);
      case 'pending_in':
        return (Icons.credit_card_rounded, const Color(0xFFB0551F), S.opPendingIn);
      case 'home_to_savings':
        return (Icons.savings_rounded, const Color(0xFF6C3FA0), S.opHomeToSavings);
      case 'savings_to_home':
        return (Icons.savings_rounded, cGood, S.opSavingsToHome);
      default:
        return (Icons.swap_horiz_rounded, cMuted, kind);
    }
  }
}
