import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/shop_repository.dart';
import '../widgets.dart';

/// دفتر المحل اليومي — مجموع لاكيس، العامل، المصروفات، السلع، الربح اليومي والصافي
class ShopScreen extends StatefulWidget {
  final DatabaseService service;
  final VoidCallback onDashboard;
  const ShopScreen({super.key, required this.service, required this.onDashboard});

  @override
  State<ShopScreen> createState() => ShopScreenState();
}

class ShopScreenState extends State<ShopScreen> {
  late final ShopRepository _shop;
  DateTime _date = DateTime.now();
  final _lacis = TextEditingController();
  final _worker = TextEditingController();
  final _dailyProfit = TextEditingController();

  ShopDayView? _view;
  List<LedgerEntry> _expenses = [];
  List<LedgerEntry> _goods = [];
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _shop = ShopRepository(widget.service);
    for (final c in [_lacis, _worker, _dailyProfit]) {
      c.addListener(() => setState(() {}));
    }
    _load();
  }

  @override
  void dispose() {
    _lacis.dispose();
    _worker.dispose();
    _dailyProfit.dispose();
    super.dispose();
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
      _lacis.text = view.lacisToday == 0 && !view.exists ? '' : _trim(view.lacisToday);
      _worker.text = view.worker == 0 && !view.exists ? '' : _trim(view.worker);
      _dailyProfit.text = view.dailyProfit == 0 ? '' : _trim(view.dailyProfit);
    });
  }

  String _trim(double v) => v == v.truncateToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

  double get _lacisValue => parseAmount(_lacis.text) ?? 0;
  double get _workerValue => parseAmount(_worker.text) ?? 0;
  double get _profitValue => parseAmount(_dailyProfit.text) ?? 0;
  double get _netPreview =>
      (_lacisValue + _workerValue + (_view?.expensesTotal ?? 0) + (_view?.goodsTotal ?? 0) + _profitValue) -
      (_view?.prevLacis ?? 0);

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await _shop.saveDay(
        date: _dateIso,
        lacisToday: _lacisValue,
        worker: _workerValue,
        dailyProfit: _profitValue,
      );
      await _load();
      if (mounted) showSnack(context, S.daySaved);
    } catch (e) {
      if (mounted) showSnack(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SectionScaffold(
      title: S.shopTitle,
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
                  DaySelector(
                    date: _date,
                    onChange: (d) => setState(() {
                      _date = d;
                      _loading = true;
                      _load();
                    }),
                  ),
                  const SizedBox(height: 12),

                  // مبالغ اليوم الأساسية
                  PremiumCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        AmountTextField(controller: _lacis, label: S.lacisToday),
                        const SizedBox(height: 10),
                        AmountTextField(controller: _worker, label: S.worker),
                        const SizedBox(height: 12),
                        // المصروفات
                        Row(
                          children: [
                            const Icon(Icons.receipt_long_rounded, size: 18, color: kBad),
                            const SizedBox(width: 6),
                            Text('${S.shopExpenses} — ${fmtMoney(_view?.expensesTotal ?? 0)}',
                                style: const TextStyle(fontWeight: FontWeight.w700, color: kEmeraldDark, fontSize: 13.5)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        EntryAdder(
                          label: S.amountShort,
                          addLabel: S.add,
                          icon: Icons.add_rounded,
                          onAdd: (a, n) async {
                            await _shop.addExpense(_dateIso, a, n);
                            await _load();
                          },
                        ),
                        if (_expenses.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          ..._expenses.map((e) => _entryRow(e, kBad)),
                        ],
                        const SizedBox(height: 12),
                        const Divider(),
                        const SizedBox(height: 4),
                        // السلع
                        Row(
                          children: [
                            const Icon(Icons.inventory_2_rounded, size: 18, color: kEmerald),
                            const SizedBox(width: 6),
                            Text('${S.shopGoods} — ${fmtMoney(_view?.goodsTotal ?? 0)}',
                                style: const TextStyle(fontWeight: FontWeight.w700, color: kEmeraldDark, fontSize: 13.5)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        EntryAdder(
                          label: S.amountShort,
                          addLabel: S.add,
                          icon: Icons.add_rounded,
                          onAdd: (a, n) async {
                            await _shop.addGoods(_dateIso, a, n);
                            await _load();
                          },
                        ),
                        if (_goods.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          ..._goods.map((e) => _entryRow(e, kEmerald)),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),

                  // الربح اليومي والصافي
                  PremiumCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _dailyProfit,
                          keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true),
                          textDirection: TextDirection.ltr,
                          decoration: InputDecoration(
                            labelText: S.dailyProfit,
                            suffixText: 'DH',
                            filled: true,
                            fillColor: kGoldSoft.withValues(alpha: 0.35),
                            focusedBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(14),
                              borderSide: const BorderSide(color: kGold, width: 2),
                            ),
                            prefixIcon: const Icon(Icons.savings_rounded, color: Color(0xFF8A6D1B)),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(S.dailyProfitNote, style: const TextStyle(fontSize: 11, color: kMuted)),
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            gradient: kBrandGradient,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _calcRow(S.prevLacis, _view?.prevLacis ?? 0, kIvory),
                              const SizedBox(height: 6),
                              _calcRow(S.expensesTotal, _view?.expensesTotal ?? 0, kIvory),
                              const SizedBox(height: 6),
                              _calcRow(S.goodsTotal, _view?.goodsTotal ?? 0, kIvory),
                              const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Divider(color: Color(0x55FFFFFF))),
                              Row(
                                children: [
                                  const Icon(Icons.verified_rounded, color: kGold, size: 20),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(S.netProfit, style: const TextStyle(color: kIvory, fontWeight: FontWeight.w700, fontSize: 13.5)),
                                  ),
                                  Text(
                                    fmtMoney(_netPreview),
                                    textDirection: TextDirection.ltr,
                                    style: const TextStyle(color: kGold, fontWeight: FontWeight.w800, fontSize: 21),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  PrimaryButton(label: S.saveDay, icon: Icons.save_rounded, gold: true, onPressed: _saving ? null : _save),
                ],
              ),
            ),
    );
  }

  Widget _entryRow(LedgerEntry e, Color color) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          const Icon(Icons.remove_rounded, size: 16, color: kMuted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              e.note?.isNotEmpty == true ? e.note! : '—',
              style: const TextStyle(fontSize: 13, color: kEmeraldDark),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Text(
            fmtMoney(e.amount),
            textDirection: TextDirection.ltr,
            style: TextStyle(fontWeight: FontWeight.w700, color: color, fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _calcRow(String label, double value, Color textColor) {
    return Row(
      children: [
        Expanded(child: Text(label, style: TextStyle(color: textColor.withValues(alpha: 0.85), fontSize: 12.5))),
        Text(fmtMoney(value), textDirection: TextDirection.ltr, style: TextStyle(color: textColor, fontWeight: FontWeight.w700, fontSize: 13)),
      ],
    );
  }
}
