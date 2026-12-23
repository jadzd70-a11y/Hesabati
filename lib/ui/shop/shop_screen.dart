import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/shop_repository.dart';
import '../widgets.dart';

/// صفحة المحل — هوية بصرية كريمية وزمردية وذهبية مطابقة للمرجع:
/// بطاقتان بارزتان متناسقتان (مجموع لاكيس اليوم + الربح الصافي) وبينهما بطاقات بيضاء/عاجية صغيرة واضحة، مع سجل العمليات الكامل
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
  static const Color _kCardSurface = Color(0xFFFFFEFA);
  static const Color _kCardBorder = Color(0xFFE4DEC9);
  static const Color _kGoldBright = Color(0xFFF0CC6E);
  static const Color _kGoldFrame = Color(0xFFD8AF49);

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

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final current = DateTime(_date.year, _date.month, _date.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: current.isAfter(today) ? today : current,
      firstDate: DateTime(2020),
      lastDate: DateTime(today.year + 2, 12, 31),
    );
    if (picked != null && mounted) {
      setState(() {
        _date = picked;
        _loading = true;
      });
      await _load();
    }
  }

  void _changeDay(DateTime next) {
    setState(() {
      _date = next;
      _loading = true;
    });
    _load();
  }

  Future<void> _editLacisToday() async {
    final val = await showSingleValueDialog(
      context,
      title: S.lacisToday,
      icon: Icons.monetization_on_rounded,
      initialValue: _view.lacisToday,
      helperText: S.lacisTodayHelper,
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

  Future<void> _editCashToday() async {
    final val = await showSingleValueDialog(
      context,
      title: S.cashTodayCard,
      icon: Icons.account_balance_wallet_rounded,
      initialValue: _view.cashToday,
      helperText: S.cashTodayHelper,
    );
    if (val == null) return;
    try {
      await _shop.saveCashToday(
        date: _dateIso,
        cashToday: val,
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
    return Scaffold(
      backgroundColor: appBg(context),
      body: Column(
        children: [
          _buildShopHeader(context),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(color: kEmerald))
                : RefreshIndicator(
                    color: kEmerald,
                    onRefresh: _load,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
                      children: [
                        // 1) البطاقة البارزة الأولى: مجموع لاكيس اليوم (أخضر زمردي + أرقام ذهبية)
                        _buildProminentEmeraldCard(
                          label: S.lacisToday,
                          amount: _view.lacisToday,
                          onTap: _editLacisToday,
                          editable: true,
                          emblem: SizedBox(
                            width: 58,
                            height: 52,
                            child: CustomPaint(painter: _GoldenRisingBarsPainter()),
                          ),
                        ),
                        const SizedBox(height: 12),

                        // لافتة اليوم المغلق: لا سجل، ولا رصيد 0.00، ولا تغيير تاريخي
                        if (_view.isClosedDay) ...[
                          _buildClosedDayBanner(),
                          const SizedBox(height: 12),
                        ],

                        // 2) البطاقات الصغيرة البيضاء/العاجية الواضحة في شبكة متناسقة (عمودان)
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final cardWidth = (constraints.maxWidth - 10) / 2;
                            return Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              children: [
                                SizedBox(
                                  width: cardWidth,
                                  child: _buildSmallShopCard(
                                    title: S.cashTodayCard,
                                    amount: _view.cashToday,
                                    customIcon: SizedBox(
                                      width: 32,
                                      height: 32,
                                      child: CustomPaint(painter: _GoldenCoinsPainter()),
                                    ),
                                    onTap: _editCashToday,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: _buildSmallShopCard(
                                    title: S.prevLacis,
                                    amount: _view.prevLacis,
                                    footnote: _view.previousRecordedDate,
                                    customIcon: SizedBox(
                                      width: 32,
                                      height: 32,
                                      child: CustomPaint(painter: _GoldenCoinsPainter()),
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: _buildSmallShopCard(
                                    title: S.workerWeeklyCard,
                                    amount: _view.worker,
                                    icon: Icons.person_rounded,
                                    iconColor: kEmerald,
                                    onTap: _editWorker,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: _buildSmallShopCard(
                                    title: S.shopExpensesCard,
                                    amount: _view.expensesTotal,
                                    icon: Icons.receipt_long_rounded,
                                    iconColor: kEmerald,
                                    countBadge: _expenses.isEmpty ? null : _expenses.length,
                                    onTap: _openExpensesSheet,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: _buildSmallShopCard(
                                    title: S.goodsPurchasesCard,
                                    amount: _view.goodsTotal,
                                    icon: Icons.inventory_2_rounded,
                                    iconColor: const Color(0xFFC8962B),
                                    countBadge: _goods.isEmpty ? null : _goods.length,
                                    onTap: _openGoodsSheet,
                                  ),
                                ),
                                SizedBox(
                                  width: cardWidth,
                                  child: _buildSmallShopCard(
                                    title: S.transferFromShopCard,
                                    amount: _view.cashToday,
                                    icon: Icons.swap_horiz_rounded,
                                    iconColor: kEmerald,
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: 12),

                        // 3) البطاقة البارزة الثانية المتناسقة مع لاكيس: الربح الصافي
                        _buildProminentEmeraldCard(
                          label: S.netProfitCard,
                          amount: _view.net,
                          isNegative: _view.net < 0,
                          emblem: Container(
                            width: 54,
                            height: 54,
                            decoration: BoxDecoration(
                              color: kGold.withValues(alpha: 0.16),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(color: _kGoldFrame.withValues(alpha: 0.45)),
                            ),
                            child: const Icon(
                              Icons.emoji_events_rounded,
                              color: _kGoldBright,
                              size: 34,
                            ),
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

  /// الترويسة الزمردية الداكنة المطابقة للمرجع مع أيقونة المتجر الذهبية ومحدد التاريخ المدمج
  Widget _buildShopHeader(BuildContext context) {
    final topPad = MediaQuery.of(context).padding.top;
    final isAr = AppLanguage.instance.value == AppLang.ar;
    final day = DateTime(_date.year, _date.month, _date.day);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final isToday = day.year == today.year && day.month == today.month && day.day == today.day;
    final prevIcon = isAr ? Icons.chevron_right_rounded : Icons.chevron_left_rounded;
    final nextIcon = isAr ? Icons.chevron_left_rounded : Icons.chevron_right_rounded;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(12, topPad + 10, 12, 14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF085840), Color(0xFF04392A)],
        ),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(24)),
        border: Border(
          bottom: BorderSide(color: _kGoldFrame.withValues(alpha: 0.55), width: 1.2),
        ),
        boxShadow: const [
          BoxShadow(color: Color(0x24022A21), blurRadius: 16, offset: Offset(0, 6)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              // أيقونة التقويم على اليمين (في RTL)
              IconButton(
                tooltip: S.dateField,
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_month_outlined, color: kWhite, size: 24),
              ),

              // عنوان المحل + الوصف + أيقونة المتجر الذهبية في المنتصف
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            S.navShop,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: kWhite,
                              fontWeight: FontWeight.w800,
                              fontSize: 22,
                              height: 1.15,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            S.shopHeaderSubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: kIvory.withValues(alpha: 0.85),
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 44,
                      height: 42,
                      child: CustomPaint(painter: _ShopAwningPainter()),
                    ),
                  ],
                ),
              ),

              // أيقونة الإعدادات على اليسار (في RTL)
              if (widget.onOpenSettings != null)
                IconButton(
                  tooltip: S.settingsTitle,
                  onPressed: widget.onOpenSettings,
                  icon: const Icon(Icons.settings_rounded, color: kWhite, size: 24),
                )
              else
                const SizedBox(width: 48),
            ],
          ),
          const SizedBox(height: 12),

          // شريط اختيار التاريخ المدمج داخل الترويسة
          Container(
            height: 40,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: const Color(0xFF032C20),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: kWhite.withValues(alpha: 0.18)),
            ),
            child: Row(
              children: [
                IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  icon: Icon(prevIcon, color: kWhite, size: 22),
                  onPressed: () => _changeDay(day.subtract(const Duration(days: 1))),
                ),
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _pickDate,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            formatDateLong(day),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: kWhite,
                              fontWeight: FontWeight.w700,
                              fontSize: 13.5,
                            ),
                          ),
                        ),
                        if (!isToday) ...[
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: () => _changeDay(today),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                              decoration: BoxDecoration(
                                color: _kGoldFrame.withValues(alpha: 0.28),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                S.today,
                                style: const TextStyle(
                                  color: _kGoldBright,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  icon: Icon(
                    nextIcon,
                    color: isToday ? kWhite.withValues(alpha: 0.30) : kWhite,
                    size: 22,
                  ),
                  onPressed: isToday ? null : () => _changeDay(day.add(const Duration(days: 1))),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// البطاقة الزمردية البارزة (تُستخدم لكل من «مجموع لاكيس اليوم» و«الربح الصافي» بتناسق كامل)
  Widget _buildProminentEmeraldCard({
    required String label,
    required double amount,
    required Widget emblem,
    VoidCallback? onTap,
    bool editable = false,
    bool isNegative = false,
  }) {
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF095B43), Color(0xFF053C2C)],
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: _kGoldFrame, width: 1.5),
        boxShadow: const [
          BoxShadow(color: Color(0x28033629), blurRadius: 16, offset: Offset(0, 7)),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(22),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: kWhite,
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (editable) ...[
                            const SizedBox(width: 6),
                            Icon(Icons.edit_rounded, size: 15, color: _kGoldBright.withValues(alpha: 0.9)),
                          ],
                        ],
                      ),
                      const SizedBox(height: 6),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          fmtMoney(amount),
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            color: isNegative ? const Color(0xFFFF9E88) : _kGoldBright,
                            fontSize: 29,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                emblem,
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// بطاقة بيضاء/عاجية صغيرة واضحة بحواف دائرية وظل ناعم لبقية مؤشرات المحل
  /// لافتة صريحة ليوم العطلة: توضّح أن لا سجل مالي يُنشأ ولا يُحسب رصيد 0.00.
  Widget _buildClosedDayBanner() {
    final night = nightOf(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: night ? kNightSurface : const Color(0xFFFFF7E6),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: kGold.withValues(alpha: 0.45), width: 1.1),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(Icons.event_busy_rounded, color: kGold, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  S.closedDayTitle,
                  style: TextStyle(
                    color: appText(context),
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  S.closedDayHelp,
                  style: TextStyle(
                    color: night ? kNightMuted : kMuted,
                    fontSize: 11.5,
                    height: 1.45,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSmallShopCard({
    required String title,
    required double amount,
    IconData? icon,
    Color? iconColor,
    Widget? customIcon,
    int? countBadge,
    VoidCallback? onTap,
    /// سطر صغير أسفل المبلغ (يُستخدم لعرض تاريخ آخر يوم عمل مسجَّل).
    String? footnote,
  }) {
    final tint = iconColor ?? kEmerald;
    return Container(
      decoration: BoxDecoration(
        color: nightOf(context) ? kNightSurface : _kCardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: nightOf(context) ? kNightBorder : _kCardBorder, width: 1.1),
        boxShadow: const [
          BoxShadow(color: Color(0x14262012), blurRadius: 12, offset: Offset(0, 5)),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(18),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          title,
                          maxLines: 1,
                          style: TextStyle(
                            color: appText(context),
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    if (customIcon != null)
                      customIcon
                    else
                      Container(
                        width: 31,
                        height: 31,
                        decoration: BoxDecoration(
                          color: tint.withValues(alpha: 0.13),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(icon, color: tint, size: 18),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: Text(
                          fmtMoney(amount),
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            color: appText(context),
                            fontSize: 18,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                      ),
                    ),
                    if (countBadge != null)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: kEmerald.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          fmtInt(countBadge),
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(
                            color: kEmerald,
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                  ],
                ),
                if (footnote != null && footnote.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    footnote,
                    textDirection: TextDirection.ltr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: nightOf(context) ? kNightMuted : kMuted,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// بطاقة سجل عمليات المحل لليوم (عاجية نظيفة مع أزرار إضافة وتعديل العمليات)
  Widget _buildOperationsLog(BuildContext context) {
    final hasAny = _expenses.isNotEmpty ||
        _goods.isNotEmpty ||
        _view.lacisToday > 0 ||
        _view.worker > 0 ||
        _view.cashToday != 0;

    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: nightOf(context) ? kNightSurface : _kCardSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: nightOf(context) ? kNightBorder : _kCardBorder, width: 1.1),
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
                  color: nightOf(context) ? kNightGoldSoft : kGoldSoft.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.history_edu_rounded, size: 19, color: Color(0xFF8A6D1B)),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  S.shopOpsLogTitle,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                    color: appText(context),
                  ),
                ),
              ),
              _miniAddPill(
                label: S.shopExpenses,
                onTap: _openExpensesSheet,
              ),
              const SizedBox(width: 6),
              _miniAddPill(
                label: S.goodsTotalLabel,
                gold: true,
                onTap: _openGoodsSheet,
              ),
            ],
          ),
          const SizedBox(height: 10),
          const Divider(height: 1, color: _kCardBorder),
          const SizedBox(height: 6),
          if (!hasAny)
            EmptyState(icon: Icons.receipt_long_outlined, message: S.noShopOpsToday)
          else ...[
            if (_view.lacisToday > 0)
              _buildFixedLogRow(
                icon: Icons.monetization_on_rounded,
                tint: kEmerald,
                title: 'لاكيس المحل المتبقي',
                amount: _view.lacisToday,
                onEdit: _editLacisToday,
              ),
            if (_view.cashToday != 0)
              _buildFixedLogRow(
                icon: Icons.swap_horiz_rounded,
                tint: const Color(0xFFC29024),
                title: S.opShopProfit,
                amount: _view.cashToday,
                onEdit: _editCashToday,
              ),
            if (_view.worker > 0)
              _buildFixedLogRow(
                icon: Icons.person_rounded,
                tint: kEmerald,
                title: S.workerWeeklyCard,
                amount: _view.worker,
                onEdit: _editWorker,
              ),
            for (final e in _expenses)
              _buildEditableLogRow(
                context,
                entry: e,
                categoryLabel: S.shopExpensesCard,
                icon: Icons.receipt_long_rounded,
                tint: kBad,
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

  Widget _miniAddPill({
    required String label,
    required VoidCallback onTap,
    bool gold = false,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: gold ? _kGoldBright : kEmerald,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.add_rounded, size: 15, color: gold ? kEmeraldDark : kWhite),
            const SizedBox(width: 3),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: gold ? kEmeraldDark : kWhite,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFixedLogRow({
    required IconData icon,
    required Color tint,
    required String title,
    required double amount,
    required VoidCallback onEdit,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 18, color: tint),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: appText(context),
              ),
            ),
          ),
          Text(
            fmtMoney(amount),
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13.5,
              color: appText(context),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: S.edit,
            onPressed: onEdit,
            icon: const Icon(Icons.edit_rounded, size: 18, color: kEmerald),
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
    final hasNote = entry.note != null && entry.note!.trim().isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, size: 18, color: tint),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  hasNote ? toWesternDigits(entry.note!) : categoryLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    color: appText(context),
                  ),
                ),
                if (hasNote)
                  Text(
                    categoryLabel,
                    style: const TextStyle(fontSize: 10.5, color: kMuted),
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
              icon: const Icon(Icons.edit_rounded, size: 18, color: kEmerald),
            ),
        ],
      ),
    );
  }
}

/// رسم شعار واجهة المحل الذهبي (المظلة والواجهة) مطابقاً للصورة المرجعية
class _ShopAwningPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;

    final bodyPaint = Paint()..color = const Color(0xFFF3E2B3);
    final goldDark = Paint()..color = const Color(0xFFC8962B);
    final goldLight = Paint()..color = const Color(0xFFF0CC6E);
    final doorPaint = Paint()..color = const Color(0xFF064B38);

    // جسم المتجر
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.12, h * 0.36, w * 0.76, h * 0.58),
        const Radius.circular(4),
      ),
      bodyPaint,
    );

    // الباب والنافذة
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.22, h * 0.52, w * 0.24, h * 0.42),
        const Radius.circular(2.5),
      ),
      doorPaint,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.54, h * 0.52, w * 0.24, h * 0.24),
        const Radius.circular(2.5),
      ),
      doorPaint,
    );

    // المظلة العلوية المخططة بالذهبي
    final awningTop = h * 0.08;
    final awningBottom = h * 0.40;
    const stripes = 4;
    final stripeW = (w * 0.92) / stripes;
    for (var i = 0; i < stripes; i++) {
      final left = w * 0.04 + i * stripeW;
      final p = i.isEven ? goldLight : goldDark;
      canvas.drawRRect(
        RRect.fromRectAndCorners(
          Rect.fromLTWH(left, awningTop, stripeW, awningBottom - awningTop),
          bottomLeft: const Radius.circular(5),
          bottomRight: const Radius.circular(5),
          topLeft: Radius.circular(i == 0 ? 5 : 0),
          topRight: Radius.circular(i == stripes - 1 ? 5 : 0),
        ),
        p,
      );
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// رسم الأعمدة الذهبية الصاعدة مع السهم لبطاقة «مجموع لاكيس اليوم»
class _GoldenRisingBarsPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    final barPaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0xFFF3D57E), Color(0xFFC9972C)],
      ).createShader(rect);

    // قاعدة سفلية ذهبية رفيعة
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(w * 0.04, h * 0.90, w * 0.92, h * 0.06),
        const Radius.circular(3),
      ),
      barPaint,
    );

    // 4 أعمدة صاعدة من اليسار لليمين
    final heights = [0.28, 0.44, 0.62, 0.80];
    final barW = w * 0.15;
    final gap = w * 0.07;
    final startX = w * 0.10;
    for (var i = 0; i < 4; i++) {
      final bh = h * heights[i];
      final x = startX + i * (barW + gap);
      final y = h * 0.88 - bh;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, y, barW, bh),
          const Radius.circular(3),
        ),
        barPaint,
      );
    }

    // السهم الصاعد الذهبي
    final arrowStroke = Paint()
      ..color = const Color(0xFFF3D57E)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.8
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path()
      ..moveTo(w * 0.10, h * 0.50)
      ..quadraticBezierTo(w * 0.42, h * 0.34, w * 0.78, h * 0.07);
    canvas.drawPath(path, arrowStroke);

    final head = Path()
      ..moveTo(w * 0.65, h * 0.07)
      ..lineTo(w * 0.80, h * 0.06)
      ..lineTo(w * 0.79, h * 0.21);
    canvas.drawPath(head, arrowStroke);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// رسم أيقونة القطع النقدية الذهبية المتراكمة لبطاقتَي كاش اليوم ولاكيس البارحة
class _GoldenCoinsPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final fill = Paint()..color = const Color(0xFFE6BD56);
    final side = Paint()..color = const Color(0xFFC49227);
    final rim = Paint()
      ..color = const Color(0xFFFFE7A0)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    for (var i = 2; i >= 0; i--) {
      final cy = h * (0.30 + i * 0.20);
      final coinRect = Rect.fromCenter(center: Offset(w * 0.52, cy + h * 0.07), width: w * 0.72, height: h * 0.24);
      canvas.drawOval(coinRect, side);
      final topRect = Rect.fromCenter(center: Offset(w * 0.52, cy), width: w * 0.72, height: h * 0.24);
      canvas.drawOval(topRect, fill);
      canvas.drawOval(topRect, rim);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
