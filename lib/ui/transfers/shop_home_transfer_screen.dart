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

  double _shopAvailable = 0;
  double _homeBalance = 0;
  double _cashToday = 0;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _shop = ShopRepository(widget.service);
    _ledger = LedgerRepository(widget.service);
    final init = widget.initialDate ?? DateTime.now();
    _date = DateTime(init.year, init.month, init.day);
    _loadBalances();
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
      _cashToday = dayView.exists ? dayView.cashToday : 0;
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
      });
      await _loadBalances();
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

                      // مبلغ التحويل: للعرض فقط — مشتق من «مجموع كاش اليوم»، لا حقل ولا زر تعديل
                      Text(
                        S.transferAutoAmountLabel,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                          color: night ? kNightText : kEmeraldDark,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                        decoration: BoxDecoration(
                          color: night ? kNightSurface : kWhite,
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(color: night ? kNightBorder : const Color(0x22033629)),
                          boxShadow: night
                              ? null
                              : const [BoxShadow(color: Color(0x0F033629), blurRadius: 12, offset: Offset(0, 4))],
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.lock_rounded,
                              size: 18,
                              color: night ? kNightMuted : kMuted,
                            ),
                            const SizedBox(width: 10),
                            Text(
                              fmtMoney(_cashToday),
                              textDirection: TextDirection.ltr,
                              style: TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: 24,
                                color: night ? kNightGold : const Color(0xFF8A6D1B),
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              'DH',
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 15,
                                color: night ? kNightMuted : kMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _cashToday == 0 ? S.transferNoCashToday : S.transferAutoAmountExplain,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.6,
                          fontWeight: FontWeight.w700,
                          color: night ? kNightMuted : kMuted,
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

                      // تفسير القاعدة المالية (تحويل داخلي)
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: (night ? kNightEmeraldSoft : const Color(0xFFE3ECE6)),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.info_outline_rounded,
                              size: 18,
                              color: night ? kNightEmerald : kEmerald,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                S.cashTodayHelper,
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.6,
                                  fontWeight: FontWeight.w700,
                                  color: night ? kNightText : kEmeraldDark,
                                ),
                              ),
                            ),
                          ],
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
