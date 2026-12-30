import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../../data/shop_repository.dart';

/// نتيجة عدّ النقود: التفاصيل + المبلغ النهائي + لاكيس المعتمد.
class CashCountResult {
  final double total;
  final double lacis;
  final Map<double, int> counts;
  const CashCountResult({
    required this.total,
    required this.lacis,
    required this.counts,
  });
}

/// آلة حساب النقود — تُفتح من خانة لاكيس أو من «إغلاق يوم العمل».
///
/// العدّ ليس دخلاً جديداً: زر «اعتماد المجموع» ينسخ المجموع إلى خانة لاكيس فقط،
/// ويمكن تعديل لاكيس يدوياً قبل الحفظ.
Future<CashCountResult?> showCashCounterSheet(
  BuildContext context, {
  required String dateLabel,
  required double initialLacis,
  Map<double, int> initialCounts = const <double, int>{},
  bool closing = false,
}) {
  return showModalBottomSheet<CashCountResult>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _CashCounterSheet(
      dateLabel: dateLabel,
      initialLacis: initialLacis,
      initialCounts: initialCounts,
      closing: closing,
    ),
  );
}

class _CashCounterSheet extends StatefulWidget {
  final String dateLabel;
  final double initialLacis;
  final Map<double, int> initialCounts;
  final bool closing;
  const _CashCounterSheet({
    required this.dateLabel,
    required this.initialLacis,
    required this.initialCounts,
    required this.closing,
  });

  @override
  State<_CashCounterSheet> createState() => _CashCounterSheetState();
}

class _CashCounterSheetState extends State<_CashCounterSheet> {
  late final Map<double, TextEditingController> _countControllers;
  late final TextEditingController _lacis;
  final _formKey = GlobalKey<FormState>();
  bool _adopted = false;

  @override
  void initState() {
    super.initState();
    _countControllers = <double, TextEditingController>{
      for (final d in kCashDenominations)
        d: TextEditingController(
          text: (widget.initialCounts[d] ?? 0) > 0
              ? widget.initialCounts[d]!.toString()
              : '',
        ),
    };
    _lacis = TextEditingController(text: _fmtInput(widget.initialLacis));
  }

  @override
  void dispose() {
    for (final c in _countControllers.values) {
      c.dispose();
    }
    _lacis.dispose();
    super.dispose();
  }

  String _fmtInput(double v) {
    if (v == 0) return '';
    return v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);
  }

  int _countFor(double d) {
    final raw = _countControllers[d]!.text.trim();
    if (raw.isEmpty) return 0;
    return int.tryParse(toWesternDigits(raw)) ?? 0;
  }

  Map<double, int> get _counts => <double, int>{
        for (final d in kCashDenominations)
          if (_countFor(d) > 0) d: _countFor(d),
      };

  double get _total {
    var sum = 0.0;
    for (final d in kCashDenominations) {
      sum += d * _countFor(d);
    }
    return sum;
  }

  String _denomLabel(double d) =>
      d == d.roundToDouble() ? d.toInt().toString() : d.toStringAsFixed(2);

  void _adopt() {
    final total = _total;
    if (total <= 0) {
      showSnack(context, 'أدخل عدد القطع أو الأوراق أولاً.', isError: true);
      return;
    }
    setState(() {
      _lacis.text = _fmtInput(total);
      _adopted = true;
    });
    showSnack(context, 'تم اعتماد المجموع في لاكيس — يمكنك تعديله قبل الحفظ.');
  }

  void _resetCounts() {
    setState(() {
      for (final c in _countControllers.values) {
        c.clear();
      }
      _lacis.clear();
      _adopted = false;
    });
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    final lacis = _lacis.text.trim().isEmpty ? 0.0 : (parseAmount(_lacis.text) ?? double.nan);
    if (!lacis.isFinite || lacis < 0) {
      showSnack(context, 'مبلغ لاكيس غير صالح', isError: true);
      return;
    }
    final counts = _counts;
    final total = _total;
    // لا اختلاف بين الآلة والرصيد المحفوظ: المجموع النهائي هو لاكيس.
    if (counts.isNotEmpty && (total - lacis).abs() > 0.005) {
      showSnack(context,
          'المجموع (${fmtMoney(total)}) لا يطابق لاكيس (${fmtMoney(lacis)}). '
          'اعتمد المجموع أو صحّح الأعداد.',
          isError: true);
      return;
    }
    Navigator.of(context).pop(CashCountResult(
      total: total,
      lacis: lacis,
      counts: counts,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: FractionallySizedBox(
        heightFactor: 0.94,
        child: Container(
          decoration: BoxDecoration(
            color: scheme.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
            border: Border.all(color: kGold.withValues(alpha: 0.45)),
          ),
          child: Column(
            children: [
              const SizedBox(height: 8),
              Container(
                width: 46,
                height: 4,
                decoration: BoxDecoration(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 12, 6),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: kEmerald.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(13),
                      ),
                      child: const Icon(Icons.calculate_rounded, color: kEmerald),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.closing ? 'إغلاق يوم العمل — عدّ النقود' : 'آلة حساب النقود',
                            style: TextStyle(
                              color: scheme.onSurface,
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            widget.dateLabel,
                            style: TextStyle(
                              color: scheme.onSurfaceVariant,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'إغلاق',
                      onPressed: () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: Form(
                  key: _formKey,
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [Color(0xFF085840), Color(0xFF04392A)],
                          ),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: kGold.withValues(alpha: 0.55)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.payments_rounded, color: Color(0xFFF0CC6E)),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'المجموع النهائي',
                                style: TextStyle(
                                  color: kIvory.withValues(alpha: 0.9),
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            Text(
                              fmtMoney(_total),
                              key: const Key('cash_counter_total'),
                              textDirection: TextDirection.ltr,
                              style: const TextStyle(
                                color: Color(0xFFF0CC6E),
                                fontSize: 22,
                                fontWeight: FontWeight.w900,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                      ...kCashDenominations.map(_row),
                      const SizedBox(height: 14),
                      TextFormField(
                        key: const Key('cash_lacis_field'),
                        controller: _lacis,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        inputFormatters: <TextInputFormatter>[westernDigitsInputFormatter],
                        textDirection: TextDirection.ltr,
                        decoration: InputDecoration(
                          labelText: 'لاكيس اليوم — المبلغ المتبقي في الصندوق (درهم)',
                          isDense: true,
                          helperText: _adopted
                              ? 'تم اعتماد مجموع العدّ — يمكنك تعديل المبلغ يدوياً قبل الحفظ.'
                              : 'اكتب المبلغ يدوياً أو استعمل زر اعتماد المجموع.',
                        ),
                        validator: (v) {
                          final parsed = parseAmount(v ?? '');
                          if (!_lacis.text.trim().isEmpty && (parsed == null || parsed < 0)) {
                            return 'مبلغ غير صالح';
                          }
                          return null;
                        },
                      ),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        key: const Key('cash_count_adopt'),
                        onPressed: _adopt,
                        icon: const Icon(Icons.playlist_add_check_rounded),
                        label: const Text('اعتماد المجموع في لاكيس'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: kEmerald,
                          side: BorderSide(color: kGold.withValues(alpha: 0.7)),
                          padding: const EdgeInsets.symmetric(vertical: 13),
                        ),
                      ),
                      const SizedBox(height: 6),
                      TextButton.icon(
                        key: const Key('cash_count_reset'),
                        onPressed: _total == 0 && _lacis.text.isEmpty
                            ? null
                            : _resetCounts,
                        icon: const Icon(Icons.backspace_outlined, size: 18),
                        label: const Text('تصفير أعداد الآلة'),
                        style: TextButton.styleFrom(
                          foregroundColor: const Color(0xFF8C1D18),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'عدّ النقود ليس دخلاً جديداً: هو فقط تحديد المبلغ الموجود فعلياً في الصندوق. '
                        'لا يُخصم «الكاش اليوم» من لاكيس مرة ثانية.',
                        style: TextStyle(
                          fontSize: 11.5,
                          height: 1.45,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      key: const Key('cash_counter_save'),
                      onPressed: _save,
                      icon: Icon(widget.closing
                          ? Icons.lock_clock_rounded
                          : Icons.save_rounded),
                      label: Text(widget.closing
                          ? 'حفظ وإغلاق يوم العمل'
                          : 'حفظ لاكيس اليوم'),
                      style: FilledButton.styleFrom(
                        backgroundColor: kEmerald,
                        foregroundColor: kWhite,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(double d) {
    final scheme = Theme.of(context).colorScheme;
    final count = _countFor(d);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          SizedBox(
            width: 70,
            child: Text(
              '${_denomLabel(d)} د',
              textDirection: TextDirection.ltr,
              style: TextStyle(
                color: scheme.onSurface,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Expanded(
            child: TextField(
              key: Key('cash_count_${_denomLabel(d)}'),
              controller: _countControllers[d],
              keyboardType: TextInputType.number,
              inputFormatters: <TextInputFormatter>[FilteringTextInputFormatter.digitsOnly],
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.center,
              decoration: const InputDecoration(
                hintText: 'العدد',
                isDense: true,
              ),
              onChanged: (_) => setState(() => _adopted = false),
            ),
          ),
          SizedBox(
            width: 92,
            child: Text(
              count > 0 ? fmtMoney(d * count) : '—',
              textDirection: TextDirection.ltr,
              textAlign: TextAlign.end,
              style: TextStyle(
                color: count > 0 ? kEmerald : scheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
                fontSize: 12.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
