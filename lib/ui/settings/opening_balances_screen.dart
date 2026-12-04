import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/i18n.dart';
import '../../core/theme.dart';
import '../../data/app_database.dart';
import '../../data/ledger_repository.dart';
import '../widgets.dart';

/// شاشة الأرصدة الافتتاحية الموحّدة — تُسجل مرة واحدة ويمكن تعديلها لاحقاً دون تكرار عند فتح التطبيق
class OpeningBalancesScreen extends StatefulWidget {
  final DatabaseService service;

  const OpeningBalancesScreen({
    super.key,
    required this.service,
  });

  @override
  State<OpeningBalancesScreen> createState() => _OpeningBalancesScreenState();
}

class _OpeningBalancesScreenState extends State<OpeningBalancesScreen> {
  late final LedgerRepository _ledger;

  double _shop = 0;
  double _home = 0;
  double _bank = 0;
  double _savings = 0;
  DateTime _startDate = DateTime(DateTime.now().year, 1, 1);

  bool _loading = true;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _ledger = LedgerRepository(widget.service);
    _load();
  }

  Future<void> _load() async {
    final data = await _ledger.allOpenings();
    DateTime parsedDate = DateTime(DateTime.now().year, 1, 1);
    if (data.startDate != null) {
      final tryParsed = DateTime.tryParse(data.startDate!);
      if (tryParsed != null) parsedDate = tryParsed;
    }
    if (!mounted) return;
    setState(() {
      _shop = data.shop;
      _home = data.home;
      _bank = data.bank;
      _savings = data.savings;
      _startDate = parsedDate;
      _loading = false;
    });
  }

  String _formatSlashDate(DateTime d) {
    final m = d.month.toString().padLeft(2, '0');
    final day = d.day.toString().padLeft(2, '0');
    return '${d.year}/$m/$day';
  }

  Future<void> _editBalance({
    required String title,
    required IconData icon,
    required double current,
    required ValueChanged<double> onChanged,
  }) async {
    final next = await showSingleValueDialog(
      context,
      title: title,
      icon: icon,
      initialValue: current,
    );
    if (next != null && mounted) {
      setState(() => onChanged(next));
    }
  }

  Future<void> _pickStartDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _startDate,
      firstDate: DateTime(2015),
      lastDate: DateTime(now.year + 2, 12, 31),
    );
    if (picked != null && mounted) {
      setState(() => _startDate = picked);
    }
  }

  Future<void> _saveAll() async {
    setState(() => _saving = true);
    try {
      await _ledger.saveOpeningBalances(
        shop: _shop,
        home: _home,
        bank: _bank,
        savings: _savings,
        startDate: isoDate(_startDate),
      );
      if (!mounted) return;
      await showHesabatiSuccessDialog(context);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) showSnack(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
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
            title: S.openingBalancesTitle,
            onLeading: () => Navigator.of(context).pop(false),
            leadingIcon: isAr ? Icons.chevron_right_rounded : Icons.chevron_left_rounded,
            leadingTooltip: S.back,
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator(color: kEmerald))
                : ListView(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                    children: [
                      // شريط التنبيه الذهبي الدافئ كما في التصميم المرجعي
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                        decoration: BoxDecoration(
                          color: night ? kNightGoldSoft : const Color(0xFFF6E3B4),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: kGold.withValues(alpha: 0.45)),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              decoration: const BoxDecoration(
                                color: Color(0xFFB5852A),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.info_rounded, color: kWhite, size: 20),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                S.openingBalancesNotice,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13,
                                  height: 1.45,
                                  color: night ? kNightText : const Color(0xFF3E3010),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      // 1) الرصيد الافتتاحي للمحل
                      _openingCard(
                        context,
                        icon: Icons.storefront_rounded,
                        label: S.openingShopLabel,
                        valueText: fmtMoney(_shop),
                        onTap: () => _editBalance(
                          title: S.openingShopLabel,
                          icon: Icons.storefront_rounded,
                          current: _shop,
                          onChanged: (v) => _shop = v,
                        ),
                      ),
                      const SizedBox(height: 10),

                      // 2) الرصيد الافتتاحي للبيت
                      _openingCard(
                        context,
                        icon: Icons.home_rounded,
                        label: S.openingHomeLabel,
                        valueText: fmtMoney(_home),
                        onTap: () => _editBalance(
                          title: S.openingHomeLabel,
                          icon: Icons.home_rounded,
                          current: _home,
                          onChanged: (v) => _home = v,
                        ),
                      ),
                      const SizedBox(height: 10),

                      // 3) الرصيد الافتتاحي للبنك
                      _openingCard(
                        context,
                        icon: Icons.account_balance_rounded,
                        label: S.openingBankLabel,
                        valueText: fmtMoney(_bank),
                        onTap: () => _editBalance(
                          title: S.openingBankLabel,
                          icon: Icons.account_balance_rounded,
                          current: _bank,
                          onChanged: (v) => _bank = v,
                        ),
                      ),
                      const SizedBox(height: 10),

                      // 4) تاريخ بداية الحسابات
                      _openingCard(
                        context,
                        icon: Icons.calendar_month_rounded,
                        label: S.openingStartDateLabel,
                        valueText: _formatSlashDate(_startDate),
                        onTap: _pickStartDate,
                      ),
                      const SizedBox(height: 10),

                      // 5) الرصيد الافتتاحي للمدخرات (الحفاظ التام على الميزة الموجودة)
                      _openingCard(
                        context,
                        icon: Icons.savings_rounded,
                        label: S.openingSavingsLabel,
                        valueText: fmtMoney(_savings),
                        onTap: () => _editBalance(
                          title: S.openingSavingsLabel,
                          icon: Icons.savings_rounded,
                          current: _savings,
                          onChanged: (v) => _savings = v,
                        ),
                      ),
                      const SizedBox(height: 20),

                      // زر حفظ التعديلات
                      SizedBox(
                        height: 54,
                        child: FilledButton.icon(
                          onPressed: _saving ? null : _saveAll,
                          icon: _saving
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: kWhite),
                                )
                              : const Icon(Icons.check_rounded, size: 22),
                          label: Text(S.saveEditsBtn),
                          style: FilledButton.styleFrom(
                            backgroundColor: kEmerald,
                            foregroundColor: kWhite,
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                            textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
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

  Widget _openingCard(
    BuildContext context, {
    required IconData icon,
    required String label,
    required String valueText,
    required VoidCallback onTap,
  }) {
    final night = nightOf(context);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          decoration: BoxDecoration(
            color: night ? kNightSurface : const Color(0xFFFCFBF7),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: night ? kNightBorder : const Color(0x1E033629),
            ),
            boxShadow: night
                ? const [BoxShadow(color: Color(0x30000000), blurRadius: 12, offset: Offset(0, 5))]
                : const [BoxShadow(color: Color(0x12033629), blurRadius: 14, offset: Offset(0, 5))],
          ),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: (night ? kNightEmerald : kEmerald).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, size: 27, color: night ? kNightEmerald : kEmerald),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                        color: night ? kNightText : kEmeraldDark,
                      ),
                    ),
                    const SizedBox(height: 6),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        valueText,
                        textDirection: TextDirection.ltr,
                        style: TextStyle(
                          fontWeight: FontWeight.w900,
                          fontSize: 21,
                          color: night ? kNightGold : kEmeraldDark,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Icon(
                Icons.edit_rounded,
                size: 18,
                color: night ? kNightMuted : kMuted.withValues(alpha: 0.7),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
