import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/shop_repository.dart';
import '../transfers/shop_home_transfer_screen.dart';
import '../widgets.dart';

/// صفحة المحل — الدفتر اليومي الموحّد: لاكيس اليوم والبارحة، أجرة العامل، المصاريف، السلع، الربح الصافي، وسجل العمليات
class ShopScreen extends StatefulWidget {
  final DatabaseService service;
  final VoidCallback onDashboard;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onDataChanged;

  const ShopScreen({
    super.key,
    required this.service,
    required this.onDashboard,
    this.onOpenSettings,
    this.onDataChanged,
  });

  @override
  State<ShopScreen> createState() => ShopScreenState();
}

class ShopScreenState extends State<ShopScreen> {
  late final ShopRepository _shop;
  DateTime _date = DateTime.now();

  ShopDayView _view = ShopDayView.zero;
  List<LedgerEntry> _expenses = [];
  List<LedgerEntry> _goods = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _shop = ShopRepository(widget.service);
    _load();
  }

  String get _dateIso => isoDate(_date);

  Future<void> reload() => _load();

  Future<void> _load() async {
    final view = await _shop.getDay(_dateIso);
    final expenses = await _shop.expensesFor(_dateIso);
    final goods = await _shop.goodsFor(_dateIso);
    if (!mounted) return;
    setState(() {
      _view = view;
      _expenses = expenses;
      _goods = goods;
      _loading = false;
    });
  }

  void _notifyChanged() {
    widget.onDataChanged?.call();
  }

  Future<void> _editLacisToday() async {
    final val = await showSingleValueDialog(
      context,
      title: S.lacisToday,
      icon: Icons.monetization_on_rounded,
      initialValue: _view.lacisToday,
    );
    if (val == null) return;
    try {
      await _shop.saveDay(
        date: _dateIso,
        lacisToday: val,
        worker: _view.worker,
        dailyProfit: _view.dailyProfit,
      );
      await _load();
      _notifyChanged();
      if (mounted) showSnack(context, S.daySaved);
    } catch (e) {
      if (mounted) showSnack(context, e.toString(), isError: true);
    }
  }

  Future<void> _editWorker() async {
    final val = await showSingleValueDialog(
      context,
      title: S.workerWeeklyCard,
      icon: Icons.person_rounded,
      initialValue: _view.worker,
    );
    if (val == null) return;
    try {
      await _shop.saveDay(
        date: _dateIso,
        lacisToday: _view.lacisToday,
        worker: val,
        dailyProfit: _view.dailyProfit,
      );
      await _load();
      _notifyChanged();
      if (mounted) showSnack(context, S.daySaved);
    } catch (e) {
      if (mounted) showSnack(context, e.toString(), isError: true);
    }
  }

  Future<void> _openExpensesSheet() async {
    await showCategoryEntriesSheet(
      context,
      title: S.shopExpensesCard,
      icon: Icons.receipt_long_rounded,
      accent: kEmerald,
      loadEntries: () => _shop.expensesFor(_dateIso),
      onAdd: (a, n) async {
        await _shop.addExpense(_dateIso, a, n);
        await _load();
        _notifyChanged();
      },
      onUpdate: (entry, a, n) async {
        await _shop.updateExpense(entry.id!, a, n);
        await _load();
        _notifyChanged();
      },
      onDelete: (entry) async {
        await _shop.deleteExpense(entry.id!);
        await _load();
        _notifyChanged();
      },
    );
  }

  Future<void> _openGoodsSheet() async {
    await showCategoryEntriesSheet(
      context,
      title: S.goodsPurchasesCard,
      icon: Icons.inventory_2_rounded,
      accent: const Color(0xFFC29024),
      loadEntries: () => _shop.goodsFor(_dateIso),
      onAdd: (a, n) async {
        await _shop.addGoods(_dateIso, a, n);
        await _load();
        _notifyChanged();
      },
      onUpdate: (entry, a, n) async {
        await _shop.updateGoods(entry.id!, a, n);
        await _load();
        _notifyChanged();
      },
      onDelete: (entry) async {
        await _shop.deleteGoods(entry.id!);
        await _load();
        _notifyChanged();
      },
    );
  }

  Future<void> _openTransferScreen() async {
    final transferred = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ShopHomeTransferScreen(
          service: widget.service,
          initialDate: _date,
        ),
      ),
    );
    if (transferred == true && mounted) {
      await _load();
      _notifyChanged();
    }
  }

  Future<void> _editDailyProfitDirect() async {
    final val = await showSingleValueDialog(
      context,
      title: S.dailyProfit,
      icon: Icons.swap_horiz_rounded,
      initialValue: _view.dailyProfit,
    );
    if (val == null) return;
    try {
      await _shop.saveDay(
        date: _dateIso,
        lacisToday: _view.lacisToday,
        worker: _view.worker,
        dailyProfit: val,
      );
      await _load();
      _notifyChanged();
      if (mounted) showSnack(context, S.daySaved);
    } catch (e) {
      if (mounted) showSnack(context, e.toString(), isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);

    return Scaffold(
      backgroundColor: night ? kNightBg : kIvory,
      body: Column(
        children: [
          UnifiedPageHeader(
            title: S.navShop,
            subtitle: S.shopHeaderSubtitle,
            icon: Icons.storefront_rounded,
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
                        // 1) البطاقة البارزة لمجموع لاكيس اليوم
                        HeroBalanceCard(
                          label: S.lacisToday,
                          amount: _view.lacisToday,
                          icon: Icons.bar_chart_rounded,
                          subtitle: S.tapToEditHint,
                          onTap: _editLacisToday,
                        ),
                        const SizedBox(height: 12),

                        // 2) شبكة البطاقات الست (3 صفوف × عمودان) كما في التصميم المرجعي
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
                                    title: S.cashTodayCard,
                                    amount: _view.lacisToday,
                                    icon: Icons.monetization_on_rounded,
                                    iconColor: const Color(0xFFC29024),
                                    onTap: _editLacisToday,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: UnifiedMetricCard(
                                    title: S.cashYesterdayCard,
                                    amount: _view.prevLacis,
                                    icon: Icons.paid_outlined,
                                    iconColor: const Color(0xFFC29024),
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: UnifiedMetricCard(
                                    title: S.workerWeeklyCard,
                                    amount: _view.worker,
                                    icon: Icons.person_rounded,
                                    iconColor: kEmerald,
                                    onTap: _editWorker,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: UnifiedMetricCard(
                                    title: S.shopExpensesCard,
                                    amount: _view.expensesTotal,
                                    icon: Icons.receipt_long_rounded,
                                    iconColor: kEmerald,
                                    badge: _expenses.isEmpty ? null : '${_expenses.length}',
                                    onTap: _openExpensesSheet,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: UnifiedMetricCard(
                                    title: S.netProfitCard,
                                    amount: _view.net,
                                    icon: Icons.emoji_events_rounded,
                                    highlighted: true,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: UnifiedMetricCard(
                                    title: S.goodsPurchasesCard,
                                    amount: _view.goodsTotal,
                                    icon: Icons.inventory_2_rounded,
                                    iconColor: const Color(0xFFC29024),
                                    badge: _goods.isEmpty ? null : '${_goods.length}',
                                    onTap: _openGoodsSheet,
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: 12),

                        // 3) اختصار التحويل من المحل إلى البيت
                        PremiumCard(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                          child: Row(
                            children: [
                              Container(
                                width: 42,
                                height: 42,
                                decoration: BoxDecoration(
                                  color: kGold.withValues(alpha: 0.16),
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                child: const Icon(Icons.swap_horiz_rounded, color: Color(0xFF8A6D1B), size: 24),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      S.transferShopHomeTitle,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 13.5,
                                        color: night ? kNightText : kEmeraldDark,
                                      ),
                                    ),
                                    Text(
                                      fmtMoney(_view.dailyProfit),
                                      textDirection: TextDirection.ltr,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 14,
                                        color: night ? kNightGold : const Color(0xFF8A6D1B),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                tooltip: S.edit,
                                onPressed: _editDailyProfitDirect,
                                icon: Icon(Icons.edit_outlined, size: 20, color: night ? kNightMuted : kMuted),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _openTransferScreen,
                                icon: const Icon(Icons.send_rounded, size: 17),
                                label: Text(S.transferFromShopCard, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                                style: FilledButton.styleFrom(
                                  backgroundColor: kEmerald,
                                  foregroundColor: kWhite,
                                  minimumSize: const Size(0, 40),
                                  padding: const EdgeInsets.symmetric(horizontal: 12),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),

                        // 4) سجل عمليات المحل لليوم مع الإضافة والتعديل
                        _buildOperationsLog(context),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildOperationsLog(BuildContext context) {
    final night = nightOf(context);
    final hasAny = _expenses.isNotEmpty || _goods.isNotEmpty || _view.worker > 0 || _view.dailyProfit != 0;

    return PremiumCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: SectionHeader(
                  icon: Icons.history_edu_rounded,
                  title: S.shopOpsLogTitle,
                ),
              ),
              TextButton.icon(
                onPressed: _openExpensesSheet,
                icon: const Icon(Icons.add_rounded, size: 17),
                label: Text(S.shopExpenses, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
              ),
              TextButton.icon(
                onPressed: _openGoodsSheet,
                icon: const Icon(Icons.add_rounded, size: 17),
                label: Text(S.goodsTotalLabel, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (!hasAny)
            EmptyState(icon: Icons.receipt_long_outlined, message: S.noShopOpsToday)
          else ...[
            if (_view.worker > 0)
              _buildFixedLogRow(
                context,
                icon: Icons.person_rounded,
                tint: kEmerald,
                title: S.workerWeeklyCard,
                amount: _view.worker,
                onEdit: _editWorker,
              ),
            if (_view.dailyProfit != 0)
              _buildFixedLogRow(
                context,
                icon: Icons.swap_horiz_rounded,
                tint: const Color(0xFFC29024),
                title: S.opShopProfit,
                amount: _view.dailyProfit,
                onEdit: _editDailyProfitDirect,
              ),
            for (final e in _expenses)
              _buildEditableLogRow(
                context,
                entry: e,
                categoryLabel: S.shopExpensesCard,
                icon: Icons.receipt_long_rounded,
                tint: night ? kNightError : kBad,
                onUpdate: (a, n) async {
                  await _shop.updateExpense(e.id!, a, n);
                  await _load();
                  _notifyChanged();
                },
                onDelete: () async {
                  await _shop.deleteExpense(e.id!);
                  await _load();
                  _notifyChanged();
                },
              ),
            for (final g in _goods)
              _buildEditableLogRow(
                context,
                entry: g,
                categoryLabel: S.goodsPurchasesCard,
                icon: Icons.inventory_2_rounded,
                tint: const Color(0xFFC29024),
                onUpdate: (a, n) async {
                  await _shop.updateGoods(g.id!, a, n);
                  await _load();
                  _notifyChanged();
                },
                onDelete: () async {
                  await _shop.deleteGoods(g.id!);
                  await _load();
                  _notifyChanged();
                },
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildFixedLogRow(
    BuildContext context, {
    required IconData icon,
    required Color tint,
    required String title,
    required double amount,
    required VoidCallback onEdit,
  }) {
    final night = nightOf(context);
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
            child: Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: night ? kNightText : kEmeraldDark,
              ),
            ),
          ),
          Text(
            fmtMoney(amount),
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13.5,
              color: night ? kNightText : kEmeraldDark,
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: S.edit,
            onPressed: onEdit,
            icon: Icon(Icons.edit_rounded, size: 18, color: night ? kNightEmerald : kEmerald),
          ),
        ],
      ),
    );
  }

  Widget _buildEditableLogRow(
    BuildContext context, {
    required LedgerEntry entry,
    required String categoryLabel,
    required IconData icon,
    required Color tint,
    required Future<void> Function(double amount, String? note) onUpdate,
    required Future<void> Function() onDelete,
  }) {
    final night = nightOf(context);
    final hasNote = entry.note != null && entry.note!.trim().isNotEmpty;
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
                  hasNote ? entry.note! : categoryLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: night ? kNightText : kEmeraldDark,
                  ),
                ),
                if (hasNote)
                  Text(
                    categoryLabel,
                    style: TextStyle(fontSize: 10.5, color: night ? kNightMuted : kMuted),
                  ),
              ],
            ),
          ),
          Text(
            fmtMoney(entry.amount),
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13.5,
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
