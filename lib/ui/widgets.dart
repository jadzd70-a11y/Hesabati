import 'package:flutter/material.dart';

import '../core/formatters.dart';
import '../core/i18n.dart';
import '../core/theme.dart';

/// — أدوات الثيم الداكن: قراءة السطوع من السياق —
bool nightOf(BuildContext context) => Theme.of(context).brightness == Brightness.dark;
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
                  title,
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: night ? kNightText : kEmeraldDark),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitle != null && subtitle!.isNotEmpty)
                  Text(
                    subtitle!,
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

/// الشريط السفلي الثابت — ٤ أقسام دائماً (المحل، البيت، البنك، التقارير)
class HesabatiBottomBar extends StatelessWidget {
  /// -1 = لوحة القيادة (لا تبويب مضاء)
  final int activeIndex;
  final ValueChanged<int> onSelect;
  const HesabatiBottomBar({super.key, required this.activeIndex, required this.onSelect});

  static const List<(IconData, String Function())> _tabs = [
    (Icons.storefront_rounded, _navShop),
    (Icons.home_rounded, _navHome),
    (Icons.account_balance_rounded, _navBank),
    (Icons.pie_chart_rounded, _navReports),
  ];

  static String _navShop() => S.navShop;
  static String _navHome() => S.navHome;
  static String _navBank() => S.navBank;
  static String _navReports() => S.navReports;

  @override
  Widget build(BuildContext context) {
    final night = nightOf(context);
    return Container(
      decoration: BoxDecoration(
        color: night ? kNightSurface : kWhite,
        border: Border(top: BorderSide(color: night ? kNightBorder : const Color(0x14033629))),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 62,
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
    final night = nightOf(context);
    final color = selected ? (night ? kNightGold : kEmerald) : (night ? kNightMuted : kMuted);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onSelect(index),
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          if (selected)
            Positioned(
              top: 0,
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: nightOf(context) ? kNightGold : kGold,
                  borderRadius: const BorderRadius.vertical(bottom: Radius.circular(4)),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 22, color: color),
                const SizedBox(height: 2),
                Text(
                  label(),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    color: color,
                  ),
                  maxLines: 1,
                ),
              ],
            ),
          ),
        ],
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
