import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/formatters.dart';
import '../core/i18n.dart';
import '../core/theme.dart';
import '../data/app_database.dart';
import '../data/auth_repository.dart';
import '../data/ledger_repository.dart';
import '../data/demo_session.dart';
import '../data/shop_repository.dart';
import '../services/app_update_service.dart';
import '../sync/cloud_sync_service.dart';
import '../sync/sync_coordinator.dart';
import '../services/backup_export_service.dart';
import 'backup/backup_options_sheet.dart';
import 'bank/bank_screen.dart';
import 'home_box/home_box_screen.dart';
import 'owner/goods_screen.dart';
import 'owner/plates_screen.dart';
import 'reports/reports_screen.dart';
import 'settings/settings_screen.dart';
import 'shop/shop_screen.dart';
import 'transfers/shop_home_transfer_screen.dart';
import 'update/update_dialog.dart';
import '../core/preview.dart';
import 'widgets.dart';

class _DashboardData {
  final double shop;
  final double home;
  final double bank;
  final double savings;
  final double todayIncome;
  final double todayExpenses;
  final double todayNet;
  final List<OpEntry> recentOps;

  const _DashboardData({
    required this.shop,
    required this.home,
    required this.bank,
    required this.savings,
    required this.todayIncome,
    required this.todayExpenses,
    required this.todayNet,
    required this.recentOps,
  });

  double get total => shop + home + bank + savings;
}

/// الغلاف الرئيسي — لوحة القيادة الموحّدة + ٤ أقسام دائماً عبر الشريط السفلي الزمردي
class MainShell extends StatefulWidget {
  final DatabaseService service;
  final AuthRepository auth;
  final HesabatiAccount account;
  final VoidCallback onLoggedOut;
  final AppUpdateService? updateService;
  final BackupExportService? backupExportService;
  final bool? autoCheckUpdatesOnStartup;

  /// خدمة المزامنة المشتركة (تعيش أطول من أي شاشة).
  final CloudSyncService? cloud;

  /// التبويب الابتدائي: 0 المحل (افتراضي)، -1 لوحة القيادة، 1 البيت، 2 البنك،
  /// 3 التقارير للمستخدم العادي. للمالك: 3 السلع، 4 الترقيم، 5 التقارير.
  final int initialTab;

  static const int _shopTab = 0;
  static const int _homeTab = 1;
  static const int _bankTab = 2;
  static const int _goodsTab = 3;
  static const int _platesTab = 4;
  static const int _reportsBasicTab = 3;
  static const int _reportsOwnerTab = 5;

  /// وجهة بطاقة «التقارير» في لوحة القيادة — تختلف لأن السلع/الترقيم
  /// يضافان قبل التقارير في وضع المالك.
  static int reportsTabIndex({required bool ownerMode}) =>
      ownerMode ? _reportsOwnerTab : _reportsBasicTab;

  const MainShell({
    super.key,
    required this.service,
    required this.auth,
    required this.account,
    required this.onLoggedOut,
    this.updateService,
    this.backupExportService,
    this.autoCheckUpdatesOnStartup,
    this.initialTab = 0,
    this.cloud,
  });

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  /// يفتح مباشرةً على صفحة المحل (0) بدلاً من اللوحة القديمة (-1)
  late int _tab = widget.initialTab;
  bool _lastOwnerMode = false;

  final _shopKey = GlobalKey<ShopScreenState>();
  final _homeKey = GlobalKey<HomeBoxScreenState>();
  final _bankKey = GlobalKey<BankScreenState>();
  final _reportsKey = GlobalKey<ReportsScreenState>();
  final _platesKey = GlobalKey<OwnerPlatesScreenState>();
  final _goodsKey = GlobalKey<OwnerGoodsScreenState>();

  final DemoSession _demo = DemoSession.instance;

  /// الخدمة الفعلية: قاعدة الذاكرة في وضع التجربة، وإلا قاعدة الجهاز.
  DatabaseService get _svc =>
      _demo.active.value ? _demo.service! : widget.service;

  late LedgerRepository _ledger;
  late ShopRepository _shop;
  Future<_DashboardData>? _dashboardFuture;
  bool _backingUp = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _demo.active.addListener(_onDemoChanged);
    _ledger = LedgerRepository(widget.service);
    _shop = ShopRepository(widget.service);
    _lastOwnerMode = _ownerMode;
    if (_lastOwnerMode && _tab == MainShell._reportsBasicTab) {
      _tab = MainShell._reportsOwnerTab;
    }
    if (_tab == -1) {
      _dashboardFuture = _loadDashboard();
    }
    // صلاحية المالك تأتي من الخادم (CloudSyncService) — إخفاء/إظهار التبويبين
    // عرضٌ فقط؛ الحماية الحقيقية في المستودعات والمزامنة وقاعدة البيانات.
    widget.cloud?.owner.addListener(_onOwnerChanged);
    // شبكة أمان: إن وصلت الشاشة قبل انتهاء التحقق (أو كان فاشلاً عابراً) نطلب
    // تحققاً واحداً صريحاً بعد أول إطار — بلا حجب الواجهة ولا تكرار عند النجاح.
    final cloud = widget.cloud;
    if (cloud != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (!cloud.owner.value.isOwner && cloud.owner.value.userId == null) {
          unawaited(cloud.refreshOwner());
        }
      });
    }
    // نسخة المعاينة لا تتحقق من تحديثات OTA إطلاقاً (لا تُشعر بتحديث رسمي).
    final shouldAutoCheck = !previewActive &&
        (widget.autoCheckUpdatesOnStartup ??
            (Platform.isAndroid || widget.updateService != null));
    if (shouldAutoCheck) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        AppUpdateCoordinator.checkOnStartup(
          context,
          service: widget.updateService ?? const AppUpdateService(),
        );
      });
    }
  }

  /// وضع المالك الفعلي (سحابة أو معاينة/تجربة).
  bool get _ownerMode =>
      resolveOwnerUid(
        cloudOwnerUid: widget.cloud?.ownerUid,
        accountId: widget.account.id,
      ) != null ||
      _demo.active.value;

  /// وجهة تبويب التقارير حسب وجود تبويبي السلع/الترقيم.
  int get _reportsTab => MainShell.reportsTabIndex(ownerMode: _ownerMode);

  /// يحافظ على الصفحة المنطقية نفسها عند تغيّر وضع المالك.
  void _normalizeOwnerTab() {
    final owner = _ownerMode;
    if (owner == _lastOwnerMode) return;
    if (!owner) {
      if (_tab == MainShell._goodsTab ||
          _tab == MainShell._platesTab ||
          _tab == MainShell._reportsOwnerTab) {
        _tab = MainShell._reportsBasicTab;
      }
    } else if (_tab == MainShell._reportsBasicTab) {
      _tab = MainShell._reportsOwnerTab;
    }
    _lastOwnerMode = owner;
  }

  void _onOwnerChanged() {
    if (!mounted) return;
    setState(_normalizeOwnerTab);
  }

  @override
  void didUpdateWidget(covariant MainShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    // حين تُقلع السحابة بعد بناء الشاشة (حالة الإصلاح 1.2.5) تصل نسخة جديدة
    // من `cloud`؛ نُعيد ربط المستمع كي تظهر التبويبات فور التحقق.
    if (!identical(oldWidget.cloud, widget.cloud)) {
      oldWidget.cloud?.owner.removeListener(_onOwnerChanged);
      widget.cloud?.owner.addListener(_onOwnerChanged);
      final cloud = widget.cloud;
      if (cloud != null && !cloud.owner.value.isOwner) {
        unawaited(cloud.refreshOwner());
      }
      _onOwnerChanged();
    }
  }

  void _onDemoChanged() {
    if (!mounted) return;
    // تبديل مصادر القراءة مع تبديل الوضع: التجربة في الذاكرة، والإنتاج كما هو.
    _ledger = LedgerRepository(_svc);
    _shop = ShopRepository(_svc);
    setState(_normalizeOwnerTab);
    _reloadAllTabs();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _demo.active.removeListener(_onDemoChanged);
    widget.cloud?.owner.removeListener(_onOwnerChanged);
    super.dispose();
  }

  /// عند العودة إلى التطبيق: محاولة فورية لاستئناف الجلسة/المزامنة.
  /// لا تنتظر المؤقّت، ولا تحجب الواجهة إن كانت الشبكة ما زالت مقطوعة.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final cloud = widget.cloud;
    if (cloud == null || !cloud.isConfigured) return;
    unawaited(cloud.boot());
    unawaited(cloud.syncNow());
  }

  Future<_DashboardData> _loadDashboard() async {
    final today = isoDate(DateTime.now());
    final results = await Future.wait<double>([
      _shop.shopBalance(),
      _ledger.homeBalance(),
      _ledger.bankBalance(),
      _ledger.savingsBalance(),
    ]);
    final shopView = await _shop.getDay(today);
    final homeView = await _ledger.homeDayView(today);
    final recent = await _ledger.recentOperations(limit: 6);
    final shopNet = shopView.exists ? shopView.net : 0.0;
    final homeOutflows = homeView.totalExpenses + homeView.purchases + homeView.goods;
    return _DashboardData(
      shop: results[0],
      home: results[1],
      bank: results[2],
      savings: results[3],
      todayIncome: homeView.otherIncome + (shopView.exists ? shopView.dailyProfit : 0.0),
      todayExpenses: homeOutflows + (shopView.exists ? shopView.expensesTotal + shopView.goodsTotal : 0.0),
      todayNet: shopNet + (homeView.otherIncome - homeOutflows),
      recentOps: recent,
    );
  }

  void _refreshDashboard() {
    setState(() {
      _dashboardFuture = _loadDashboard();
    });
  }

  void _reloadAllTabs() {
    // أي كتابة محلية تُشعر المزامنة فوراً (مع بقاء الطابور محفوظاً إن لم توجد شبكة).
    final cloud = widget.cloud;
    if (cloud != null && cloud.isConfigured) unawaited(cloud.nudge());
    _refreshDashboard();
    _shopKey.currentState?.reload();
    _homeKey.currentState?.reload();
    _bankKey.currentState?.reload();
    _reportsKey.currentState?.reload();
    _platesKey.currentState?.reloadPublic();
    _goodsKey.currentState?.reloadPublic();
  }

  void _selectTab(int index) {
    setState(() => _tab = index);
    switch (index) {
      case -1:
        _refreshDashboard();
        break;
      case MainShell._shopTab:
        _shopKey.currentState?.reload();
        break;
      case MainShell._homeTab:
        _homeKey.currentState?.reload();
        break;
      case MainShell._bankTab:
        _bankKey.currentState?.reload();
        break;
      case MainShell._goodsTab:
        // 3 = السلع للمالك، و3 = التقارير للمستخدم العادي.
        if (_ownerMode) {
          _goodsKey.currentState?.reloadPublic();
        } else {
          _reportsKey.currentState?.reload();
        }
        break;
      case MainShell._platesTab:
        _platesKey.currentState?.reloadPublic();
        break;
      case MainShell._reportsOwnerTab:
        _reportsKey.currentState?.reload();
        break;
    }
  }

  void _goDashboard() => _selectTab(-1);

  Future<void> _quickBackup() async {
    if (_backingUp) return;
    setState(() => _backingUp = true);
    try {
      // نفس سؤال التشفير كالإعدادات: لا تُنشأ نسخة صريحة (.db) بالخطأ من الزر السريع.
      final password = await askBackupEncryptionPassword(context);
      if (password == null || !mounted) return;
      await showBackupOptionsSheet(
        context,
        databaseService: widget.service,
        exportService: widget.backupExportService,
        encryptionPassword: password.isEmpty ? null : password,
      );
    } finally {
      if (mounted) setState(() => _backingUp = false);
    }
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          service: _svc,
          auth: widget.auth,
          account: widget.account,
          onLoggedOut: widget.onLoggedOut,
          onDataChanged: _reloadAllTabs,
          updateService: widget.updateService,
          backupExportService: widget.backupExportService,
          cloud: widget.cloud,
        ),
      ),
    );
    if (mounted) {
      _reloadAllTabs();
    }
  }

  Future<void> _openQuickTransfer() async {
    final ok = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ShopHomeTransferScreen(service: _svc),
      ),
    );
    if (ok == true && mounted) {
      _reloadAllTabs();
    }
  }

  @override
  Widget build(BuildContext context) {
    // في المعاينة (بلا خادم) نمنح حساب المعاينة المحلي هوية مالك محليّة
    // حتى يمكن تجربة الصفحتين؛ البناء الرسمي لا يتأثر (kPreviewBuild = false).
    final ownerUid = resolveOwnerUid(
      cloudOwnerUid: widget.cloud?.ownerUid,
      accountId: widget.account.id,
    );
    final demoOn = _demo.active.value;
    final isOwner = ownerUid != null || demoOn;
    final effectiveOwner = demoOn ? DemoSession.demoOwnerUid : ownerUid;
    final pages = <Widget>[
      _buildDashboard(),
      ShopScreen(
        key: _shopKey,
        service: _svc,
        onDashboard: _goDashboard,
        onOpenSettings: _openSettings,
        onDataChanged: _reloadAllTabs,
      ),
      HomeBoxScreen(
        key: _homeKey,
        service: _svc,
        onDashboard: _goDashboard,
        onOpenSettings: _openSettings,
        onDataChanged: _reloadAllTabs,
      ),
      BankScreen(
        key: _bankKey,
        service: _svc,
        onDashboard: _goDashboard,
        onOpenSettings: _openSettings,
        onDataChanged: _reloadAllTabs,
      ),
      if (isOwner)
        OwnerGoodsScreen(
          key: _goodsKey,
          service: _svc,
          ownerUid: effectiveOwner,
          onDashboard: _goDashboard,
          onOpenSettings: _openSettings,
          onDataChanged: _reloadAllTabs,
        ),
      if (isOwner)
        OwnerPlatesScreen(
          key: _platesKey,
          service: _svc,
          ownerUid: effectiveOwner,
          onDashboard: _goDashboard,
          onOpenSettings: _openSettings,
          onDataChanged: _reloadAllTabs,
        ),
      ReportsScreen(
        key: _reportsKey,
        service: _svc,
        onDashboard: _goDashboard,
        onOpenSettings: _openSettings,
        onDataChanged: _reloadAllTabs,
        ownerUid: effectiveOwner,
      ),
    ];
    return Scaffold(
      backgroundColor: nightOf(context) ? kNightBg : kIvory,
      body: Column(
        children: <Widget>[
          if (demoOn) _demoBanner(context),
          if (!demoOn) _syncStatusBanner(context),
          Expanded(
            child: IndexedStack(
              // اللوحة = 0، ثم التبويبات؛ الحدّ يمنع تجاوز عدد الصفحات في وضع غير المالك.
              index: (_tab + 1).clamp(0, pages.length - 1),
              children: pages,
            ),
          ),
        ],
      ),
      bottomNavigationBar: HesabatiBottomBar(
        activeIndex: _tab,
        onSelect: _selectTab,
        ownerMode: isOwner,
      ),
    );
  }

  /// شريط حالة المزامنة: بلا إنترنت / جارٍ المزامنة / عمليات بانتظار الرفع.
  ///
  /// مخفي تماماً حين لا توجد سحابة أو حين كل شيء محفوظ ومُزامن، حتى لا يزحم
  /// الشاشات الأساسية. لا يمنع أي صفحة من العمل.
  Widget _syncStatusBanner(BuildContext context) {
    final cloud = widget.cloud;
    if (cloud == null || !cloud.isConfigured) return const SizedBox.shrink();
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: cloud.status,
      builder: (context, status, _) {
        final hidden = status.pending == 0 &&
            (status.phase == SyncPhase.done || status.phase == SyncPhase.idle);
        if (hidden) return const SizedBox.shrink();

        late final Color bg;
        late final Color fg;
        late final IconData icon;
        late final String text;
        switch (status.phase) {
          case SyncPhase.syncing:
            bg = kGoldLight.withValues(alpha: 0.35);
            fg = kEmeraldDark;
            icon = Icons.sync_rounded;
            text = 'جارٍ رفع العمليات… (${status.pending} بانتظار التأكيد)';
            break;
          case SyncPhase.offline:
            bg = const Color(0xFFFFF3D6);
            fg = const Color(0xFF6B4B00);
            icon = Icons.cloud_off_rounded;
            text = status.pending > 0
                ? 'بلا إنترنت — ${status.pending} عملية محفوظة وستُرفع تلقائياً'
                : 'بلا إنترنت — كل بياناتك المحلية تعمل، والمزامنة تعود تلقائياً';
            break;
          case SyncPhase.error:
            bg = const Color(0xFFFDECEC);
            fg = const Color(0xFF8C1D18);
            icon = Icons.error_outline_rounded;
            text = status.message ?? 'تعذّرت المزامنة — العمليات محفوظة محلياً';
            break;
          case SyncPhase.done:
          case SyncPhase.idle:
            bg = kEmerald.withValues(alpha: 0.10);
            fg = kEmeraldDark;
            icon = Icons.cloud_upload_outlined;
            text = '${status.pending} عملية محفوظة بانتظار الرفع';
            break;
        }
        final retry = status.phase == SyncPhase.offline ||
            status.phase == SyncPhase.error ||
            (status.pending > 0 && !status.isBusy);
        return Material(
          key: const Key('sync_status_banner'),
          color: bg,
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 5, 6, 5),
              child: Row(
                children: [
                  Icon(icon, size: 16, color: fg),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        color: fg,
                      ),
                    ),
                  ),
                  if (retry)
                    TextButton(
                      key: const Key('sync_retry_button'),
                      onPressed: () => unawaited(cloud.nudge()),
                      style: TextButton.styleFrom(
                        foregroundColor: fg,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 30),
                      ),
                      child: const Text('مزامنة الآن',
                          style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w900)),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// شريط واضح يذكّر بأن كل ما يُسجَّل الآن في الذاكرة فقط.
  Widget _demoBanner(BuildContext context) {
    return Material(
      color: kGoldLight,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
          child: Row(
            children: <Widget>[
              const Icon(Icons.science_rounded, size: 16, color: kEmeraldDark),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'وضع التجربة — كل الإضافات في الذاكرة فقط، بلا حفظ دائم',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w900,
                    color: kEmeraldDark,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => _demo.stop(),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                ),
                child: const Text(
                  'إنهاء',
                  style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------- لوحة القيادة الموحّدة ----------------

  Widget _buildDashboard() {
    return FutureBuilder<_DashboardData>(
      future: _dashboardFuture,
      builder: (context, snapshot) {
        final data = snapshot.data;
        final loading = snapshot.connectionState != ConnectionState.done;
        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _buildHeader()),
            if (previewActive)
              SliverToBoxAdapter(
                child: Container(
                  margin: const EdgeInsets.fromLTRB(14, 10, 14, 0),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: kGold.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: kGold.withValues(alpha: 0.55)),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(Icons.science_rounded, size: 16, color: kGold),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'نسخة معاينة للاختبار — بيانات محلية منفصلة، بلا مزامنة ولا تحديثات',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            color: appText(context),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
              sliver: SliverList(
                delegate: SliverChildListDelegate([
                  HeroBalanceCard(
                    label: S.totalsBox,
                    amount: data?.total ?? 0,
                    icon: Icons.account_balance_wallet_rounded,
                    onTap: _refreshDashboard,
                  ),
                  const SizedBox(height: 12),
                  _buildBalanceGrid(data, loading),
                  const SizedBox(height: 14),
                  _buildTodaySummary(data, loading),
                  const SizedBox(height: 14),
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
      padding: EdgeInsets.fromLTRB(14, MediaQuery.of(context).padding.top + 12, 8, 20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF075640), kEmeraldDark],
        ),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(28)),
        border: Border(
          bottom: BorderSide(color: kGold.withValues(alpha: 0.45), width: 1.2),
        ),
      ),
      child: Row(
        children: [
          const AppLogo(size: 48, withGlow: false),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Hesabati',
                  style: TextStyle(
                    color: kGoldLight,
                    fontSize: 19,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.0,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '${S.greeting}، ${widget.account.name}',
                  style: TextStyle(
                    color: kWhite.withValues(alpha: 0.85),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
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

  Widget _buildBalanceGrid(_DashboardData? data, bool loading) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double width = (constraints.maxWidth - 10) / 2;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: [
            SizedBox(
              width: width,
              child: UnifiedMetricCard(
                title: S.balanceShop,
                amount: data?.shop ?? 0,
                icon: Icons.storefront_rounded,
                iconColor: const Color(0xFFC29024),
                onTap: () => _selectTab(MainShell._shopTab),
              ),
            ),
            SizedBox(
              width: width,
              child: UnifiedMetricCard(
                title: S.balanceHome,
                amount: data?.home ?? 0,
                icon: Icons.home_rounded,
                iconColor: kEmerald,
                onTap: () => _selectTab(MainShell._homeTab),
              ),
            ),
            SizedBox(
              width: width,
              child: UnifiedMetricCard(
                title: S.balanceBank,
                amount: data?.bank ?? 0,
                icon: Icons.account_balance_rounded,
                iconColor: kEmerald,
                onTap: () => _selectTab(MainShell._bankTab),
              ),
            ),
            SizedBox(
              width: width,
              child: UnifiedMetricCard(
                title: S.balanceSavings,
                amount: data?.savings ?? 0,
                icon: Icons.savings_rounded,
                iconColor: const Color(0xFFC29024),
                onTap: () => _selectTab(MainShell._homeTab),
              ),
            ),
            SizedBox(
              width: width,
              child: UnifiedMetricCard(
                title: S.transferFromShopCard,
                amount: 0,
                icon: Icons.swap_horiz_rounded,
                iconColor: kEmerald,
                badge: S.transferShopHomeTitle,
                onTap: _openQuickTransfer,
              ),
            ),
            SizedBox(
              width: width,
              child: UnifiedMetricCard(
                title: S.navReports,
                amount: data?.todayNet ?? 0,
                icon: Icons.emoji_events_rounded,
                highlighted: true,
                onTap: () => _selectTab(_reportsTab),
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
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              fmtMoney(amount),
              textDirection: TextDirection.ltr,
              maxLines: 1,
              style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w900, color: color),
            ),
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
      case 'home_goods':
        return (Icons.inventory_2_rounded, const Color(0xFFB08423), S.opHomeGoods);
      case 'bank_deposit':
        return (Icons.arrow_downward_rounded, cGood, S.opBankDeposit);
      case 'bank_withdrawal':
        return (Icons.arrow_upward_rounded, cBad, S.opBankWithdrawal);
      case 'bank_to_goods':
        return (Icons.inventory_2_rounded, cBad, S.opBankToGoods);
      case 'bank_to_expenses':
        return (Icons.receipt_long_rounded, cBad, S.opBankToExpenses);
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
