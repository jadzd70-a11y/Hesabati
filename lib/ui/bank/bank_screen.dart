import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/ledger_repository.dart';
import '../../data/shop_repository.dart';
import '../widgets.dart';

/// صفحة البنك — رصيد البنك، إيداع من صندوق البيت، سحب مع تحديد الوجهة (سلع / صندوق البيت / مصروفات)، وسجل العمليات البنكية (بدون TPE)
class BankScreen extends StatefulWidget {
  final DatabaseService service;
  final VoidCallback onDashboard;
  final VoidCallback? onOpenSettings;
  final VoidCallback? onDataChanged;

  const BankScreen({
    super.key,
    required this.service,
    required this.onDashboard,
    this.onOpenSettings,
    this.onDataChanged,
  });

  @override
  State<BankScreen> createState() => BankScreenState();
}

class BankScreenState extends State<BankScreen> {
  late final LedgerRepository _ledger;
  DateTime _date = DateTime.now();

  double _bankBalance = 0;
  double _homeBalance = 0;
  List<BankOpEntry> _ops = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _ledger = LedgerRepository(widget.service);
    _load();
  }

  String get _dateIso => isoDate(_date);

  Future<void> reload() => _load();

  void _notifyChanged() {
    widget.onDataChanged?.call();
  }

  Future<void> _load() async {
    final bank = await _ledger.bankBalance();
    final home = await _ledger.homeBalance();
    final ops = await _ledger.bankOperations(limit: 40);
    if (!mounted) return;
    setState(() {
      _bankBalance = bank;
      _homeBalance = home;
      _ops = ops;
      _loading = false;
    });
  }

  Future<void> _openDepositDialog() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AmountDialog(
        title: S.bankDepositBtn,
        icon: Icons.arrow_upward_rounded,
        gold: true,
        confirmLabel: S.bankDepositBtn,
        onSubmit: (a, n) => _ledger.bankDeposit(date: _dateIso, amount: a, note: n),
      ),
    );
    if (ok == true && mounted) {
      await _load();
      _notifyChanged();
      if (mounted) await showHesabatiSuccessDialog(context);
    }
  }

  Future<void> _openWithdrawDialog() async {
    final ok = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _BankWithdrawSheet(
        ledger: _ledger,
        dateIso: _dateIso,
        bankBalance: _bankBalance,
      ),
    );
    if (ok == true && mounted) {
      await _load();
      _notifyChanged();
      if (mounted) await showHesabatiSuccessDialog(context);
    }
  }

  String _opLabel(String kind) {
    switch (kind) {
      case 'home_to_bank':
        return S.bankOpInFromHome;
      case 'bank_to_home':
        return S.bankOpOutToHome;
      case 'bank_to_goods':
        return S.bankOpOutToGoods;
      case 'bank_to_expenses':
        return S.bankOpOutToExpenses;
      case 'pending_settle':
        return S.opPendingSettle;
      default:
        return S.opBankWithdrawal;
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
            title: S.navBank,
            subtitle: S.bankHeaderSubtitle,
            icon: Icons.account_balance_rounded,
            onLeading: widget.onDashboard,
            leadingIcon: Icons.grid_view_rounded,
            leadingTooltip: S.dashboardTitle,
            onSettings: widget.onOpenSettings,
            date: _date,
            onDateChanged: (d) {
              setState(() => _date = d);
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
                        // 1) بطاقة رصيد البنك البارزة
                        HeroBalanceCard(
                          label: S.bankBalanceHero,
                          amount: _bankBalance,
                          icon: Icons.account_balance_rounded,
                          subtitle: '${S.homeBalance}: ${fmtMoney(_homeBalance)}',
                        ),
                        const SizedBox(height: 14),

                        // 2) أزرار السحب من البنك (زمردي) والإيداع في البنك (ذهبي) كما في التصميم المرجعي
                        Row(
                          children: [
                            Expanded(
                              child: _actionCardButton(
                                context,
                                label: S.bankWithdrawBtn,
                                icon: Icons.arrow_downward_rounded,
                                isGold: false,
                                onTap: _openWithdrawDialog,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _actionCardButton(
                                context,
                                label: S.bankDepositBtn,
                                icon: Icons.arrow_upward_rounded,
                                isGold: true,
                                onTap: _openDepositDialog,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 16),

                        // 3) سجل آخر العمليات البنكية (التاريخ، المبلغ، ونوع العملية)
                        PremiumCard(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                children: [
                                  Icon(
                                    Icons.receipt_long_rounded,
                                    color: night ? kNightEmerald : kEmerald,
                                    size: 21,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      S.bankLatestOps,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w800,
                                        fontSize: 15.5,
                                        color: night ? kNightText : kEmeraldDark,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 10),
                              const Divider(height: 1),
                              if (_ops.isEmpty)
                                EmptyState(
                                  icon: Icons.account_balance_outlined,
                                  message: S.noBankOpsYet,
                                )
                              else
                                for (var i = 0; i < _ops.length; i++) ...[
                                  if (i > 0) const Divider(height: 1),
                                  _buildBankOpRow(context, _ops[i]),
                                ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _actionCardButton(
    BuildContext context, {
    required String label,
    required IconData icon,
    required bool isGold,
    required VoidCallback onTap,
  }) {
    final bgGradient = isGold
        ? const LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [Color(0xFFF3D47E), Color(0xFFDFB247)],
          )
        : const LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [Color(0xFF085B43), kEmeraldDark],
          );
    final fg = isGold ? kEmeraldDark : kWhite;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Ink(
          height: 92,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
          decoration: BoxDecoration(
            gradient: bgGradient,
            borderRadius: BorderRadius.circular(20),
            boxShadow: const [
              BoxShadow(color: Color(0x22033629), blurRadius: 14, offset: Offset(0, 6)),
            ],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: fg, size: 28),
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBankOpRow(BuildContext context, BankOpEntry op) {
    final night = nightOf(context);
    final isPositive = op.signedAmount >= 0;
    final tint = isPositive ? darkSafeGood(context) : darkSafeBad(context);
    final sign = isPositive ? '+ ' : '- ';
    final title = _opLabel(op.kind);
    final subtitle = (op.note != null && op.note!.trim().isNotEmpty)
        ? '${op.date} · ${op.note}'
        : op.date;

    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: op.id == null
          ? null
          : () => showEditEntryDialog(
                context,
                title: S.editOperation,
                entry: LedgerEntry(
                  id: op.id,
                  date: op.date,
                  amount: op.amount,
                  note: op.note,
                ),
                onUpdate: (a, n) async {
                  await _ledger.updateTransferEntry(op.id!, a, n);
                  await _load();
                  _notifyChanged();
                },
                onDelete: () async {
                  await _ledger.deleteTransferEntry(op.id!);
                  await _load();
                  _notifyChanged();
                },
              ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 11),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: tint.withValues(alpha: 0.13),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                isPositive ? Icons.arrow_downward_rounded : Icons.arrow_upward_rounded,
                color: tint,
                size: 19,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 13.5,
                      color: night ? kNightText : kEmeraldDark,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    textDirection: TextDirection.ltr,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: night ? kNightMuted : kMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$sign${fmtMoney(op.amount)}',
              textDirection: TextDirection.ltr,
              style: TextStyle(
                fontWeight: FontWeight.w900,
                fontSize: 14,
                color: tint,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BankWithdrawSheet extends StatefulWidget {
  final LedgerRepository ledger;
  final String dateIso;
  final double bankBalance;

  const _BankWithdrawSheet({
    required this.ledger,
    required this.dateIso,
    required this.bankBalance,
  });

  @override
  State<_BankWithdrawSheet> createState() => _BankWithdrawSheetState();
}

class _BankWithdrawSheetState extends State<_BankWithdrawSheet> {
  BankWithdrawTarget? _target;
  final _amountCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_target == null) {
      setState(() {
        _error = AppLanguage.instance.value == AppLang.ar
            ? 'يرجى اختيار وجهة السحب أولاً (سلع أو صندوق البيت أو مصروفات)'
            : 'Veuillez choisir une destination (Marchandises, Caisse ou Dépenses)';
      });
      return;
    }
    final val = parseAmount(_amountCtrl.text);
    if (val == null || val <= 0) {
      setState(() {
        _error = AppLanguage.instance.value == AppLang.ar
            ? 'المبلغ يجب أن يكون أكبر من الصفر'
            : 'Le montant doit être supérieur à zéro';
      });
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.ledger.bankWithdrawal(
        date: widget.dateIso,
        amount: val,
        note: _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
        target: _target!,
      );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        decoration: BoxDecoration(
          color: night ? kNightBg : kIvory,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 44,
                    height: 4,
                    decoration: BoxDecoration(
                      color: night ? kNightBorder : const Color(0x33033629),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: kEmerald.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(Icons.arrow_downward_rounded, color: night ? kNightEmerald : kEmerald),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            S.bankWithdrawBtn,
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 16.5,
                              color: night ? kNightText : kEmeraldDark,
                            ),
                          ),
                          Text(
                            '${S.bankBalanceHero}: ${fmtMoney(widget.bankBalance)}',
                            textDirection: TextDirection.ltr,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: night ? kNightGold : const Color(0xFF8A6D1B),
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: _busy ? null : () => Navigator.of(context).pop(false),
                      icon: Icon(Icons.close_rounded, color: night ? kNightMuted : kMuted),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // اختيار الوجهة الإجباري (سلع / صندوق البيت / مصروفات)
                Text(
                  S.chooseWithdrawDest,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13,
                    color: night ? kNightText : kEmeraldDark,
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: _destOption(
                        context,
                        target: BankWithdrawTarget.goods,
                        label: S.destGoods,
                        icon: Icons.inventory_2_rounded,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _destOption(
                        context,
                        target: BankWithdrawTarget.homeBox,
                        label: S.destHomeBox,
                        icon: Icons.home_rounded,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _destOption(
                        context,
                        target: BankWithdrawTarget.expenses,
                        label: S.destExpenses,
                        icon: Icons.receipt_long_rounded,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                TextField(
                  controller: _amountCtrl,
                  inputFormatters: const [westernDigitsInputFormatter],
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 19),
                  decoration: InputDecoration(
                    labelText: S.amount,
                    hintText: '0.00',
                    suffixText: 'DH',
                  ),
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _noteCtrl,
                  decoration: InputDecoration(labelText: S.note, isDense: true),
                  onSubmitted: (_) => _submit(),
                ),

                if (_error != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: night ? kNightError : kBad,
                      fontWeight: FontWeight.w700,
                      fontSize: 12.5,
                    ),
                  ),
                ],
                const SizedBox(height: 18),

                PrimaryButton(
                  label: S.confirmOperation,
                  icon: Icons.check_rounded,
                  onPressed: _busy ? null : _submit,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _destOption(
    BuildContext context, {
    required BankWithdrawTarget target,
    required String label,
    required IconData icon,
  }) {
    final night = nightOf(context);
    final selected = _target == target;
    return GestureDetector(
      onTap: () => setState(() {
        _target = target;
        _error = null;
      }),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 6),
        decoration: BoxDecoration(
          color: selected
              ? kEmerald
              : (night ? kNightSurface : kWhite),
          borderRadius: BorderRadius.circular(15),
          border: Border.all(
            color: selected
                ? kGoldLight
                : (night ? kNightBorder : const Color(0x22033629)),
            width: selected ? 1.8 : 1,
          ),
          boxShadow: selected
              ? const [BoxShadow(color: Color(0x28033629), blurRadius: 10, offset: Offset(0, 4))]
              : null,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 24,
              color: selected ? kGoldLight : (night ? kNightEmerald : kEmerald),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 12,
                color: selected ? kWhite : (night ? kNightText : kEmeraldDark),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
