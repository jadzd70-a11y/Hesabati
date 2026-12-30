import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/ledger_repository.dart';
import '../../data/shop_repository.dart';
import '../transfers/shop_home_transfer_screen.dart';
import '../widgets.dart';

/// صفحة البيت — رصيد صندوق البيت، التحويل من المحل، مداخيل أخرى، المصروفات، المشتريات، السلع، والمدخرات المستقلة
class HomeBoxScreen extends StatefulWidget {
  final DatabaseService service;
  final VoidCallback onDashboard;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onDataChanged;

  const HomeBoxScreen({
    super.key,
    required this.service,
    required this.onDashboard,
    this.onOpenSettings,
    this.onDataChanged,
  });

  @override
  State<HomeBoxScreen> createState() => HomeBoxScreenState();
}

class HomeBoxScreenState extends State<HomeBoxScreen> {
  late final LedgerRepository _ledger;
  DateTime _date = DateTime.now();

  HomeDayView? _view;
  double _homeBalance = 0;
  double _balanceOnDate = 0;
  double _savingsBalance = 0;
  List<LedgerEntry> _income = [];
  List<LedgerEntry> _expensesAll = [];
  List<LedgerEntry> _purchases = [];
  List<LedgerEntry> _goodsAll = [];
  List<LedgerEntry> _savingsMoves = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _ledger = LedgerRepository(widget.service);
    _load();
  }

  String get _dateIso => isoDate(_date);

  Future<void> reload() => _load();

  /// الانتقال إلى تاريخ محدد (نفس مسار منتقي التاريخ) — عرض فقط.
  Future<void> goToDate(DateTime date) async {
    setState(() {
      _date = date;
      _loading = true;
    });
    await _load();
  }

  void _notifyChanged() {
    widget.onDataChanged?.call();
  }

  Future<void> _load() async {
    final view = await _ledger.homeDayView(_dateIso);
    final home = await _ledger.homeBalance();
    final balanceOn = await _ledger.homeBalanceOn(_dateIso);
    final savings = await _ledger.savingsBalance();
    final income = await _ledger.homeIncomeFor(_dateIso);
    final expenses = await _ledger.homeExpensesAllFor(_dateIso);
    final purchases = await _ledger.homePurchasesFor(_dateIso);
    final goods = await _ledger.homeGoodsFor(_dateIso);
    final moves = await _ledger.savingsMovesFor(_dateIso);
    if (!mounted) return;
    setState(() {
      _view = view;
      _homeBalance = home;
      _balanceOnDate = balanceOn;
      _savingsBalance = savings;
      _income = income;
      _expensesAll = expenses;
      _purchases = purchases;
      _goodsAll = goods;
      _savingsMoves = moves;
      _loading = false;
    });
  }

  Future<void> _openTransferShortcut() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ShopHomeTransferScreen(
          service: widget.service,
          initialDate: _date,
        ),
      ),
    );
    if (ok == true && mounted) {
      await _load();
      _notifyChanged();
    }
  }

  Future<void> _openIncomeSheet() async {
    await showCategoryEntriesSheet(
      context,
      title: S.otherIncome,
      icon: Icons.monetization_on_rounded,
      accent: const Color(0xFFC29024),
      loadEntries: () => _ledger.homeIncomeFor(_dateIso),
      onAdd: (a, n) async {
        await _ledger.addHomeOtherIncome(_dateIso, a, n);
        await _load();
        _notifyChanged();
      },
      onUpdate: (e, a, n) async {
        await _ledger.updateHomeOtherIncome(e.id!, a, n);
        await _load();
        _notifyChanged();
      },
      onDelete: (e) async {
        await _ledger.deleteHomeOtherIncome(e.id!);
        await _load();
        _notifyChanged();
      },
    );
  }

  Future<void> _openExpensesSheet() async {
    await showCategoryEntriesSheet(
      context,
      title: S.homeExpenses,
      icon: Icons.shopping_cart_checkout_rounded,
      accent: kEmerald,
      loadEntries: () => _ledger.homeExpensesAllFor(_dateIso),
      onAdd: (a, n) async {
        await _ledger.addHomeExpense(_dateIso, a, n);
        await _load();
        _notifyChanged();
      },
      onUpdate: (e, a, n) async {
        if (e.source == 'bank') {
          await _ledger.updateTransferEntry(e.id!, a, n);
        } else {
          await _ledger.updateHomeExpense(e.id!, a, n);
        }
        await _load();
        _notifyChanged();
      },
      onDelete: (e) async {
        if (e.source == 'bank') {
          await _ledger.deleteTransferEntry(e.id!);
        } else {
          await _ledger.deleteHomeExpense(e.id!);
        }
        await _load();
        _notifyChanged();
      },
    );
  }

  Future<void> _openPurchasesSheet() async {
    await showCategoryEntriesSheet(
      context,
      title: S.homePurchases,
      icon: Icons.shopping_cart_rounded,
      accent: kEmerald,
      loadEntries: () => _ledger.homePurchasesFor(_dateIso),
      onAdd: (a, n) async {
        await _ledger.addHomePurchase(_dateIso, a, n);
        await _load();
        _notifyChanged();
      },
      onUpdate: (e, a, n) async {
        await _ledger.updateHomePurchase(e.id!, a, n);
        await _load();
        _notifyChanged();
      },
      onDelete: (e) async {
        await _ledger.deleteHomePurchase(e.id!);
        await _load();
        _notifyChanged();
      },
    );
  }

  Future<void> _openGoodsSheet() async {
    await showCategoryEntriesSheet(
      context,
      title: S.homeGoodsCard,
      icon: Icons.inventory_2_rounded,
      accent: const Color(0xFFC29024),
      loadEntries: () => _ledger.homeGoodsFor(_dateIso),
      onAdd: (a, n) async {
        await _ledger.addHomeGoods(_dateIso, a, n);
        await _load();
        _notifyChanged();
      },
      onUpdate: (e, a, n) async {
        if (e.source == 'bank') {
          await _ledger.updateTransferEntry(e.id!, a, n);
        } else {
          await _ledger.updateHomeGoods(e.id!, a, n);
        }
        await _load();
        _notifyChanged();
      },
      onDelete: (e) async {
        if (e.source == 'bank') {
          await _ledger.deleteTransferEntry(e.id!);
        } else {
          await _ledger.deleteHomeGoods(e.id!);
        }
        await _load();
        _notifyChanged();
      },
    );
  }

  Future<void> _openSavingsAction({required bool isDeposit}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AmountDialog(
        title: isDeposit ? S.savingsDeposit : S.savingsWithdraw,
        icon: Icons.savings_rounded,
        gold: !isDeposit,
        confirmLabel: isDeposit ? S.savingsDeposit : S.savingsWithdraw,
        onSubmit: (a, n) => isDeposit
            ? _ledger.savingsDeposit(date: _dateIso, amount: a, note: n)
            : _ledger.savingsWithdraw(date: _dateIso, amount: a, note: n),
      ),
    );
    if (ok == true && mounted) {
      await _load();
      _notifyChanged();
      if (mounted) await showHesabatiSuccessDialog(context);
    }
  }

  /// كشف اليوم المختار: بداية/مداخيل/مصاريف/تحويلات/نهاية + الرصيد التراكمي.
  ///
  /// كل الأرقام مقروءة من السجلات الفعلية؛ تغيير التاريخ عرض فقط ولا يكتب شيئاً.
  Widget _buildHistoricalStatement(BuildContext context, HomeDayView? view) {
    final night = nightOf(context);
    final surface = night ? kNightSurface : kWhite;
    final border = night ? kNightBorder : const Color(0xFFE4DEC9);
    final end = view?.endBalance ?? 0;
    return Container(
      key: const Key('home_statement'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.receipt_long_rounded, size: 18, color: kEmerald),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  'كشف يوم ${formatDateLong(_date)}',
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: kGold.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: const Text('تاريخي',
                    style: TextStyle(fontSize: 10, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          _statementRow(context, 'رصيد بداية اليوم', view?.prevBalance ?? 0),
          _statementRow(context, 'مجموع المداخيل', view?.incomesTotal ?? 0),
          _statementRow(context, 'مجموع المصاريف', view?.cashExpenses ?? 0, negative: true),
          _statementRow(context, 'التحويلات الداخلة', view?.transfersIn ?? 0),
          _statementRow(context, 'التحويلات الخارجة', view?.transfersOut ?? 0, negative: true),
          const Divider(height: 14),
          Row(
            children: [
              const Expanded(
                child: Text('رصيد نهاية اليوم',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w900)),
              ),
              Text(
                fmtMoney(end),
                key: const Key('home_statement_end'),
                textDirection: TextDirection.ltr,
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w900, color: kEmerald),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              const Expanded(
                child: Text('المجموع التراكمي الحقيقي حتى هذا التاريخ',
                    style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700)),
              ),
              Text(
                fmtMoney(_balanceOnDate),
                key: const Key('home_statement_cumulative'),
                textDirection: TextDirection.ltr,
                style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: night ? kNightGold : kEmeraldDark),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Text(
            'التحويلات بين المحل والبيت والبنك والمدخرات ليست دخلاً جديداً. '
            'أرصدة الأيام لا تُجمع فوق بعضها: التراكمي يُحسب من الرصيد الافتتاحي والعمليات الفعلية فقط.',
            style: TextStyle(
              fontSize: 10,
              height: 1.5,
              color: night ? kNightMuted : const Color(0xFF6B6656),
            ),
          ),
        ],
      ),
    );
  }

  Widget _statementRow(BuildContext context, String label, double value,
      {bool negative = false}) {
    final night = nightOf(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Expanded(
            child: Text(label,
                style: TextStyle(
                    fontSize: 11.5,
                    color: night ? kNightMuted : const Color(0xFF4A4538))),
          ),
          Text(
            '${negative && value > 0 ? '−' : ''}${fmtMoney(value)}',
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: negative && value > 0
                  ? const Color(0xFFB3261E)
                  : (night ? kNightText : const Color(0xFF1F2A24)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    final view = _view;

    return Scaffold(
      backgroundColor: night ? kNightBg : kIvory,
      body: Column(
        children: [
          UnifiedPageHeader(
            title: S.navHome,
            subtitle: S.homeHeaderSubtitle,
            icon: Icons.home_rounded,
            onLeading: widget.onDashboard,
            leadingIcon: Icons.grid_view_rounded,
            leadingTooltip: S.dashboardTitle,
            onSettings: widget.onOpenSettings,
            date: _date,
            onDateChanged: (d) {
              setState(() {
                _date = d;
                _loading = true;
              });
              _load();
            },
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(color: kEmerald))
                : RefreshIndicator(
                    color: kEmerald,
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 26),
                      children: [
                        // 1) البطاقة البارزة لرصيد صندوق البيت
                        HeroBalanceCard(
                          label: S.homeBalance,
                          amount: view?.endBalance ?? _homeBalance,
                          icon: Icons.home_rounded,
                          subtitle:
                              '${S.prevBalance}: ${fmtMoney(view?.prevBalance ?? 0)}',
                        ),
                        const SizedBox(height: 10),
                        _buildHistoricalStatement(context, view),
                        const SizedBox(height: 12),

                        // 2) الشبكة الموحدة: مداخيل أخرى | تحويل من المحل | مشتريات البيت | مصروفات البيت
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final cardWidth = (constraints.maxWidth - 10) / 2;
                            return Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                SizedBox(
                                  width: cardWidth,
                                  child: UnifiedMetricCard(
                                    title: S.otherIncome,
                                    amount: view?.otherIncome ?? 0,
                                    icon: Icons.monetization_on_rounded,
                                    iconColor: const Color(0xFFC29024),
                                    onTap: _openIncomeSheet,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: UnifiedMetricCard(
                                    title: S.transferFromShopCard,
                                    amount: view?.fromShop ?? 0,
                                    icon: Icons.swap_horiz_rounded,
                                    iconColor: kEmerald,
                                    onTap: _openTransferShortcut,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: UnifiedMetricCard(
                                    title: S.homePurchases,
                                    amount: view?.purchases ?? 0,
                                    icon: Icons.shopping_cart_rounded,
                                    iconColor: kEmerald,
                                    onTap: _openPurchasesSheet,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: UnifiedMetricCard(
                                    title: S.homeExpenses,
                                    amount: view?.totalExpenses ?? 0,
                                    icon: Icons.shopping_bag_rounded,
                                    iconColor: kEmerald,
                                    badge: (view?.bankExpenses ?? 0) > 0
                                        ? '${S.fromBankBadge}: ${fmtMoney(view!.bankExpenses)}'
                                        : null,
                                    onTap: _openExpensesSheet,
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: 10),

                        // 3) بطاقة السلع (من الصندوق أو المرتبطة بسحب البنك تلقائياً)
                        UnifiedMetricCard(
                          title: S.homeGoodsCard,
                          amount: view?.goods ?? 0,
                          icon: Icons.inventory_2_rounded,
                          iconColor: const Color(0xFFC29024),
                          badge: (view?.bankGoods ?? 0) > 0
                              ? '${S.fromBankBadge}: ${fmtMoney(view!.bankGoods)}'
                              : null,
                          onTap: _openGoodsSheet,
                        ),
                        const SizedBox(height: 12),

                        // 4) بطاقة المدخرات المستقلة (لا تدخل في البنك)
                        _buildSavingsBanner(context),
                        const SizedBox(height: 14),

                        // 5) سجل عمليات البيت لليوم مع الإضافة والتعديل
                        _buildHomeOperationsLog(context),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildSavingsBanner(BuildContext context) {
    final night = nightOf(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: night
            ? LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: [kNightGoldSoft, kNightSurface],
              )
            : const LinearGradient(
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
                colors: [Color(0xFFF6E4B7), Color(0xFFEFD698)],
              ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: kGold.withValues(alpha: 0.45),
        ),
        boxShadow: const [
          BoxShadow(color: Color(0x14033629), blurRadius: 14, offset: Offset(0, 6)),
        ],
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: kEmerald.withValues(alpha: night ? 0.28 : 0.14),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(
                  Icons.savings_rounded,
                  size: 34,
                  color: night ? kNightEmerald : kEmerald,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      '${S.homeSavingsBannerTitle} • ${S.savingsTitle}',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                        color: night ? kNightText : kEmeraldDark,
                      ),
                    ),
                    const SizedBox(height: 4),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        fmtMoney(_savingsBalance),
                        textDirection: TextDirection.ltr,
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 23,
                          color: night ? kNightGold : kEmeraldDark,
                        ),
                      ),
                    ),
                    Text(
                      S.savingsNoBankHint,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: night ? kNightMuted : const Color(0xFF5A4C24),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () => _openSavingsAction(isDeposit: true),
                  icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                  label: Text(S.savingsDeposit, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                  style: FilledButton.styleFrom(
                    backgroundColor: kEmerald,
                    foregroundColor: kWhite,
                    minimumSize: const Size.fromHeight(44),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () => _openSavingsAction(isDeposit: false),
                  icon: const Icon(Icons.remove_circle_outline_rounded, size: 18),
                  label: Text(S.savingsWithdraw, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: night ? kNightText : kEmeraldDark,
                    side: BorderSide(color: night ? kNightBorder : kEmeraldDark.withValues(alpha: 0.45)),
                    minimumSize: const Size.fromHeight(44),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildHomeOperationsLog(BuildContext context) {
    final night = nightOf(context);
    final fromShop = _view?.fromShop ?? 0;
    final hasAny = fromShop != 0 ||
        _income.isNotEmpty ||
        _expensesAll.isNotEmpty ||
        _purchases.isNotEmpty ||
        _goodsAll.isNotEmpty ||
        _savingsMoves.isNotEmpty;

    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionHeader(
            icon: Icons.history_edu_rounded,
            title: S.homeOpsLogTitle,
            trailing: IconButton(
              tooltip: S.transferShopHomeTitle,
              onPressed: _openTransferShortcut,
              icon: Icon(Icons.swap_horiz_rounded, color: night ? kNightEmerald : kEmerald),
            ),
          ),
          const SizedBox(height: 8),
          if (!hasAny)
            EmptyState(icon: Icons.receipt_long_outlined, message: S.noHomeOpsToday)
          else ...[
            if (fromShop != 0)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      decoration: BoxDecoration(
                        color: kGood.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(Icons.storefront_rounded, size: 19, color: darkSafeGood(context)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        S.transferFromShopCard,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                          color: night ? kNightText : kEmeraldDark,
                        ),
                      ),
                    ),
                    Text(
                      '+ ${fmtMoney(fromShop)}',
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                        color: darkSafeGood(context),
                      ),
                    ),
                  ],
                ),
              ),
            for (final inc in _income)
              _logEntryTile(
                context,
                entry: inc,
                category: S.otherIncome,
                icon: Icons.add_circle_rounded,
                tint: darkSafeGood(context),
                positive: true,
                onUpdate: (a, n) async {
                  await _ledger.updateHomeOtherIncome(inc.id!, a, n);
                  await _load();
                  _notifyChanged();
                },
                onDelete: () async {
                  await _ledger.deleteHomeOtherIncome(inc.id!);
                  await _load();
                  _notifyChanged();
                },
              ),
            for (final exp in _expensesAll)
              _logEntryTile(
                context,
                entry: exp,
                category: S.homeExpenses,
                icon: Icons.shopping_bag_rounded,
                tint: darkSafeBad(context),
                positive: false,
                onUpdate: (a, n) async {
                  if (exp.source == 'bank') {
                    await _ledger.updateTransferEntry(exp.id!, a, n);
                  } else {
                    await _ledger.updateHomeExpense(exp.id!, a, n);
                  }
                  await _load();
                  _notifyChanged();
                },
                onDelete: () async {
                  if (exp.source == 'bank') {
                    await _ledger.deleteTransferEntry(exp.id!);
                  } else {
                    await _ledger.deleteHomeExpense(exp.id!);
                  }
                  await _load();
                  _notifyChanged();
                },
              ),
            for (final pur in _purchases)
              _logEntryTile(
                context,
                entry: pur,
                category: S.homePurchases,
                icon: Icons.shopping_cart_rounded,
                tint: darkSafeBad(context),
                positive: false,
                onUpdate: (a, n) async {
                  await _ledger.updateHomePurchase(pur.id!, a, n);
                  await _load();
                  _notifyChanged();
                },
                onDelete: () async {
                  await _ledger.deleteHomePurchase(pur.id!);
                  await _load();
                  _notifyChanged();
                },
              ),
            for (final g in _goodsAll)
              _logEntryTile(
                context,
                entry: g,
                category: S.homeGoodsCard,
                icon: Icons.inventory_2_rounded,
                tint: const Color(0xFFC29024),
                positive: false,
                onUpdate: (a, n) async {
                  if (g.source == 'bank') {
                    await _ledger.updateTransferEntry(g.id!, a, n);
                  } else {
                    await _ledger.updateHomeGoods(g.id!, a, n);
                  }
                  await _load();
                  _notifyChanged();
                },
                onDelete: () async {
                  if (g.source == 'bank') {
                    await _ledger.deleteTransferEntry(g.id!);
                  } else {
                    await _ledger.deleteHomeGoods(g.id!);
                  }
                  await _load();
                  _notifyChanged();
                },
              ),
            for (final mv in _savingsMoves)
              _logEntryTile(
                context,
                entry: mv,
                category: mv.source == 'savings_to_home' ? S.savingsWithdraw : S.savingsDeposit,
                icon: Icons.savings_rounded,
                tint: const Color(0xFF8A6D1B),
                positive: mv.source == 'savings_to_home',
                onUpdate: (a, n) async {
                  await _ledger.updateTransferEntry(mv.id!, a, n);
                  await _load();
                  _notifyChanged();
                },
                onDelete: () async {
                  await _ledger.deleteTransferEntry(mv.id!);
                  await _load();
                  _notifyChanged();
                },
              ),
          ],
        ],
      ),
    );
  }

  Widget _logEntryTile(
    BuildContext context, {
    required LedgerEntry entry,
    required String category,
    required IconData icon,
    required Color tint,
    required bool positive,
    required Future<void> Function(double amount, String? note) onUpdate,
    required Future<void> Function() onDelete,
  }) {
    final night = nightOf(context);
    final hasNote = entry.note != null && entry.note!.trim().isNotEmpty;
    final fromBank = entry.source == 'bank';
    final sign = positive ? '+ ' : '- ';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(11),
            ),
            child: Icon(icon, size: 19, color: tint),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hasNote ? entry.note! : category,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: night ? kNightText : kEmeraldDark,
                  ),
                ),
                Text(
                  fromBank ? '$category · ${S.fromBankBadge}' : category,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: fromBank ? FontWeight.w700 : FontWeight.w500,
                    color: fromBank ? kGold : (night ? kNightMuted : kMuted),
                  ),
                ),
              ],
            ),
          ),
          Text(
            '$sign${fmtMoney(entry.amount)}',
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13,
              color: tint,
            ),
          ),
          if (entry.id != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: S.edit,
              onPressed: () => showEditEntryDialog(
                context,
                title: S.editOperation,
                entry: entry,
                onUpdate: onUpdate,
                onDelete: onDelete,
              ),
              icon: Icon(Icons.edit_rounded, size: 18, color: night ? kNightEmerald : kEmerald),
            ),
        ],
      ),
    );
  }
}
