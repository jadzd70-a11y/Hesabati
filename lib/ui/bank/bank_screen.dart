import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/ledger_repository.dart';
import '../widgets.dart';

/// البنك — الرصيد، الإيداع/السحب (مرتبطان بالبيت)، وحساب المبالغ المنتظرة TPE
class BankScreen extends StatefulWidget {
  final DatabaseService service;
  final VoidCallback onDashboard;
  const BankScreen({super.key, required this.service, required this.onDashboard});

  @override
  State<BankScreen> createState() => BankScreenState();
}

class BankScreenState extends State<BankScreen> {
  late final LedgerRepository _ledger;
  double _bankBalance = 0;
  double _pendingBalance = 0;
  double _homeBalance = 0;
  List<dynamic> _pendingOps = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _ledger = LedgerRepository(widget.service);
    _load();
  }

  Future<void> reload() => _load();

  Future<void> _load() async {
    final bank = await _ledger.bankBalance();
    final pending = await _ledger.pendingBalance();
    final home = await _ledger.homeBalance();
    final ops = await _ledger.pendingOpsFor(limit: 8);
    if (!mounted) return;
    setState(() {
      _bankBalance = bank;
      _pendingBalance = pending;
      _homeBalance = home;
      _pendingOps = ops;
      _loading = false;
    });
  }

  Future<void> _openDialog({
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
      title: S.bankTitle,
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
                  // الرصيد البنكي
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
                                  const Icon(Icons.account_balance_rounded, color: kGold, size: 20),
                                  const SizedBox(width: 8),
                                  Text(S.bankBalance, style: const TextStyle(color: kIvory, fontSize: 13, fontWeight: FontWeight.w600)),
                                ],
                              ),
                              const SizedBox(height: 10),
                              Text(
                                fmtMoney(_bankBalance),
                                textDirection: TextDirection.ltr,
                                style: const TextStyle(color: kWhite, fontSize: 30, fontWeight: FontWeight.w800),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          width: 74,
                          height: 74,
                          decoration: BoxDecoration(color: kWhite.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(20)),
                          child: const Icon(Icons.account_balance_rounded, size: 40, color: kGold),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // الإيداع والسحب (مرتبطان بصندوق البيت فقط)
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: kEmerald,
                            minimumSize: const Size.fromHeight(56),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                          ),
                          onPressed: () => _openDialog(
                            title: S.depositFromHome,
                            icon: Icons.south_west_rounded,
                            gold: false,
                            confirmLabel: S.depositFromHome,
                            action: (a, n) => _ledger.bankDeposit(date: isoDate(DateTime.now()), amount: a, note: n),
                            successMessage: S.depositOk,
                          ),
                          icon: const Icon(Icons.south_west_rounded),
                          label: Text(S.depositFromHome, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: kGold,
                            foregroundColor: kEmeraldDark,
                            minimumSize: const Size.fromHeight(56),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                          ),
                          onPressed: () => _openDialog(
                            title: S.withdrawToHome,
                            icon: Icons.north_east_rounded,
                            gold: true,
                            confirmLabel: S.withdrawToHome,
                            action: (a, n) => _ledger.bankWithdrawal(date: isoDate(DateTime.now()), amount: a, note: n),
                            successMessage: S.withdrawOk,
                          ),
                          icon: const Icon(Icons.north_east_rounded),
                          label: Text(S.withdrawToHome, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${S.homeBalance}: ${fmtMoney(_homeBalance)}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 11, color: kMuted),
                  ),
                  const SizedBox(height: 12),

                  // المبالغ المنتظرة TPE
                  PremiumCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 46,
                              height: 46,
                              decoration: BoxDecoration(
                                color: kEmerald.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: const Icon(Icons.point_of_sale_rounded, color: kEmerald, size: 26),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(S.tpeTitle, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14.5, color: kEmeraldDark)),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(child: Text(S.tpeBalance, style: const TextStyle(fontWeight: FontWeight.w600, color: kMuted, fontSize: 13))),
                            Text(
                              fmtMoney(_pendingBalance),
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 22, color: kEmeraldDark),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(S.tpeNote, style: const TextStyle(fontSize: 10.5, color: kMuted)),
                        const SizedBox(height: 12),
                        Row(
                          children: [
                            Expanded(
                              child: OutlinedButton.icon(
                                onPressed: () => _openDialog(
                                  title: S.tpeAdd,
                                  icon: Icons.add_rounded,
                                  gold: false,
                                  confirmLabel: S.tpeAdd,
                                  action: (a, n) => _ledger.pendingAdd(date: isoDate(DateTime.now()), amount: a, note: n),
                                  successMessage: S.depositOk,
                                ),
                                icon: const Icon(Icons.add_rounded),
                                label: Text(S.tpeAdd, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5)),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: FilledButton.icon(
                                style: FilledButton.styleFrom(
                                  backgroundColor: kEmerald,
                                  minimumSize: const Size.fromHeight(52),
                                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                                ),
                                onPressed: () => _openDialog(
                                  title: S.tpeSettle,
                                  icon: Icons.check_circle_rounded,
                                  gold: false,
                                  confirmLabel: S.tpeSettle,
                                  action: (a, n) => _ledger.pendingSettle(date: isoDate(DateTime.now()), amount: a, note: n),
                                  successMessage: S.depositOk,
                                ),
                                icon: const Icon(Icons.check_circle_rounded),
                                label: Text(S.tpeSettle, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5)),
                              ),
                            ),
                          ],
                        ),
                        if (_pendingOps.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          const Divider(),
                          ..._pendingOps.map((e) => Padding(
                                padding: const EdgeInsets.symmetric(vertical: 3),
                                child: Row(
                                  children: [
                                    Text(formatDateShort(DateTime.parse(e.date)),
                                        textDirection: TextDirection.ltr,
                                        style: const TextStyle(fontSize: 11, color: kMuted)),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        e.note ?? '—',
                                        style: const TextStyle(fontSize: 12, color: kEmeraldDark),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                    Text(
                                      (e.amount >= 0 ? '+ ' : '- ') + fmtMoney(e.amount.abs()),
                                      textDirection: TextDirection.ltr,
                                      style: TextStyle(
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12,
                                        color: e.amount >= 0 ? kEmeraldDark : kBad,
                                      ),
                                    ),
                                  ],
                                ),
                              )),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
    );
  }
}
