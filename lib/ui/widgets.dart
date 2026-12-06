import 'package:flutter/material.dart';

import '../core/formatters.dart';
import '../core/i18n.dart';
import '../core/theme.dart';
import '../data/shop_repository.dart';

/// — الهوية البصرية الكريمية الموحدة: نضمن عدم تحول الخلفية إلى الأخضر الداكن أبداً —
bool nightOf(BuildContext context) => false;
Color darkSafeText(BuildContext c) => nightOf(c) ? kNightText : kEmeraldDark;
Color darkSafeMuted(BuildContext c) => nightOf(c) ? kNightMuted : kMuted;
Color darkSafeCard(BuildContext c) => nightOf(c) ? kNightSurface : kWhite;
Color darkSafeHigh(BuildContext c) => nightOf(c) ? kNightSurfaceHigh : const Color(0xFFEDEAE0);
Color darkSafeBorder(BuildContext c) => nightOf(c) ? kNightBorder : const Color(0x0F033629);
Color darkSafeBrand(BuildContext c) => nightOf(c) ? kNightEmerald : kEmerald;
Color darkSafeGold(BuildContext c) => nightOf(c) ? kNightGold : kGold;
Color darkSafeGood(BuildContext c) => nightOf(c) ? const Color(0xFF5BD49A) : kGood;
Color darkSafeBad(BuildContext c) => nightOf(c) ? const Color(0xFFFF8A70) : kBad;

/// الشعار — صورة الشعار الذهبي مع بديل مرسوم برمجياً إن تعذر تحميلها
class AppLogo extends StatelessWidget {
  final double size;
  final bool withGlow;
  const AppLogo({super.key, required this.size, this.withGlow = true});

  @override
  Widget build(BuildContext context) {
    final image = Image.asset(
      'assets/brand/logo_mark_v2.png',
      width: size,
      height: size,
      fit: BoxFit.contain,
      errorBuilder: (context, error, stackTrace) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _LogoFallbackPainter()),
      ),
    );
    if (!withGlow) return SizedBox(width: size, height: size, child: image);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        boxShadow: [
          BoxShadow(
            color: kGold.withValues(alpha: 0.35),
            blurRadius: size * 0.45,
            spreadRadius: size * 0.02,
          ),
        ],
      ),
      child: image,
    );
  }
}

/// بديل الشعار — أعمدة وسهم (ذهبي) يُرسم عند غياب الأصل
class _LogoFallbackPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.shortestSide / 2048.0;
    final gradient = const LinearGradient(
      begin: Alignment(0, -1),
      end: Alignment(0, 1),
      colors: [Color(0xFFEAC96B), Color(0xFFD6A638), Color(0xFFB08423)],
    );
    final rect = Offset.zero & size;
    final paint = Paint()..shader = gradient.createShader(rect);

    const barW = 280.0;
    const gap = 170.0;
    const totalW = 3 * barW + 2 * gap;
    final x0 = (size.width - totalW * scale) / 2;
    const baseY = 1560.0;
    const tops = [1050.0, 720.0, 430.0];
    for (var i = 0; i < 3; i++) {
      final x = x0 + i * (barW + gap) * scale;
      final top = tops[i] * scale;
      final rrect = RRect.fromRectAndRadius(
        Rect.fromLTRB(x, top, x + barW * scale, baseY * scale),
        Radius.circular(barW / 2 * scale),
      );
      canvas.drawRRect(rrect, paint);
    }
    // السهم
    final pStart = Offset(215 * scale, 1475 * scale);
    final pEnd = Offset(1690 * scale, 730 * scale);
    final dir = pEnd - pStart;
    final length = dir.distance;
    final u = dir / length;
    final n = Offset(-u.dy, u.dx);
    final halfThick = 66.0 * scale;
    final shaft = Path()
      ..moveTo(pStart.dx + n.dx * halfThick, pStart.dy + n.dy * halfThick)
      ..lineTo(pStart.dx - n.dx * halfThick, pStart.dy - n.dy * halfThick)
      ..lineTo(pEnd.dx - n.dx * halfThick, pEnd.dy - n.dy * halfThick)
      ..lineTo(pEnd.dx + n.dx * halfThick, pEnd.dy + n.dy * halfThick)
      ..close();
    canvas.drawPath(shaft, paint);
    const headLen = 330.0;
    const headHalf = 235.0;
    final apex = pEnd + u * headLen * scale;
    final head = Path()
      ..moveTo(apex.dx, apex.dy)
      ..lineTo(pEnd.dx + n.dx * headHalf * scale, pEnd.dy + n.dy * headHalf * scale)
      ..lineTo(pEnd.dx - n.dx * headHalf * scale, pEnd.dy - n.dy * headHalf * scale)
      ..close();
    canvas.drawPath(head, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

/// مبدّل اللغة — العربية/الفرنسية
class LanguageToggle extends StatelessWidget {
  final bool compact;
  final bool light;
  const LanguageToggle({super.key, this.compact = false, this.light = false});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AppLang>(
      valueListenable: AppLanguage.instance,
      builder: (context, lang, _) {
        final isAr = lang == AppLang.ar;
        final fg = light ? kEmerald : kIvory;
        final border = light ? kEmerald.withValues(alpha: 0.35) : kWhite.withValues(alpha: 0.28);
        final bg = light ? kEmerald.withValues(alpha: 0.08) : kWhite.withValues(alpha: 0.10);
        return GestureDetector(
          onTap: AppLanguage.instance.toggle,
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 12, vertical: compact ? 6 : 8),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: border, width: 1.2),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.translate_rounded, size: compact ? 15 : 17, color: fg),
                SizedBox(width: compact ? 4 : 6),
                Text(
                  isAr ? 'FR' : 'AR',
                  style: TextStyle(
                    color: fg,
                    fontSize: compact ? 11.5 : 12.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.5,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// غلاف شاشات الأقسام — ترويسة فاتحة بلون التطبيق
class SectionScaffold extends StatelessWidget {
  final String title;
  final VoidCallback onHomePressed;
  final Widget? trailing;
  final Widget body;
  const SectionScaffold({
    super.key,
    required this.title,
    required this.onHomePressed,
    this.trailing,
    required this.body,
  });

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    final bg = night ? kNightBg : kIvory;
    return Scaffold(
      backgroundColor: bg,
      appBar: AppBar(
        backgroundColor: bg,
        foregroundColor: night ? kNightText : kEmeraldDark,
        elevation: 0,
        centerTitle: true,
        title: Text(title, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15.5, color: night ? kNightText : kEmeraldDark)),
        leading: IconButton(
          icon: const Icon(Icons.grid_view_rounded),
          tooltip: S.dashboardTitle,
          onPressed: onHomePressed,
        ),
        actions: [
          ?trailing,
          const SizedBox(width: 10),
        ],
      ),
      body: body,
    );
  }
}

/// بطاقة بيضاء بحافة ناعمة وظل خفيف
class PremiumCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  const PremiumCard({super.key, required this.child, this.padding = const EdgeInsets.all(16)});

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: night ? kNightSurface : kWhite,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: night ? kNightBorder : const Color(0x0F033629)),
        boxShadow: night
            ? const [BoxShadow(color: Color(0x40000000), blurRadius: 24, offset: Offset(0, 12))]
            : const [BoxShadow(color: Color(0x14333629), blurRadius: 22, offset: Offset(0, 10))],
      ),
      child: child,
    );
  }
}

/// ترويسة قسم داخل بطاقة — أيقونة ذهبية ناعمة وعنوان
class SectionHeader extends StatelessWidget {
  final IconData icon;
  final String title;
  final Widget? trailing;
  const SectionHeader({super.key, required this.icon, required this.title, this.trailing});

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    return Row(
      children: [
        Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: night ? kNightGoldSoft : kGoldSoft.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, size: 20, color: night ? kNightGold : const Color(0xFF8A6D1B)),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(title, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15, color: night ? kNightText : kEmeraldDark)),
        ),
        ?trailing,
      ],
    );
  }
}

/// محدّد اليوم — السابق/التالي مع فتح منتقي التاريخ
class DaySelector extends StatelessWidget {
  final DateTime date;
  final ValueChanged<DateTime> onChange;
  const DaySelector({super.key, required this.date, required this.onChange});

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    final isAr = AppLanguage.instance.value == AppLang.ar;
    final day = DateTime(date.year, date.month, date.day);
    final today = DateTime.now();
    final isToday = day.year == today.year && day.month == today.month && day.day == today.day;
    final prevIcon = isAr ? Icons.chevron_right_rounded : Icons.chevron_left_rounded;
    final nextIcon = isAr ? Icons.chevron_left_rounded : Icons.chevron_right_rounded;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: night ? kNightSurface : kWhite,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: night ? kNightBorder : const Color(0x14033629)),
      ),
      child: Row(
        children: [
          IconButton(
            icon: Icon(prevIcon, color: night ? kNightEmerald : kEmerald),
            onPressed: () => onChange(day.subtract(const Duration(days: 1))),
          ),
          Expanded(
            child: GestureDetector(
              onTap: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: day,
                  firstDate: DateTime(2020),
                  lastDate: DateTime(today.year, today.month, today.day),
                );
                if (picked != null) onChange(picked);
              },
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.calendar_today_rounded, size: 13, color: night ? kNightMuted : kMuted),
                      const SizedBox(width: 6),
                      Text(
                        formatDateLong(day),
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13, color: night ? kNightText : kEmeraldDark),
                      ),
                    ],
                  ),
                  if (!isToday)
                    GestureDetector(
                      onTap: () => onChange(DateTime(today.year, today.month, today.day)),
                      child: Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text('↩ ${S.today}', style: const TextStyle(fontSize: 11, color: kEmerald, fontWeight: FontWeight.w700)),
                      ),
                    ),
                ],
              ),
            ),
          ),
          IconButton(
            icon: Icon(nextIcon, color: isToday ? const Color(0xFFB9C6BD) : (night ? kNightEmerald : kEmerald)),
            onPressed: isToday ? null : () => onChange(day.add(const Duration(days: 1))),
          ),
        ],
      ),
    );
  }
}

/// بطاقة رصيد — أيقونة + تسمية + مبلغ
class BalanceTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final double amount;
  final Color accent;
  final VoidCallback? onTap;
  const BalanceTile({
    super.key,
    required this.icon,
    required this.label,
    required this.amount,
    this.accent = kEmerald,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(13),
        decoration: BoxDecoration(
          color: night ? kNightSurface : kWhite,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: night ? kNightBorder : const Color(0x0F033629)),
          boxShadow: night
              ? const [BoxShadow(color: Color(0x33000000), blurRadius: 18, offset: Offset(0, 8))]
              : const [BoxShadow(color: Color(0x10333629), blurRadius: 14, offset: Offset(0, 6))],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, size: 19, color: accent),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 11.5, color: night ? kNightMuted : kMuted, fontWeight: FontWeight.w700),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              fmtMoney(amount),
              textDirection: TextDirection.ltr,
              style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17.5, color: night ? kNightText : kEmeraldDark),
            ),
          ],
        ),
      ),
    );
  }
}

/// سطر عملية — أيقونة ملوّنة + تفاصيل + مبلغ
class OpTile extends StatelessWidget {
  final IconData icon;
  final Color tint;
  final String title;
  final String? subtitle;
  final double amount;
  final bool showSign;
  const OpTile({
    super.key,
    required this.icon,
    required this.tint,
    required this.title,
    this.subtitle,
    required this.amount,
    this.showSign = false,
  });

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    final positive = amount >= 0;
    final amountColor = showSign ? (positive ? darkSafeGood(context) : darkSafeBad(context)) : (night ? kNightText : kEmeraldDark);
    final sign = showSign ? (positive ? '+ ' : '− ') : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 20, color: tint),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  toWesternDigits(title),
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: night ? kNightText : kEmeraldDark),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Text(
                    toWesternDigits(subtitle!),
                    style: TextStyle(fontSize: 10.5, color: night ? kNightMuted : kMuted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '$sign${fmtMoney(amount.abs())}',
            textDirection: TextDirection.ltr,
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5, color: amountColor),
          ),
        ],
      ),
    );
  }
}

/// زر ثانوي (إطار زمردي) بعرض كامل
class SecondaryButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  const SecondaryButton({super.key, required this.label, required this.icon, this.onPressed});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: OutlinedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 19),
        label: Text(label, overflow: TextOverflow.ellipsis),
        style: OutlinedButton.styleFrom(
          textStyle: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800),
        ),
      ),
    );
  }
}

/// زر أساسي — زمردي أو ذهبي
class PrimaryButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool gold;
  const PrimaryButton({super.key, required this.label, required this.icon, this.onPressed, this.gold = false});

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    return SizedBox(
      width: double.infinity,
      height: 56,
      child: FilledButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 20),
        label: Text(label, overflow: TextOverflow.ellipsis),
        style: FilledButton.styleFrom(
          backgroundColor: gold ? (night ? kNightGold : kGold) : (night ? kNightEmerald : kEmerald),
          foregroundColor: gold ? kEmeraldDark : (night ? const Color(0xFF04231A) : kWhite),
          disabledBackgroundColor: night ? const Color(0xFF2A3A30) : const Color(0xFFB9C6BD),
          textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
        ),
      ),
    );
  }
}

/// الشريط السفلي الموحّد — زمردي داكن مع إضاءة ذهبية للقسم النشط (المحل، البيت، البنك، التقارير)
class HesabatiBottomBar extends StatelessWidget {
  /// -1 = لوحة القيادة (لا تبويب مضاء)
  final int activeIndex;
  final ValueChanged<int> onSelect;
  const HesabatiBottomBar({super.key, required this.activeIndex, required this.onSelect});

  static const List<(IconData, String Function())> _tabs = [
    (Icons.storefront_rounded, _navShop),
    (Icons.home_rounded, _navHome),
    (Icons.account_balance_rounded, _navBank),
    (Icons.trending_up_rounded, _navReports),
  ];

  static String _navShop() => S.navShop;
  static String _navHome() => S.navHome;
  static String _navBank() => S.navBank;
  static String _navReports() => S.navReports;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF074E3A), kEmeraldDark],
        ),
        border: Border(top: BorderSide(color: kGold.withValues(alpha: 0.35), width: 1)),
        boxShadow: const [
          BoxShadow(color: Color(0x33000000), blurRadius: 18, offset: Offset(0, -4)),
        ],
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 66,
          child: Row(
            children: [
              for (var i = 0; i < _tabs.length; i++)
                Expanded(child: _buildTab(context, i)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTab(BuildContext context, int index) {
    final (icon, label) = _tabs[index];
    final selected = activeIndex == index;
    final fg = selected ? kGoldLight : kIvory.withValues(alpha: 0.88);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onSelect(index),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          decoration: selected
              ? BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      kGold.withValues(alpha: 0.24),
                      kGold.withValues(alpha: 0.05),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(16),
                  border: Border(
                    top: BorderSide(color: kGoldLight, width: 2.5),
                  ),
                )
              : null,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 23, color: fg),
              const SizedBox(height: 2),
              Text(
                label(),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  color: fg,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// حالة فارغة — أيقونة ناعمة ونص توجيهي
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String message;
  const EmptyState({super.key, required this.icon, required this.message});

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 18),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 76,
            height: 76,
            decoration: BoxDecoration(
              color: night ? kNightEmerald.withValues(alpha: 0.10) : kEmerald.withValues(alpha: 0.07),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 34, color: night ? kNightEmerald.withValues(alpha: 0.75) : kEmerald.withValues(alpha: 0.45)),
          ),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12, color: night ? kNightMuted : kMuted, height: 1.6),
          ),
        ],
      ),
    );
  }
}

/// حقل مبلغ قياسي
class AmountTextField extends StatelessWidget {
  final TextEditingController controller;
  final String label;
  final bool allowNegative;
  const AmountTextField({super.key, required this.controller, required this.label, this.allowNegative = false});

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      inputFormatters: const [westernDigitsInputFormatter],
      keyboardType: TextInputType.numberWithOptions(decimal: true, signed: allowNegative),
      textDirection: TextDirection.ltr,
      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17, color: nightOf(context) ? kNightText : null),
      decoration: InputDecoration(
        labelText: label,
        suffixText: 'DH',
        suffixStyle: TextStyle(fontWeight: FontWeight.w800, color: nightOf(context) ? kNightMuted : kMuted),
      ),
    );
  }
}

/// مُضيف القيود — مبلغ + ملاحظة + زر
class EntryAdder extends StatefulWidget {
  final String label;
  final String addLabel;
  final IconData icon;
  final Future<void> Function(double amount, String? note) onAdd;
  const EntryAdder({
    super.key,
    required this.label,
    required this.addLabel,
    required this.icon,
    required this.onAdd,
  });

  @override
  State<EntryAdder> createState() => _EntryAdderState();
}

class _EntryAdderState extends State<EntryAdder> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final value = parseAmount(_amount.text);
    if (value == null || value <= 0) {
      showSnack(context, AppLanguage.instance.value == AppLang.ar
          ? 'المبلغ يجب أن يكون أكبر من الصفر'
          : 'Le montant doit être supérieur à zéro', isError: true);
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.onAdd(value, _note.text.trim().isEmpty ? null : _note.text.trim());
      _amount.clear();
      _note.clear();
    } catch (e) {
      if (mounted) showSnack(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          flex: 5,
          child: TextField(
            controller: _amount,
            inputFormatters: const [westernDigitsInputFormatter],
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textDirection: TextDirection.ltr,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: widget.label,
              suffixText: 'DH',
              isDense: true,
            ),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          flex: 4,
          child: TextField(
            controller: _note,
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              labelText: S.note,
              isDense: true,
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 50,
          height: 50,
          child: FilledButton(
            onPressed: _busy ? null : _submit,
            style: FilledButton.styleFrom(
              backgroundColor: nightOf(context) ? kNightEmerald : kEmerald,
              foregroundColor: nightOf(context) ? const Color(0xFF04231A) : kWhite,
              minimumSize: const Size(50, 50),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              padding: EdgeInsets.zero,
            ),
            child: _busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.2, color: kWhite),
                  )
                : Icon(widget.icon, size: 22),
          ),
        ),
      ],
    );
  }
}

/// نافذة إدخال مبلغ — تُعيد true عبر الزر فقط بعد نجاح العملية
class AmountDialog extends StatefulWidget {
  final String title;
  final IconData icon;
  final bool gold;
  final String confirmLabel;
  final Future<void> Function(double amount, String? note) onSubmit;
  const AmountDialog({
    super.key,
    required this.title,
    required this.icon,
    this.gold = false,
    required this.confirmLabel,
    required this.onSubmit,
  });

  @override
  State<AmountDialog> createState() => _AmountDialogState();
}

class _AmountDialogState extends State<AmountDialog> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _confirm() async {
    final value = parseAmount(_amount.text);
    if (value == null || value <= 0) {
      setState(() => _error = AppLanguage.instance.value == AppLang.ar
          ? 'المبلغ يجب أن يكون أكبر من الصفر'
          : 'Le montant doit être supérieur à zéro');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onSubmit(value, _note.text.trim().isEmpty ? null : _note.text.trim());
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
    final accent = widget.gold ? (night ? kNightGold : const Color(0xFF8A6D1B)) : (night ? kNightEmerald : kEmerald);
    final confirmBg = widget.gold ? (night ? kNightGold : kGold) : (night ? kNightEmerald : kEmerald);
    final confirmFg = widget.gold ? kEmeraldDark : (night ? const Color(0xFF04231A) : kWhite);
    return AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      title: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.13),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(widget.icon, color: accent, size: 24),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(widget.title, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: night ? kNightText : kEmeraldDark)),
          ),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _amount,
            autofocus: true,
            inputFormatters: const [westernDigitsInputFormatter],
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textDirection: TextDirection.ltr,
            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
            onSubmitted: (_) => _confirm(),
            decoration: InputDecoration(labelText: S.amount, suffixText: 'DH'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _note,
            onSubmitted: (_) => _confirm(),
            decoration: InputDecoration(labelText: S.note, isDense: true),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                _error!,
                style: TextStyle(color: night ? kNightError : kBad, fontWeight: FontWeight.w700, fontSize: 12),
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: Text(S.cancel),
        ),
        FilledButton(
          onPressed: _busy ? null : _confirm,
          style: FilledButton.styleFrom(
            backgroundColor: confirmBg,
            foregroundColor: confirmFg,
            minimumSize: const Size(110, 48),
          ),
          child: _busy
              ? SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    color: confirmFg,
                  ),
                )
              : Text(widget.confirmLabel, style: const TextStyle(fontWeight: FontWeight.w800)),
        ),
      ],
    );
  }
}

// ============================================================================
//  مكونات الهوية البصرية الموحّدة (الزمردي + الذهبي + العاجي)
// ============================================================================

/// ترويسة موحّدة لكل شاشات التطبيق — خلفية زمردية داكنة، شعار القسم الذهبي،
/// أزرار الإعدادات/الرجوع/التقويم، وشريط اختيار التاريخ أو التبويبات المدمج
class UnifiedPageHeader extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData? icon;
  final VoidCallback? onSettings;
  final VoidCallback? onLeading;
  final IconData? leadingIcon;
  final String? leadingTooltip;
  final DateTime? date;
  final ValueChanged<DateTime>? onDateChanged;
  final Widget? bottomChild;

  const UnifiedPageHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.onSettings,
    this.onLeading,
    this.leadingIcon,
    this.leadingTooltip,
    this.date,
    this.onDateChanged,
    this.bottomChild,
  });

  Future<void> _pickDate(BuildContext context, DateTime current) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final initial = current.isAfter(today) ? today : current;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(today.year + 2, 12, 31),
    );
    if (picked != null && onDateChanged != null) {
      onDateChanged!(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final topPad = MediaQuery.of(context).padding.top;
    final isAr = AppLanguage.instance.value == AppLang.ar;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.fromLTRB(14, topPad + 10, 14, (date != null || bottomChild != null) ? 16 : 18),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF075640), kEmeraldDark],
        ),
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(26)),
        border: Border(
          bottom: BorderSide(color: kGold.withValues(alpha: 0.45), width: 1.2),
        ),
        boxShadow: const [
          BoxShadow(color: Color(0x29022A21), blurRadius: 18, offset: Offset(0, 8)),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              // الزر الأيمن في RTL (رجوع أو لوحة القيادة أو التقويم)
              if (onLeading != null)
                IconButton(
                  tooltip: leadingTooltip ?? S.dashboardTitle,
                  onPressed: onLeading,
                  icon: Icon(
                    leadingIcon ?? Icons.grid_view_rounded,
                    color: kIvory,
                    size: 23,
                  ),
                )
              else if (date != null && onDateChanged != null)
                IconButton(
                  tooltip: S.dateField,
                  onPressed: () => _pickDate(context, date!),
                  icon: const Icon(Icons.calendar_month_rounded, color: kIvory, size: 23),
                )
              else
                const SizedBox(width: 44),

              // العنوان والأيقونة الذهبية في المنتصف
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (icon != null) ...[
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              kGold.withValues(alpha: 0.26),
                              kGold.withValues(alpha: 0.10),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(13),
                          border: Border.all(color: kGold.withValues(alpha: 0.45)),
                        ),
                        child: Icon(icon, color: kGoldLight, size: 24),
                      ),
                      const SizedBox(width: 10),
                    ],
                    Flexible(
                      child: Column(
                        crossAxisAlignment: icon != null ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: kWhite,
                              fontWeight: FontWeight.w800,
                              fontSize: 20,
                              height: 1.15,
                            ),
                          ),
                          if (subtitle != null && subtitle!.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              subtitle!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: kIvory.withValues(alpha: 0.80),
                                fontSize: 11,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // الزر الأيسر في RTL (الإعدادات أو التقويم)
              if (onSettings != null)
                IconButton(
                  tooltip: S.settingsTitle,
                  onPressed: onSettings,
                  icon: const Icon(Icons.settings_rounded, color: kIvory, size: 23),
                )
              else
                const SizedBox(width: 44),
            ],
          ),

          if (date != null && onDateChanged != null) ...[
            const SizedBox(height: 12),
            _buildEmbeddedDateBar(context, date!, isAr),
          ],

          if (bottomChild != null) ...[
            const SizedBox(height: 12),
            bottomChild!,
          ],
        ],
      ),
    );
  }

  Widget _buildEmbeddedDateBar(BuildContext context, DateTime current, bool isAr) {
    final day = DateTime(current.year, current.month, current.day);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final isToday = day.year == today.year && day.month == today.month && day.day == today.day;
    final prevIcon = isAr ? Icons.chevron_right_rounded : Icons.chevron_left_rounded;
    final nextIcon = isAr ? Icons.chevron_left_rounded : Icons.chevron_right_rounded;

    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF022B21).withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: kIvory.withValues(alpha: 0.16)),
      ),
      child: Row(
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            icon: Icon(prevIcon, color: kIvory, size: 22),
            onPressed: () => onDateChanged!(day.subtract(const Duration(days: 1))),
          ),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => _pickDate(context, day),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Flexible(
                    child: Text(
                      formatDateLong(day),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: kIvory,
                        fontWeight: FontWeight.w700,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  if (!isToday) ...[
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () => onDateChanged!(today),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: kGold.withValues(alpha: 0.22),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          S.today,
                          style: const TextStyle(
                            color: kGoldLight,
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
              color: isToday ? kIvory.withValues(alpha: 0.30) : kIvory,
              size: 22,
            ),
            onPressed: isToday ? null : () => onDateChanged!(day.add(const Duration(days: 1))),
          ),
        ],
      ),
    );
  }
}

/// بطاقة الرصيد البارزة (Hero Card) — زمردية بإطار ذهبي وأرقام ذهبية كبيرة واضحة
class HeroBalanceCard extends StatelessWidget {
  final String label;
  final double amount;
  final IconData icon;
  final String? subtitle;
  final VoidCallback? onTap;

  const HeroBalanceCard({
    super.key,
    required this.label,
    required this.amount,
    required this.icon,
    this.subtitle,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 18),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topRight,
            end: Alignment.bottomLeft,
            colors: [Color(0xFF085A43), Color(0xFF04392B)],
          ),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: kGold.withValues(alpha: 0.55), width: 1.3),
          boxShadow: const [
            BoxShadow(color: Color(0x38033629), blurRadius: 22, offset: Offset(0, 10)),
          ],
        ),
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
                            color: kIvory,
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (onTap != null) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.edit_rounded, size: 15, color: kGoldLight.withValues(alpha: 0.9)),
                      ],
                    ],
                  ),
                  const SizedBox(height: 8),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      fmtMoney(amount),
                      textDirection: TextDirection.ltr,
                      style: const TextStyle(
                        color: kGoldLight,
                        fontSize: 30,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.3,
                      ),
                    ),
                  ),
                  if (subtitle != null && subtitle!.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      subtitle!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: kIvory.withValues(alpha: 0.78),
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 14),
            Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: kGold.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: kGold.withValues(alpha: 0.35)),
              ),
              child: Icon(icon, size: 36, color: kGoldLight),
            ),
          ],
        ),
      ),
    );
  }
}

/// بطاقة مؤشر موحّدة للشبكة (2 أعمدة) — عاجية/بيضاء ناعمة أو زمردية مميزة (للربح الصافي)
class UnifiedMetricCard extends StatelessWidget {
  final String title;
  final double amount;
  final IconData icon;
  final Color? iconColor;
  final bool highlighted;
  final String? badge;
  final VoidCallback? onTap;

  const UnifiedMetricCard({
    super.key,
    required this.title,
    required this.amount,
    required this.icon,
    this.iconColor,
    this.highlighted = false,
    this.badge,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    if (highlighted) {
      return GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 14),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
              colors: [Color(0xFF095C44), kEmeraldDark],
            ),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: kGold.withValues(alpha: 0.55), width: 1.2),
            boxShadow: const [
              BoxShadow(color: Color(0x28033629), blurRadius: 14, offset: Offset(0, 6)),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: kIvory,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(icon, color: kGoldLight, size: 24),
                ],
              ),
              const SizedBox(height: 10),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  fmtMoney(amount),
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                    color: amount < 0 ? const Color(0xFFFF9E88) : kWhite,
                    fontSize: 18.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    final tint = iconColor ?? (night ? kNightGold : const Color(0xFFC29024));
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 14),
        decoration: BoxDecoration(
          color: night ? kNightSurface : const Color(0xFFFCFBF7),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: night ? kNightBorder : const Color(0x18033629),
          ),
          boxShadow: night
              ? const [BoxShadow(color: Color(0x33000000), blurRadius: 14, offset: Offset(0, 6))]
              : const [BoxShadow(color: Color(0x12033629), blurRadius: 14, offset: Offset(0, 6))],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: night ? kNightText : kEmeraldDark,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: tint.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(icon, color: tint, size: 19),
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
                        color: night ? kNightText : kEmeraldDark,
                        fontSize: 18,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                  ),
                ),
                if (onTap != null)
                  Icon(
                    Icons.chevron_left_rounded,
                    size: 18,
                    color: night ? kNightMuted : kMuted.withValues(alpha: 0.65),
                  ),
              ],
            ),
            if (badge != null && badge!.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                badge!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  color: night ? kNightMuted : kMuted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// نافذة تأكيد النجاح الموحّدة — مطابقة للهوية البصرية الزمردية الذهبية
Future<void> showHesabatiSuccessDialog(
  BuildContext context, {
  String? title,
  String? subtitle,
}) async {
  await showDialog<void>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 26, vertical: 24),
      child: Container(
        padding: const EdgeInsets.fromLTRB(24, 28, 24, 22),
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF085741), kEmeraldDeep],
          ),
          borderRadius: BorderRadius.circular(28),
          border: Border.all(color: kGold.withValues(alpha: 0.55), width: 1.4),
          boxShadow: const [
            BoxShadow(color: Color(0x66000000), blurRadius: 32, offset: Offset(0, 14)),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // دائرة علامة الصح المضيئة
            Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  width: 92,
                  height: 92,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: const Color(0xFF28B463).withValues(alpha: 0.22),
                    border: Border.all(color: kGoldLight, width: 2.2),
                  ),
                ),
                Container(
                  width: 72,
                  height: 72,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [Color(0xFF39C975), Color(0xFF1E934E)],
                    ),
                  ),
                  child: const Icon(Icons.check_rounded, color: kWhite, size: 44),
                ),
              ],
            ),
            const SizedBox(height: 18),
            Text(
              title ?? S.successModalTitle,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: kGoldLight,
                fontSize: 21,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle ?? S.successModalSubtitle,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: kIvory.withValues(alpha: 0.90),
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 22),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: FilledButton(
                onPressed: () => Navigator.of(ctx).pop(),
                style: FilledButton.styleFrom(
                  backgroundColor: kGoldLight,
                  foregroundColor: kEmeraldDark,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900),
                ),
                child: Text(S.okAgreeBtn),
              ),
            ),
            const SizedBox(height: 18),
            Divider(color: kGold.withValues(alpha: 0.30), height: 1),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const AppLogo(size: 26, withGlow: false),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'Hesabati',
                      style: TextStyle(
                        color: kIvory,
                        fontWeight: FontWeight.w900,
                        fontSize: 14,
                        height: 1.1,
                      ),
                    ),
                    Text(
                      S.brandEasySubtitle,
                      style: TextStyle(
                        color: kIvory.withValues(alpha: 0.72),
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

/// نافذة تعديل قيمة رقمية مفردة (مثل مجموع كاش اليوم أو أجرة العامل)
Future<double?> showSingleValueDialog(
  BuildContext context, {
  required String title,
  required IconData icon,
  required double initialValue,
  bool allowZero = true,
}) async {
  final ctrl = TextEditingController(
    text: initialValue == 0
        ? ''
        : (initialValue == initialValue.truncateToDouble()
            ? initialValue.toStringAsFixed(0)
            : initialValue.toStringAsFixed(2)),
  );
  String? error;
  return showDialog<double>(
    context: context,
    builder: (ctx) {
      final night = nightOf(ctx);
      return StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          title: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: kGold.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: night ? kNightGold : const Color(0xFF8A6D1B), size: 22),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: night ? kNightText : kEmeraldDark,
                  ),
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                inputFormatters: const [westernDigitsInputFormatter],
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 19),
                decoration: InputDecoration(
                  labelText: S.amount,
                  hintText: '0.00',
                  suffixText: 'DH',
                ),
              ),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(
                  error!,
                  style: TextStyle(
                    color: night ? kNightError : kBad,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(S.cancel),
            ),
            FilledButton(
              onPressed: () {
                final text = ctrl.text.trim();
                final parsed = text.isEmpty && allowZero ? 0.0 : parseAmount(text);
                if (parsed == null || parsed < 0 || (!allowZero && parsed <= 0)) {
                  setDialogState(() {
                    error = AppLanguage.instance.value == AppLang.ar
                        ? 'يرجى إدخال مبلغ صالح'
                        : 'Veuillez saisir un montant valide';
                  });
                  return;
                }
                Navigator.of(ctx).pop(parsed);
              },
              style: FilledButton.styleFrom(
                backgroundColor: kEmerald,
                foregroundColor: kWhite,
                minimumSize: const Size(110, 46),
              ),
              child: Text(S.save, style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      );
    },
  );
}

/// نافذة تعديل عملية موجودة (مبلغ + ملاحظة) أو حذفها
Future<void> showEditEntryDialog(
  BuildContext context, {
  required String title,
  required LedgerEntry entry,
  required Future<void> Function(double amount, String? note) onUpdate,
  Future<void> Function()? onDelete,
}) async {
  final amountCtrl = TextEditingController(
    text: entry.amount == entry.amount.truncateToDouble()
        ? entry.amount.toStringAsFixed(0)
        : entry.amount.toStringAsFixed(2),
  );
  final noteCtrl = TextEditingController(text: entry.note ?? '');
  String? error;
  bool busy = false;

  await showDialog<void>(
    context: context,
    builder: (ctx) {
      final night = nightOf(ctx);
      return StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          title: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: kEmerald.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(Icons.edit_note_rounded, color: night ? kNightEmerald : kEmerald),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: night ? kNightText : kEmeraldDark,
                  ),
                ),
              ),
              if (onDelete != null)
                IconButton(
                  tooltip: S.delete,
                  icon: Icon(Icons.delete_outline_rounded, color: night ? kNightError : kBad),
                  onPressed: busy
                      ? null
                      : () async {
                          final ok = await showDialog<bool>(
                            context: ctx,
                            builder: (dCtx) => AlertDialog(
                              title: Text(S.delete),
                              content: Text(S.deleteConfirm),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.of(dCtx).pop(false),
                                  child: Text(S.cancel),
                                ),
                                FilledButton(
                                  style: FilledButton.styleFrom(backgroundColor: kBad),
                                  onPressed: () => Navigator.of(dCtx).pop(true),
                                  child: Text(S.delete),
                                ),
                              ],
                            ),
                          );
                          if (ok == true) {
                            setDialogState(() => busy = true);
                            try {
                              await onDelete();
                              if (ctx.mounted) Navigator.of(ctx).pop();
                            } catch (e) {
                              setDialogState(() {
                                error = e.toString();
                                busy = false;
                              });
                            }
                          }
                        },
                ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: amountCtrl,
                autofocus: true,
                inputFormatters: const [westernDigitsInputFormatter],
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 18),
                decoration: InputDecoration(labelText: S.amount, suffixText: 'DH'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: noteCtrl,
                decoration: InputDecoration(labelText: S.note, isDense: true),
              ),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(
                  error!,
                  style: TextStyle(color: night ? kNightError : kBad, fontSize: 12, fontWeight: FontWeight.w700),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: busy ? null : () => Navigator.of(ctx).pop(),
              child: Text(S.cancel),
            ),
            FilledButton(
              onPressed: busy
                  ? null
                  : () async {
                      final val = parseAmount(amountCtrl.text);
                      if (val == null || val <= 0) {
                        setDialogState(() {
                          error = AppLanguage.instance.value == AppLang.ar
                              ? 'المبلغ يجب أن يكون أكبر من الصفر'
                              : 'Le montant doit être supérieur à zéro';
                        });
                        return;
                      }
                      setDialogState(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        await onUpdate(
                          val,
                          noteCtrl.text.trim().isEmpty ? null : noteCtrl.text.trim(),
                        );
                        if (ctx.mounted) Navigator.of(ctx).pop();
                      } catch (e) {
                        setDialogState(() {
                          error = e.toString();
                          busy = false;
                        });
                      }
                    },
              style: FilledButton.styleFrom(
                backgroundColor: kEmerald,
                foregroundColor: kWhite,
                minimumSize: const Size(110, 46),
              ),
              child: busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: kWhite),
                    )
                  : Text(S.save, style: const TextStyle(fontWeight: FontWeight.w800)),
            ),
          ],
        ),
      );
    },
  );
}

/// نافذة سفلية لإدارة فئة عمليات (إضافة عملية جديدة + عرض وتعديل وحذف العمليات المسجلة)
Future<void> showCategoryEntriesSheet(
  BuildContext context, {
  required String title,
  required IconData icon,
  required Color accent,
  required Future<List<LedgerEntry>> Function() loadEntries,
  required Future<void> Function(double amount, String? note) onAdd,
  required Future<void> Function(LedgerEntry entry, double amount, String? note) onUpdate,
  required Future<void> Function(LedgerEntry entry) onDelete,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      return _CategoryEntriesSheetBody(
        title: title,
        icon: icon,
        accent: accent,
        loadEntries: loadEntries,
        onAdd: onAdd,
        onUpdate: onUpdate,
        onDelete: onDelete,
      );
    },
  );
}

class _CategoryEntriesSheetBody extends StatefulWidget {
  final String title;
  final IconData icon;
  final Color accent;
  final Future<List<LedgerEntry>> Function() loadEntries;
  final Future<void> Function(double amount, String? note) onAdd;
  final Future<void> Function(LedgerEntry entry, double amount, String? note) onUpdate;
  final Future<void> Function(LedgerEntry entry) onDelete;

  const _CategoryEntriesSheetBody({
    required this.title,
    required this.icon,
    required this.accent,
    required this.loadEntries,
    required this.onAdd,
    required this.onUpdate,
    required this.onDelete,
  });

  @override
  State<_CategoryEntriesSheetBody> createState() => _CategoryEntriesSheetBodyState();
}

class _CategoryEntriesSheetBodyState extends State<_CategoryEntriesSheetBody> {
  List<LedgerEntry> _items = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final list = await widget.loadEntries();
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;
    final total = _items.fold<double>(0, (sum, e) => sum + e.amount);

    return Padding(
      padding: EdgeInsets.only(bottom: bottomInset),
      child: Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(context).size.height * 0.82,
        ),
        decoration: BoxDecoration(
          color: night ? kNightBg : kIvory,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(26)),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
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
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: widget.accent.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(widget.icon, color: widget.accent, size: 22),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            widget.title,
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 16,
                              color: night ? kNightText : kEmeraldDark,
                            ),
                          ),
                          Text(
                            fmtMoney(total),
                            textDirection: TextDirection.ltr,
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                              color: widget.accent,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(Icons.close_rounded, color: night ? kNightMuted : kMuted),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                PremiumCard(
                  padding: const EdgeInsets.all(12),
                  child: EntryAdder(
                    label: S.amountShort,
                    addLabel: S.add,
                    icon: Icons.add_rounded,
                    onAdd: (a, n) async {
                      await widget.onAdd(a, n);
                      await _refresh();
                    },
                  ),
                ),
                const SizedBox(height: 12),
                Flexible(
                  child: _loading
                      ? const Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: CircularProgressIndicator(color: kEmerald)),
                        )
                      : _items.isEmpty
                          ? EmptyState(icon: widget.icon, message: S.emptyList)
                          : ListView.separated(
                              shrinkWrap: true,
                              itemCount: _items.length,
                              separatorBuilder: (_, _) => const SizedBox(height: 8),
                              itemBuilder: (ctx, i) {
                                final e = _items[i];
                                final isBank = e.source == 'bank';
                                return PremiumCard(
                                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                                  child: Row(
                                    children: [
                                      Icon(widget.icon, size: 19, color: widget.accent),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              (e.note == null || e.note!.isEmpty) ? widget.title : e.note!,
                                              style: TextStyle(
                                                fontWeight: FontWeight.w700,
                                                fontSize: 13,
                                                color: night ? kNightText : kEmeraldDark,
                                              ),
                                            ),
                                            if (e.source != null)
                                              Text(
                                                isBank ? S.fromBankBadge : S.fromHomeBoxBadge,
                                                style: TextStyle(
                                                  fontSize: 10.5,
                                                  color: isBank ? kGold : (night ? kNightMuted : kMuted),
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                      Text(
                                        fmtMoney(e.amount),
                                        textDirection: TextDirection.ltr,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 14,
                                          color: night ? kNightText : kEmeraldDark,
                                        ),
                                      ),
                                      if (e.id != null) ...[
                                        const SizedBox(width: 4),
                                        IconButton(
                                          visualDensity: VisualDensity.compact,
                                          tooltip: S.edit,
                                          icon: Icon(
                                            Icons.edit_rounded,
                                            size: 18,
                                            color: night ? kNightEmerald : kEmerald,
                                          ),
                                          onPressed: () async {
                                            await showEditEntryDialog(
                                              context,
                                              title: S.editOperation,
                                              entry: e,
                                              onUpdate: (newAmt, newNote) async {
                                                await widget.onUpdate(e, newAmt, newNote);
                                              },
                                              onDelete: () async {
                                                await widget.onDelete(e);
                                              },
                                            );
                                            await _refresh();
                                          },
                                        ),
                                      ],
                                    ],
                                  ),
                                );
                              },
                            ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

