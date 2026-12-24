import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../design/adaptive.dart';
import '../design/tokens.dart';

/// يعزل مقطعاً لاتينياً (أرقام/عملة) داخل نص عربي كي لا ينقلب ترتيبه بصرياً.
///
/// في واجهة RTL يظهر «1 700.00 DH» مقلوباً («DH 700.00 1»)؛ تغليف المقطع
/// بعازل LRI/PDI يثبّته كما هو داخل الجملة العربية.
String ownerLtr(String value) => '\u2066$value\u2069';

/// عناصر مشتركة بين صفحتي المالك — نفس الهوية البصرية (زمردي/ذهبي/عاجي).
Widget ownerLabel(BuildContext c, String text) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(text,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: appMuted(c))),
    );

/// حقل تاريخ بسيط بلا حوارات Material الافتراضية.
class OwnerDateField extends StatelessWidget {
  final DateTime date;
  final ValueChanged<DateTime> onChanged;
  const OwnerDateField({super.key, required this.date, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () async {
        final now = DateTime.now();
        final picked = await showDatePicker(
          context: context,
          initialDate: date,
          firstDate: DateTime(2020),
          lastDate: DateTime(now.year + 2, 12, 31),
        );
        if (picked != null) onChanged(picked);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        decoration: BoxDecoration(
          color: appSurface(context),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: appBorder(context)),
        ),
        child: Row(
          children: [
            Icon(Icons.calendar_month_rounded, size: 18, color: appGold(context)),
            const SizedBox(width: 8),
            Text(isoDate(date),
                style: TextStyle(
                    fontSize: 12.5, fontWeight: FontWeight.w800, color: appText(context))),
            const Spacer(),
            Icon(Icons.expand_more_rounded, size: 18, color: appMuted(context)),
          ],
        ),
      ),
    );
  }
}

/// غلاف موحّد للنوافذ السفلية.
class OwnerSheet extends StatelessWidget {
  final String title;
  final Widget child;
  final Widget? trailing;
  final VoidCallback? onClose;
  const OwnerSheet({
    super.key,
    required this.title,
    required this.child,
    this.trailing,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final c = context;
    final bottom = MediaQuery.of(c).viewInsets.bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.92),
        decoration: BoxDecoration(
          color: appSurface(c),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: appGoldHairline(c), width: 1.2)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: appBorder(c),
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(title,
                          style: TextStyle(
                              fontSize: 14.5, fontWeight: FontWeight.w900, color: appText(c))),
                    ),
                    if (trailing != null) trailing!,
                    IconButton(
                      onPressed: onClose ?? () => Navigator.of(context).pop(),
                      icon: Icon(Icons.close_rounded, size: 20, color: appMuted(c)),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  child: child,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// حوار تأكيد موحّد (يُستعمل للحذف).
Future<bool> ownerConfirm(BuildContext context, String message) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      content: Text(message, style: const TextStyle(fontSize: 13, height: 1.6)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: kBad),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('حذف'),
        ),
      ],
    ),
  );
  return result == true;
}

/// مربّع إحصاء صغير.
class OwnerStatCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final Color color;
  const OwnerStatCard({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final c = context;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: appBorder(c)),
        boxShadow: appShadowList(c),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 10.5, fontWeight: FontWeight.w700, color: appMuted(c)),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w900, color: appText(c)),
          ),
        ],
      ),
    );
  }
}

/// شريحة فلترة.
class OwnerChip extends StatelessWidget {
  final String label;
  final bool active;
  final VoidCallback onTap;
  const OwnerChip({super.key, required this.label, required this.active, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = context;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active ? appEmerald(c) : appSurface(c),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? appGold(c) : appBorder(c)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            color: active ? kGoldLight : appText(c),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════ عناصر التصميم المعتمد (R55) ═══════════════════════
// إعادة بناء مطابقة للمرجع البصري: ترويسة خضراء داكنة، شريط إحصاءات واحد
// مقسوم، زر إضافة عريض، شريحة لوحة مغربية، شريط ملخّص سفلي.

/// ترويسة صفحتي المالك: قائمة يسار، أيقونة ذهبية + عنوان أبيض، فعل يمين.
class OwnerPageHeader extends StatelessWidget {
  final String title;
  final IconData icon;
  final VoidCallback? onMenu;
  final Widget? action;
  final String menuTooltip;

  const OwnerPageHeader({
    super.key,
    required this.title,
    required this.icon,
    this.onMenu,
    this.action,
    this.menuTooltip = 'القائمة',
  });

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    return Container(
      padding: EdgeInsets.fromLTRB(4, top + 4, 4, 12),
      decoration: BoxDecoration(
        gradient: HC.header,
        borderRadius: const BorderRadius.vertical(bottom: Radius.circular(HC.rHeader)),
        border: Border(bottom: BorderSide(color: appGoldHairline(context), width: 1)),
        boxShadow: const <BoxShadow>[
          BoxShadow(color: Color(0x29022A21), blurRadius: 18, offset: Offset(0, 8)),
        ],
      ),
      child: Row(
        children: <Widget>[
          IconButton(
            onPressed: onMenu,
            tooltip: menuTooltip,
            icon: const Icon(Icons.menu_rounded, color: kGoldLight, size: 24),
          ),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(icon, color: kGoldLight, size: 27),
                const SizedBox(width: 10),
                Flexible(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: kWhite,
                      fontSize: 17,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.2,
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: 48, child: action ?? const SizedBox.shrink()),
        ],
      ),
    );
  }
}

/// عنصر واحد في شريط الإحصاءات.
class OwnerStatItem {
  final IconData icon;
  final String value;
  final String label;
  final Color color;
  const OwnerStatItem({
    required this.icon,
    required this.value,
    required this.label,
    required this.color,
  });
}

/// شريط إحصاءات واحد مقسوم بخطوط رأسية (كما في المرجع البصري).
class OwnerStatsStrip extends StatelessWidget {
  final List<OwnerStatItem> items;
  const OwnerStatsStrip({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    final c = context;
    return Container(
      decoration: BoxDecoration(
        color: appSurface(c),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: appBorder(c)),
        boxShadow: appShadowList(c),
      ),
      child: IntrinsicHeight(
        child: Row(
          children: <Widget>[
            for (var i = 0; i < items.length; i++) ...<Widget>[
              if (i > 0) VerticalDivider(width: 1, thickness: 1, color: appBorder(c)),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 3),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(items[i].icon, size: 19, color: items[i].color),
                      const SizedBox(height: 5),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          items[i].value,
                          maxLines: 1,
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w900,
                            color: appText(c),
                          ),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        items[i].label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w700,
                          color: appMuted(c),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// زر الإضافة العريض (أخضر داكن، دائرة بيضاء وعلامة +).
class OwnerPrimaryAction extends StatelessWidget {
  final String label;
  final IconData icon;
  final VoidCallback? onTap;
  const OwnerPrimaryAction({
    super.key,
    required this.label,
    this.icon = Icons.add_rounded,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: kEmerald,
      borderRadius: BorderRadius.circular(16),
      elevation: 0,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 13),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Container(
                width: 26,
                height: 26,
                decoration: const BoxDecoration(color: kWhite, shape: BoxShape.circle),
                child: Icon(icon, size: 18, color: kEmerald),
              ),
              const SizedBox(width: 10),
              Text(
                label,
                style: const TextStyle(
                  color: kWhite,
                  fontSize: 14,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// شريط الملخّص السفلي (إجمالي العمليات / إجمالي السلع).
class OwnerSummaryBar extends StatelessWidget {
  final String text;
  final IconData icon;
  const OwnerSummaryBar({super.key, required this.text, this.icon = Icons.info_rounded});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: appGood(context).withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: appGood(context).withValues(alpha: 0.30)),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 16, color: appGood(context)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w900,
                color: appGood(context),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// لوحة ترقيم مغربية مرسومة (شريط أحمر + أرقام + الحرف) — لا صورة.
class MoroccanPlateBadge extends StatelessWidget {
  final String plate;
  const MoroccanPlateBadge({super.key, required this.plate});

  /// يفصل رقم اللوحة إلى: الرقم الأساسي + (رمز الجهة أو الحرف).
  /// مثال مغربي: «12345 | 6» ⇒ (12345, 6) · «98765-1» ⇒ (98765, 1).
  static (String digits, String suffix) split(String raw) {
    final runs = RegExp(r'\d+').allMatches(raw).map((m) => m.group(0)!).toList();
    if (runs.isEmpty) return (raw.trim(), '');
    final digits = runs.first;
    if (runs.length > 1) return (digits, runs[1]);
    final letterMatch = RegExp(r'[A-Za-z\u0600-\u06FF]+').firstMatch(raw);
    final letter = letterMatch == null ? '' : letterMatch.group(0)!;
    return (digits, letter.length > 2 ? letter.substring(0, 2) : letter);
  }

  @override
  Widget build(BuildContext context) {
    final (digits, letter) = split(plate);
    return Container(
      height: 46,
      width: 98,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: nightOf(context) ? const Color(0xFF18231E) : const Color(0xFFF4F6F7),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: kEmerald.withValues(alpha: 0.55), width: 1.2),
      ),
      child: Row(
        // اتجاه ثابت: أرقام في البيضاء، الرمز داخل الشريط الأحمر يميناً.
        textDirection: TextDirection.ltr,
        children: <Widget>[
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Text(
                  digits,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                    fontSize: digits.length > 5 ? 13 : 15,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.4,
                    color: appText(context),
                  ),
                ),
              ),
            ),
          ),
          Container(width: 1, height: 26, color: appBorder(context)),
          Container(
            width: 24,
            color: const Color(0xFFC1272D),
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const Icon(Icons.star_rounded, size: 8, color: kWhite),
                  if (letter.isNotEmpty)
                    Text(
                      letter,
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w900,
                        height: 1.1,
                        color: kWhite,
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
}

/// زر صغير ناعم (تعديل/حذف) داخل بطاقات الشبكة.
class OwnerSoftButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;
  const OwnerSoftButton({
    super.key,
    required this.label,
    required this.icon,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 13, color: color),
              const SizedBox(width: 3),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 10.5, fontWeight: FontWeight.w900, color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// مربّع فلترة بتاريخ (من/إلى) كما في المرجع.
class OwnerDateRangeBox extends StatelessWidget {
  final String label;
  final String value;
  final VoidCallback onTap;
  const OwnerDateRangeBox({
    super.key,
    required this.label,
    required this.value,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final c = context;
    return Material(
      color: appSurface(c),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: appBorder(c)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: appMuted(c))),
              const SizedBox(height: 3),
              Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                          fontSize: 11.5, fontWeight: FontWeight.w900, color: appText(c)),
                    ),
                  ),
                  Icon(Icons.calendar_month_rounded, size: 15, color: appGold(c)),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
