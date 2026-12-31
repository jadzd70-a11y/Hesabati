import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/shop_repository.dart';
import 'cash_counter_sheet.dart';
import 'shop_calendar_sheet.dart';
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
  DateTime _opToday = DateTime.now();
  int _offsetDays = 0;
  ShopStopDay? _stopInfo;
  bool _isStop = false;
  bool _dateInitialized = false;

  ShopDayView _view = ShopDayView.zero;
  List<LedgerEntry> _expenses = [];
  List<LedgerEntry> _goods = [];
  String? _pendingClose;
  String? _pendingLacis;
  bool _deferredHere = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _shop = ShopRepository(widget.service);
    _load();
  }

  String get _dateIso => isoDate(_date);

  Future<void> reload() => _load();

  /// أول تحميل يبدأ من التاريخ التشغيلي للمحل (قد يكون متأخراً يوماً).
  Future<void> _ensureOperationalDate() async {
    if (_dateInitialized) return;
    _date = await _shop.operationalToday();
    _dateInitialized = true;
  }

  Future<void> _load() async {
    await _ensureOperationalDate();
    final view = await _shop.getDay(_dateIso);
    final expenses = await _shop.expensesFor(_dateIso);
    final goods = await _shop.goodsFor(_dateIso);
    final opToday = await _shop.operationalToday();
    final offset = await _shop.dateOffsetDays();
    final stopInfo = await _shop.stopDayInfo(_dateIso);
    final pending = await _shop.pendingCloseDate(today: opToday);
    final pendingLacis = await _shop.pendingLacisDate();
    final deferredHere = await _shop.isLacisDeferred(_dateIso);
    if (!mounted) return;
    setState(() {
      _view = view;
      _expenses = expenses;
      _goods = goods;
      _opToday = opToday;
      _offsetDays = offset;
      _stopInfo = stopInfo;
      _isStop = stopInfo != null;
      // يوم مؤجَّل صراحةً له أولوية على أي يوم غير مغلق آخر.
      _pendingClose = pendingLacis ?? pending;
      _pendingLacis = pendingLacis;
      _deferredHere = deferredHere;
      _loading = false;
    });
  }

  void _notifyChanged() {
    widget.onDataChanged?.call();
  }

  Future<void> _pickDate() async {
    final today = _opToday;
    final current = DateTime(_date.year, _date.month, _date.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: current.isAfter(today) ? today : current,
      firstDate: DateTime(2020),
      // لا يمكن تسجيل تاريخ تشغيلي في المستقبل.
      lastDate: today,
      helpText: 'تاريخ المحل التشغيلي',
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
    final normalized = DateTime(next.year, next.month, next.day);
    setState(() {
      _date = normalized.isAfter(_opToday) ? _opToday : normalized;
      _loading = true;
    });
    _load();
  }

  /// الانتقال إلى تاريخ محدد (للاختبارات والتنقل الداخلي) مع احترام سقف اليوم التشغيلي.
  Future<void> goToDate(DateTime date) async {
    await _ensureOperationalDate();
    final normalized = DateTime(date.year, date.month, date.day);
    setState(() {
      _date = normalized.isAfter(_opToday) ? _opToday : normalized;
      _loading = true;
    });
    await _load();
  }

  /// فتح إعدادات تقويم المحل (التأخير وأيام التوقف).
  Future<void> _openCalendarSettings() async {
    final changed = await showShopCalendarSheet(context, shop: _shop);
    if (changed != true) return;
    final op = await _shop.operationalToday();
    if (_date.isAfter(op)) _date = op;
    await _load();
    _notifyChanged();
  }

  Future<void> _editLacisToday() async {
    // يوم مؤجَّل: المدخل الوحيد لإكماله هو الإغلاق (مرة واحدة).
    if (_deferredHere) {
      await _closeDay(_dateIso);
      return;
    }
    final res = await showCashCounterSheet(
      context,
      dateLabel: formatDateLong(_date),
      initialLacis: _view.lacisToday,
      initialCounts: _view.cashCounts,
    );
    if (res == null) return;
    try {
      await _shop.saveDay(
        date: _dateIso,
        lacisToday: res.lacis,
        worker: _view.worker,
        dailyProfit: _view.dailyProfit,
        counts: res.counts,
      );
      await _load();
      _notifyChanged();
      if (mounted) showSnack(context, S.daySaved);
    } catch (e) {
      if (mounted) showSnack(context, e.toString(), isError: true);
    }
  }

  /// إغلاق يوم عمل محدد (اليوم الحالي أو يوم سابق) مع عدّ النقود.
  Future<void> _closeDay(String dateIso) async {
    final day = DateTime.tryParse(dateIso) ?? _date;
    final target = await _shop.getDay(dateIso);
    if (target.isClosed) {
      showSnack(context, 'هذا اليوم مغلق مسبقاً.', isError: true);
      return;
    }
    final res = await showCashCounterSheet(
      context,
      dateLabel: formatDateLong(day),
      initialLacis: target.lacisToday,
      initialCounts: target.cashCounts,
      closing: true,
    );
    if (res == null) return;
    try {
      await _shop.closeDay(
        date: dateIso,
        lacisToday: res.lacis,
        counts: res.counts,
      );
      await _load();
      _notifyChanged();
      if (mounted) showSnack(context, 'تم إغلاق يوم ${formatDateLong(day)} وحفظه على تاريخه.');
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

  /// تأجيل حساب لاكيس اليوم إلى اليوم التالي — بلا إنشاء أي سجل مالي.
  Future<void> _deferLacis() async {
    if (_isStop) {
      showSnack(context, 'يوم توقف — لا يُؤجَّل حساب لاكيس فيه.', isError: true);
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تأجيل حساب لاكيس؟'),
        content: Text(
          'سيُحفظ اليوم (${formatDateLong(_date)}) كـ«حساب لاكيس معلّق» '
          'بتاريخه الأصلي، وتُكمله صباح الغد. لا يُنشأ يوم جديد ولا يُغيَّر أي رصيد.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('confirm_defer_lacis'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('تأجيل'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await _shop.deferLacis(_dateIso);
      await _load();
      _notifyChanged();
      if (mounted) {
        showSnack(context, 'حساب لاكيس معلّق بتاريخ ${formatDateLong(_date)}.');
      }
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
                        // 0) إغلاق يوم العمل السابق / إغلاق اليوم الحالي
                        if (_pendingLacis != null && _pendingLacis != _dateIso) ...[
                          _buildPendingLacisCard(),
                          const SizedBox(height: 12),
                        ] else if (_pendingClose != null && _pendingClose != _dateIso) ...[
                          _buildPendingCloseCard(),
                          const SizedBox(height: 12),
                        ],
                        if (_isStop) ...[
                          _buildStopDayPanel(),
                        ] else ...[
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
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 2,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (_view.isClosed)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: kEmerald.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: kEmerald.withValues(alpha: 0.25)),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.lock_rounded, size: 14, color: kEmerald),
                                    SizedBox(width: 5),
                                    Text('يوم مغلق',
                                        style: TextStyle(
                                            color: kEmerald,
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w800)),
                                  ],
                                ),
                              )
                            else if (_deferredHere)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFFFF3D6),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(color: _kGoldFrame),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.hourglass_bottom_rounded,
                                        size: 14, color: Color(0xFF6B4B00)),
                                    SizedBox(width: 5),
                                    Text('حساب لاكيس معلّق',
                                        style: TextStyle(
                                            color: Color(0xFF6B4B00),
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w800)),
                                  ],
                                ),
                              )
                            else ...[
                              TextButton.icon(
                                key: const Key('defer_lacis_button'),
                                onPressed: _date.isAfter(_opToday) ? null : _deferLacis,
                                icon: const Icon(Icons.schedule_rounded, size: 17),
                                label: const Text('تأجيل لاكيس',
                                    style: TextStyle(fontSize: 12)),
                                style: TextButton.styleFrom(foregroundColor: const Color(0xFF8C6A12)),
                              ),
                              TextButton.icon(
                                key: const Key('close_day_button'),
                                onPressed: _date.isAfter(_opToday)
                                    ? null
                                    : () => _closeDay(_dateIso),
                                icon: const Icon(Icons.lock_clock_rounded, size: 17),
                                label: const Text('إغلاق اليوم',
                                    style: TextStyle(fontSize: 12)),
                                style: TextButton.styleFrom(foregroundColor: kEmerald),
                              ),
                            ],
                            if (_deferredHere)
                              TextButton.icon(
                                key: const Key('complete_pending_button'),
                                onPressed: () => _closeDay(_dateIso),
                                icon: const Icon(Icons.task_alt_rounded, size: 17),
                                label: const Text('إكمال الحساب الآن',
                                    style: TextStyle(fontSize: 12)),
                                style: TextButton.styleFrom(foregroundColor: kEmerald),
                              ),
                            const SizedBox(width: 4),
                            TextButton.icon(
                              key: const Key('cash_counter_open'),
                              onPressed: _editLacisToday,
                              icon: const Icon(Icons.calculate_rounded, size: 17),
                              label: const Text('عدّ النقود',
                                  style: TextStyle(fontSize: 12)),
                              style: TextButton.styleFrom(foregroundColor: kEmerald),
                            ),
                          ],
                        ),
                        if (_view.cashCounts.isNotEmpty) ...[
                          _buildCashCountSummary(),
                          const SizedBox(height: 12),
                        ],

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
    final today = _opToday;
    final isToday = day.year == today.year && day.month == today.month && day.day == today.day;
    final isFuture = day.isAfter(today);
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

              // تقويم المحل: التأخير وأيام التوقف (خاص بهذه الصفحة)
              IconButton(
                key: const Key('shop_calendar_button'),
                tooltip: 'تقويم المحل وأيام التوقف',
                onPressed: _openCalendarSettings,
                icon: const Icon(Icons.event_note_rounded, color: kWhite, size: 23),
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
                    color: isFuture || isToday ? kWhite.withValues(alpha: 0.30) : kWhite,
                    size: 22,
                  ),
                  onPressed: isFuture || isToday
                      ? null
                      : () => _changeDay(day.add(const Duration(days: 1))),
                ),
              ],
            ),
          ),
          if (_offsetDays == 1) ...[
            const SizedBox(height: 7),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.update_rounded, size: 13, color: _kGoldBright.withValues(alpha: 0.9)),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    'تاريخ المحل متأخر بيوم عن التاريخ الحقيقي',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: kIvory.withValues(alpha: 0.8),
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// لوحة يوم التوقف: لا حركة مالية، ولا رصيد 0.00، مع آخر يوم عمل فعلي.
  Widget _buildStopDayPanel() {
    final stop = _stopInfo;
    final isWeekly = stop?.isWeekly == true;
    final reason = stop == null ? kShopStopWeekly : stop.reason;
    final hasLegacy = _view.exists || _expenses.isNotEmpty || _goods.isNotEmpty;
    final prevDate = _view.previousRecordedDate;
    final stopNote = stop?.note;

    return Container(
      key: const Key('stop_day_panel'),
      padding: const EdgeInsets.fromLTRB(16, 15, 16, 16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFFFFF8E8), Color(0xFFFFF1D2)],
        ),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: _kGoldFrame, width: 1.3),
        boxShadow: const [
          BoxShadow(color: Color(0x18262012), blurRadius: 14, offset: Offset(0, 5)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: _kGoldFrame.withValues(alpha: 0.22),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(
                  isWeekly ? Icons.weekend_rounded : Icons.pause_circle_outline_rounded,
                  color: const Color(0xFF6B4B00),
                  size: 25,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'يوم توقف — لا حركة مالية',
                      style: TextStyle(
                        color: Color(0xFF3B2B07),
                        fontSize: 15,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${formatDateLong(_date)} · ${shopStopReasonLabel(reason)}'
                      '${stopNote == null || stopNote.isEmpty ? '' : ' — $stopNote'}',
                      style: const TextStyle(
                        color: Color(0xFF6B4B00),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            'لا يُسجَّل دخل ولا مصروف ولا تحويل في هذا اليوم. '
            'ولا يُعتبر لاكيس اليوم صفراً؛ عند العودة يُعتمد آخر يوم عمل فعلي مسجَّل.',
            style: TextStyle(fontSize: 11.5, height: 1.55, color: Color(0xFF5B4A22)),
          ),
          const SizedBox(height: 12),
          Container(
            key: const Key('stop_prev_lacis'),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: _kGoldFrame.withValues(alpha: 0.45)),
            ),
            child: Row(
              children: [
                const Icon(Icons.history_rounded, size: 18, color: kEmerald),
                const SizedBox(width: 7),
                const Expanded(
                  child: Text(
                    'لاكيس آخر يوم عمل مسجَّل',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      prevDate == null ? 'لا يوجد' : fmtMoney(_view.prevLacis),
                      textDirection: prevDate == null ? null : TextDirection.ltr,
                      style: TextStyle(
                        fontSize: prevDate == null ? 11 : 14,
                        fontWeight: FontWeight.w900,
                        color: prevDate == null ? kMuted : kEmerald,
                      ),
                    ),
                    if (prevDate != null)
                      Text(
                        prevDate,
                        textDirection: TextDirection.ltr,
                        style: const TextStyle(
                          fontSize: 9.5,
                          color: Color(0xFF6B6656),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (prevDate != null) ...[
            const SizedBox(height: 4),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const Key('go_last_working_day'),
                onPressed: () {
                  final d = DateTime.tryParse(prevDate);
                  if (d != null) _changeDay(d);
                },
                icon: const Icon(Icons.arrow_forward_rounded, size: 16),
                label: const Text('العودة إلى آخر يوم عمل', style: TextStyle(fontSize: 11.5)),
                style: TextButton.styleFrom(foregroundColor: kEmerald),
              ),
            ),
          ],
          if (hasLegacy) ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFFFE9E4),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFE8B4A6)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.lock_outline_rounded, size: 17, color: Color(0xFF8C1D18)),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      'توجد بيانات تاريخية محفوظة لهذا اليوم (${_expenses.length} مصروف، '
                      '${_goods.length} سلع${_view.lacisToday > 0 ? '، لاكيس ${fmtMoney(_view.lacisToday)}' : ''}). '
                      'لم تُحذف ولم تُعدّل، وهي للعرض فقط.',
                      style: const TextStyle(
                        fontSize: 10.5,
                        height: 1.45,
                        color: Color(0xFF6E211B),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (!isWeekly) ...[
            const SizedBox(height: 8),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                key: const Key('clear_stop_button'),
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('إلغاء يوم التوقف؟'),
                      content: const Text(
                        'سيعود هذا اليوم يوماً عادياً. لا يُنشأ أو يُحذف أي سجل مالي.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(ctx).pop(false),
                          child: const Text('رجوع'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.of(ctx).pop(true),
                          child: const Text('إلغاء التوقف'),
                        ),
                      ],
                    ),
                  );
                  if (ok != true) return;
                  await _shop.clearStopDay(_dateIso);
                  await _load();
                  _notifyChanged();
                },
                icon: const Icon(Icons.play_circle_outline_rounded, size: 17),
                label: const Text('إلغاء توقف هذا اليوم', style: TextStyle(fontSize: 11.5)),
                style: TextButton.styleFrom(foregroundColor: kEmerald),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// بطاقة «حساب لاكيس معلّق» — يوم عمل مؤجَّل بتاريخه الأصلي.
  Widget _buildPendingLacisCard() {
    final pending = _pendingLacis!;
    final d = DateTime.tryParse(pending);
    return Container(
      key: const Key('pending_lacis_card'),
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF3D6),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _kGoldFrame, width: 1.2),
        boxShadow: const [
          BoxShadow(color: Color(0x14000000), blurRadius: 10, offset: Offset(0, 4)),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: _kGoldFrame.withValues(alpha: 0.20),
              borderRadius: BorderRadius.circular(13),
            ),
            child: const Icon(Icons.hourglass_bottom_rounded,
                color: Color(0xFF6B4B00)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'حساب لاكيس معلّق',
                  style: TextStyle(
                    color: Color(0xFF3B2B07),
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  d == null
                      ? pending
                      : '${formatDateLong(d)} — أكمل حسابه مرة واحدة على تاريخه الأصلي',
                  style: const TextStyle(
                    color: Color(0xFF6B4B00),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 84,
            height: 38,
            child: FilledButton(
              key: const Key('complete_pending_lacis'),
              onPressed: () => _closeDay(pending),
              style: FilledButton.styleFrom(
                backgroundColor: kEmerald,
                foregroundColor: kWhite,
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('إكمال', style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }

  /// بطاقة «إغلاق يوم العمل السابق» — تظهر صباح اليوم التالي لليوم غير المغلق.
  Widget _buildPendingCloseCard() {
    final pending = _pendingClose!;
    final d = DateTime.tryParse(pending);
    return Container(
      key: const Key('pending_close_card'),
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF8E6),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _kGoldFrame, width: 1.2),
        boxShadow: const [
          BoxShadow(color: Color(0x14000000), blurRadius: 10, offset: Offset(0, 4)),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: _kGoldFrame.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(13),
            ),
            child: const Icon(Icons.history_toggle_off_rounded, color: Color(0xFF7A5A12)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'إغلاق يوم العمل السابق',
                  style: TextStyle(
                    color: Color(0xFF3B2B07),
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  d == null ? pending : '${formatDateLong(d)} — يُحفظ على تاريخه الأصلي',
                  style: const TextStyle(
                    color: Color(0xFF7A5A12),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 74,
            height: 38,
            child: FilledButton(
              key: const Key('close_previous_day'),
              onPressed: () => _closeDay(pending),
              style: FilledButton.styleFrom(
                backgroundColor: kEmerald,
                foregroundColor: kWhite,
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('إغلاق', style: TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ),
    );
  }

  /// ملخص تفاصيل عدّ النقود المحفوظة مع اليوم.
  Widget _buildCashCountSummary() {
    final counts = _view.cashCounts;
    final denoms = kCashDenominations.where(counts.containsKey).toList()..sort((a, b) => b.compareTo(a));
    String? closedTime;
    final raw = _view.closedAt;
    if (raw != null) {
      final dt = DateTime.tryParse(raw)?.toLocal();
      if (dt != null) {
        closedTime = '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
      }
    }
    return Container(
      key: const Key('cash_count_summary'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _kCardSurface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _kCardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.receipt_long_rounded, size: 18, color: kEmerald),
              const SizedBox(width: 7),
              const Text('تفاصيل عدّ النقود',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
              const Spacer(),
              if (closedTime != null)
                Text('أُغلق $closedTime',
                    style: const TextStyle(fontSize: 11, color: Color(0xFF6B6656))),
            ],
          ),
          const SizedBox(height: 8),
          ...denoms.map((d) {
            final label = d == d.roundToDouble()
                ? d.toInt().toString()
                : d.toStringAsFixed(2);
            return Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: [
                  Text('$label د × ${counts[d]}',
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                  const Spacer(),
                  Text(fmtMoney(d * counts[d]!),
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700)),
                ],
              ),
            );
          }),
          const Divider(height: 14),
          Row(
            children: [
              const Text('مجموع العدّ',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800)),
              const Spacer(),
              Text(fmtMoney(_view.cashCountTotal),
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.w900, color: kEmerald)),
            ],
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
