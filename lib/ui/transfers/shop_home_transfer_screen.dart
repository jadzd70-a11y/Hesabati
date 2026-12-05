import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/ledger_repository.dart';
import '../../data/shop_repository.dart';
import '../widgets.dart';

/// شاشة التحويل النظيفة بين المحل والبيت — تخصم من صندوق المحل وتضيف لصندوق البيت تلقائياً بلا تكرار دخل
class ShopHomeTransferScreen extends StatefulWidget {
  final DatabaseService service;
  final DateTime? initialDate;

  const ShopHomeTransferScreen({
    super.key,
    required this.service,
    this.initialDate,
  });

  @override
  State<ShopHomeTransferScreen> createState() => _ShopHomeTransferScreenState();
}

class _ShopHomeTransferScreenState extends State<ShopHomeTransferScreen> {
  late final ShopRepository _shop;
  late final LedgerRepository _ledger;
  late DateTime _date;
  final _amountCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();

  double _shopAvailable = 0;
  double _homeBalance = 0;
  bool _loading = true;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _shop = ShopRepository(widget.service);
    _ledger = LedgerRepository(widget.service);
    final init = widget.initialDate ?? DateTime.now();
    _date = DateTime(init.year, init.month, init.day);
    _loadBalances();
  }

  @override
  void dispose() {
    _amountCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  String get _dateIso => isoDate(_date);

  String _formatSlashDate(DateTime d) {
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}/$m/$day';
  }

  Future<void> _loadBalances() async {
    final dayView = await _shop.getDay(_dateIso);
    final shopAvail = dayView.exists ? dayView.lacisToday : dayView.prevLacis;
    final homeBal = await _ledger.homeBalance();
    if (!mounted) return;
    setState(() {
      _shopAvailable = shopAvail;
      _homeBalance = homeBal;
      _loading = false;
    });
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: _date.isAfter(today) ? today : _date,
      firstDate: DateTime(2020),
      lastDate: DateTime(today.year + 1, 12, 31),
    );
    if (picked != null) {
      setState(() {
        _date = picked;
        _loading = true;
        _error = null;
      });
      await _loadBalances();
    }
  }

  Future<void> _submit() async {
    final val = parseAmount(_amountCtrl.text);
    if (val == null || val <= 0) {
      setState(() {
        _error = AppLanguage.instance.value == AppLang.ar
            ? 'يرجى إدخال مبلغ أكبر من الصفر'
            : 'Veuillez saisir un montant supérieur à zéro';
      });
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await _shop.transferToHome(
        date: _dateIso,
        amount: val,
        note: _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim(),
      );
      if (!mounted) return;
      await showHesabatiSuccessDialog(context);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _submitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    final isAr = AppLanguage.instance.value == AppLang.ar;

    return Scaffold(
      backgroundColor: night ? kNightBg : kIvory,
      body: Column(
        children: [
          UnifiedPageHeader(
            title: S.transferShopHomeTitle,
            onLeading: () => Navigator.of(context).pop(false),
            leadingIcon: isAr ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
            leadingTooltip: S.back,
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(color: kEmerald))
                : ListView(
                    padding: const EdgeInsets.fromLTRB(18, 22, 18, 28),
                    children: [
                      // بطاقة المصدر (المحل) -> الوجهة (البيت)
                      PremiumCard(
                        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [
                            Expanded(
                              child: _boxEndpoint(
                                context,
                                icon: Icons.storefront_rounded,
                                role: S.transferSourceLabel,
                                label: S.navShop,
                                balance: _shopAvailable,
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: Icon(
                                isAr ? Icons.arrow_back_rounded : Icons.arrow_forward_rounded,
                                size: 32,
                                color: night ? kNightEmerald : kEmerald,
                              ),
                            ),
                            Expanded(
                              child: _boxEndpoint(
                                context,
                                icon: Icons.home_rounded,
                                role: S.transferDestLabel,
                                label: S.navHome,
                                balance: _homeBalance,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 22),

                      // حقل المبلغ
                      Text(
                        S.amountShort,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                          color: night ? kNightText : kEmeraldDark,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                        decoration: BoxDecoration(
                          color: night ? kNightSurface : kWhite,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: night ? kNightBorder : const Color(0x22033629)),
                          boxShadow: night
                              ? null
                              : const [BoxShadow(color: Color(0x0F033629), blurRadius: 12, offset: Offset(0, 4))],
                        ),
                        child: Row(
                          children: [
                            Text(
                              'DH',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                                color: night ? kNightMuted : kMuted,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: TextField(
                                controller: _amountCtrl,
                                inputFormatters: const [westernDigitsInputFormatter],
                                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                textDirection: TextDirection.ltr,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontWeight: FontWeight.w900,
                                  fontSize: 24,
                                  color: night ? kNightText : kEmeraldDark,
                                ),
                                decoration: const InputDecoration(
                                  hintText: '0.00',
                                  border: InputBorder.none,
                                  enabledBorder: InputBorder.none,
                                  focusedBorder: InputBorder.none,
                                  filled: false,
                                ),
                                onSubmitted: (_) => _submit(),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),

                      // حقل التاريخ
                      Text(
                        S.dateField,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                          color: night ? kNightText : kEmeraldDark,
                        ),
                      ),
                      const SizedBox(height: 8),
                      InkWell(
                        borderRadius: BorderRadius.circular(18),
                        onTap: _pickDate,
                        child: Container(
                          height: 58,
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          decoration: BoxDecoration(
                            color: night ? kNightSurface : kWhite,
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(color: night ? kNightBorder : const Color(0x22033629)),
                            boxShadow: night
                                ? null
                                : const [BoxShadow(color: Color(0x0F033629), blurRadius: 12, offset: Offset(0, 4))],
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.calendar_month_rounded,
                                color: night ? kNightEmerald : kEmerald,
                                size: 22,
                              ),
                              Expanded(
                                child: Text(
                                  _formatSlashDate(_date),
                                  textAlign: TextAlign.center,
                                  textDirection: TextDirection.ltr,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w800,
                                    fontSize: 17,
                                    color: night ? kNightText : kEmeraldDark,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 22),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),

                      // ملاحظة اختيارية
                      TextField(
                        controller: _noteCtrl,
                        decoration: InputDecoration(
                          labelText: S.note,
                          prefixIcon: Icon(Icons.notes_rounded, color: night ? kNightMuted : kMuted),
                        ),
                      ),

                      if (_error != null) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: kBad.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Text(
                            _error!,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: night ? kNightError : kBad,
                              fontWeight: FontWeight.w700,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 26),

                      // زر تأكيد العملية
                      SizedBox(
                        height: 56,
                        child: FilledButton.icon(
                          onPressed: _submitting ? null : _submit,
                          icon: _submitting
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(strokeWidth: 2.2, color: kWhite),
                                )
                              : const Icon(Icons.check_rounded, size: 22),
                          label: Text(S.confirmOperation),
                          style: FilledButton.styleFrom(
                            backgroundColor: kEmerald,
                            foregroundColor: kWhite,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                            textStyle: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800),
                          ),
                        ),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _boxEndpoint(
    BuildContext context, {
    required IconData icon,
    required String role,
    required String label,
    required double balance,
  }) {
    final night = nightOf(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          role,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: night ? kNightMuted : kMuted,
          ),
        ),
        const SizedBox(height: 6),
        Container(
          width: 78,
          height: 78,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: night ? kNightEmeraldSoft : const Color(0xFFE3ECE6),
            border: Border.all(
              color: (night ? kNightEmerald : kEmerald).withValues(alpha: 0.25),
              width: 1.5,
            ),
          ),
          child: Icon(icon, size: 38, color: night ? kNightEmerald : kEmerald),
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w800,
            fontSize: 15,
            color: night ? kNightText : kEmeraldDark,
          ),
        ),
        const SizedBox(height: 2),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            fmtMoney(balance),
            textDirection: TextDirection.ltr,
            style: TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: 12,
              color: night ? kNightGold : const Color(0xFF8A6D1B),
            ),
          ),
        ),
      ],
    );
  }
}
