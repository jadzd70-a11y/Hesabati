import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/ledger_repository.dart';
import '../widgets.dart';

/// صندوق البيت — المداخيل والمصاريف والمدخرات والتحويلات مع البنك
class HomeBoxScreen extends StatefulWidget {
  final DatabaseService service;
  final VoidCallback onDashboard;
  const HomeBoxScreen({super.key, required this.service, required this.onDashboard});

  @override
  State<HomeBoxScreen> createState() => HomeBoxScreenState();
}

class HomeBoxScreenState extends State<HomeBoxScreen> {
  late final LedgerRepository _ledger;
  DateTime _date = DateTime.now();
  HomeDayView? _view;
  double _homeBalance = 0;
  double _savingsBalance = 0;
  List<dynamic> _income = [];
  List<dynamic> _expenses = [];
  List<dynamic> _purchases = [];
  List<dynamic> _savingsMoves = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _ledger = LedgerRepository(widget.service);
    _load();
  }

  String get _dateIso => isoDate(_date);
  Future<void> reload() => _load();

  Future<void> _load() async {
    final view = await _ledger.homeDayView(_dateIso);
    final home = await _ledger.homeBalance();
    final savings = await _ledger.savingsBalance();
    final income = await _ledger.homeIncomeFor(_dateIso);
    final expenses = await _ledger.homeExpensesFor(_dateIso);
    final purchases = await _ledger.homePurchasesFor(_dateIso);
    final moves = await _ledger.savingsMovesFor(_dateIso);
    if (!mounted) return;
    setState(() {
      _view = view;
      _homeBalance = home;
      _savingsBalance = savings;
      _income = income;
      _expenses = expenses;
      _purchases = purchases;
      _savingsMoves = moves;
      _loading = false;
    });
  }

  Future<void> _openAmountDialog({
    required String title,
    required IconData icon,
    required bool gold,
    required String confirmLabel,
    required Future<void> Function(double amount, String? note) action,
    required String successMessage,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AmountDialog(
        title: title,
        icon: icon,
        gold: gold,
        confirmLabel: confirmLabel,
        onSubmit: action,
      ),
    );
    if (ok == true && mounted) {
      await _load();
      if (!mounted) return;
      showSnack(context, successMessage);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SectionScaffold(
      title: S.homeTitle,
      onHomePressed: widget.onDashboard,
      trailing: const LanguageToggle(compact: true, light: true),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: kEmerald))
          : RefreshIndicator(
              color: kEmerald,
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
                children: [
                  // رصيد الصندوق الرئيسي
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      gradient: kBrandGradient,
                      borderRadius: BorderRadius.circular(22),
                      boxShadow: const [BoxShadow(color: Color(0x66033629), blurRadius: 26, offset: Offset(0, 12))],
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.home_rounded, color: kGold, size: 20),
                                  const SizedBox(width: 8),
                                  Text(S.homeBalance, style: const TextStyle(color: kIvory, fontSize: 13, fontWeight: FontWeight.w600)),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Text(
                                fmtMoney(_homeBalance),
                                textDirection: TextDirection.ltr,
                                style: const TextStyle(color: kWhite, fontSize: 30, fontWeight: FontWeight.w800),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                '${S.prevBalance}: ${fmtMoney(_view?.prevBalance ?? 0)}',
                                style: TextStyle(color: kIvory.withValues(alpha: 0.75), fontSize: 11.5),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          width: 74,
                          height: 74,
                          decoration: BoxDecoration(
                            color: kWhite.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: const Icon(Icons.savings_rounded, size: 40, color: kGold),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  DaySelector(
                    date: _date,
                    onChange: (d) => setState(() {
                      _date = d;
                      _loading = true;
                      _load();
                    }),
                  ),
                  const SizedBox(height: 12),

                  // القادم من المحل + مداخيل أخرى
                  PremiumCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _infoRow(Icons.storefront_rounded, S.fromShop, _view?.fromShop ?? 0, kGold),
                        const SizedBox(height: 10),
                        const Divider(),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            const Icon(Icons.add_circle_rounded, size: 18, color: kGood),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text('${S.otherIncome} — ${fmtMoney(_view?.otherIncome ?? 0)}',
                                  style: const TextStyle(fontWeight: FontWeight.w700, color: kEmeraldDark, fontSize: 13.5)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        EntryAdder(
                          label: S.amountShort,
                          addLabel: S.add,
                          icon: Icons.add_rounded,
                          onAdd: (a, n) async {
                            await _ledger.addHomeOtherIncome(_dateIso, a, n);
                            await _load();
                          },
                        ),
                        if (_income.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          ..._income.map((e) => _entryRow(e, kGood)),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // المصروفات ومشتريات البيت
                  PremiumCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.receipt_long_rounded, size: 18, color: kBad),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text('${S.homeExpenses} — ${fmtMoney(_view?.expenses ?? 0)}',
                                  style: const TextStyle(fontWeight: FontWeight.w700, color: kEmeraldDark, fontSize: 13.5)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        EntryAdder(
                          label: S.amountShort,
                          addLabel: S.add,
                          icon: Icons.add_rounded,
                          onAdd: (a, n) async {
                            await _ledger.addHomeExpense(_dateIso, a, n);
                            await _load();
                          },
                        ),
                        if (_expenses.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          ..._expenses.map((e) => _entryRow(e, kBad)),
                        ],
                        const SizedBox(height: 12),
                        const Divider(),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            const Icon(Icons.shopping_cart_rounded, size: 18, color: kBad),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text('${S.homePurchases} — ${fmtMoney(_view?.purchases ?? 0)}',
                                  style: const TextStyle(fontWeight: FontWeight.w700, color: kEmeraldDark, fontSize: 13.5)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        EntryAdder(
                          label: S.amountShort,
                          addLabel: S.add,
                          icon: Icons.add_rounded,
                          onAdd: (a, n) async {
                            await _ledger.addHomePurchase(_dateIso, a, n);
                            await _load();
                          },
                        ),
                        if (_purchases.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          ..._purchases.map((e) => _entryRow(e, kBad)),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // الإيداع/السحب مع البنك
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: kEmerald,
                            foregroundColor: kWhite,
                            minimumSize: const Size.fromHeight(54),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                          ),
                          onPressed: () => _openAmountDialog(
                            title: S.depositToBank,
                            icon: Icons.account_balance_rounded,
                            gold: false,
                            confirmLabel: S.depositToBank,
                            action: (a, n) => _ledger.bankDeposit(date: _dateIso, amount: a, note: n),
                            successMessage: S.depositOk,
                          ),
                          icon: const Icon(Icons.arrow_upward_rounded),
                          label: Text(S.depositToBank, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: kGold,
                            foregroundColor: kEmeraldDark,
                            minimumSize: const Size.fromHeight(54),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                          ),
                          onPressed: () => _openAmountDialog(
                            title: S.withdrawFromBank,
                            icon: Icons.account_balance_outlined,
                            gold: true,
                            confirmLabel: S.withdrawFromBank,
                            action: (a, n) => _ledger.bankWithdrawal(date: _dateIso, amount: a, note: n),
                            successMessage: S.withdrawOk,
                          ),
                          icon: const Icon(Icons.arrow_downward_rounded),
                          label: Text(S.withdrawFromBank, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),

                  // المدخرات — بارزة بحدود ذهبية
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFFFFFBEC),
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: kGold, width: 2),
                      boxShadow: const [BoxShadow(color: Color(0x33D6A638), blurRadius: 18, offset: Offset(0, 8))],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 46,
                              height: 46,
                              decoration: BoxDecoration(
                                color: kGold.withValues(alpha: 0.35),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: const Icon(Icons.savings_rounded, color: Color(0xFF8A6D1B), size: 26),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(S.savingsTitle, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17, color: kEmeraldDark)),
                            ),
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(S.savingsBalance, style: const TextStyle(fontSize: 11, color: kMuted)),
                                Text(
                                  fmtMoney(_savingsBalance),
                                  textDirection: TextDirection.ltr,
                                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 22, color: Color(0xFF8A6D1B)),
                                ),
                              ],
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(S.savingsNote, style: const TextStyle(fontSize: 10.5, color: kMuted)),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: kEmerald,
                                  minimumSize: const Size.fromHeight(52),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                ),
                                onPressed: () => _openAmountDialog(
                                  title: S.savingsDeposit,
                                  icon: Icons.savings_rounded,
                                  gold: false,
                                  confirmLabel: S.savingsDeposit,
                                  action: (a, n) => _ledger.savingsDeposit(date: _dateIso, amount: a, note: n),
                                  successMessage: S.depositOk,
                                ),
                                icon: const Icon(Icons.add_rounded),
                                label: Text(S.savingsDeposit, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: kGold,
                                  foregroundColor: kEmeraldDark,
                                  minimumSize: const Size.fromHeight(52),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                ),
                                onPressed: () => _openAmountDialog(
                                  title: S.savingsWithdraw,
                                  icon: Icons.savings_outlined,
                                  gold: true,
                                  confirmLabel: S.savingsWithdraw,
                                  action: (a, n) => _ledger.savingsWithdraw(date: _dateIso, amount: a, note: n),
                                  successMessage: S.withdrawOk,
                                ),
                                icon: const Icon(Icons.remove_rounded),
                                label: Text(S.savingsWithdraw, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                              ),
                            ),
                          ],
                        ),
                        if (_savingsMoves.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          const Divider(),
                          ..._savingsMoves.map((e) => _entryRow(e, const Color(0xFF8A6D1B))),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // المتبقي لليوم
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      gradient: kBrandGradient,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.account_balance_wallet_rounded, color: kGold, size: 22),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(S.remainingToday, style: const TextStyle(color: kIvory, fontWeight: FontWeight.w700, fontSize: 13.5)),
                        ),
                        Text(
                          fmtMoney(_view?.remaining ?? 0),
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(color: kGold, fontWeight: FontWeight.w800, fontSize: 20),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _infoRow(IconData icon, String label, double value, Color accent) {
    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(color: accent.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12)),
          child: Icon(icon, color: accent == kGold ? const Color(0xFF8A6D1B) : accent),
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(label, style: const TextStyle(fontWeight: FontWeight.w700, color: kEmeraldDark, fontSize: 13))),
        Text(fmtMoney(value), textDirection: TextDirection.ltr, style: TextStyle(fontWeight: FontWeight.w800, color: kEmeraldDark, fontSize: 15)),
      ],
    );
  }

  Widget _entryRow(dynamic e, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          const Icon(Icons.remove_rounded, size: 16, color: kMuted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              (e.note?.isNotEmpty == true) ? e.note! : '—',
              style: const TextStyle(fontSize: 12.5, color: kEmeraldDark),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(
            fmtMoney(e.amount),
            textDirection: TextDirection.ltr,
            style: TextStyle(fontWeight: FontWeight.w700, color: color, fontSize: 12.5),
          ),
        ],
      ),
    );
  }
}
