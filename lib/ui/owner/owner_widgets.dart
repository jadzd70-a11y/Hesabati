import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../data/plates_repository.dart';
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
  final IconData? icon;
  const OwnerChip({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
    this.icon,
  });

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
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(icon, size: 13, color: active ? kGoldLight : appMuted(c)),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w800,
                color: active ? kGoldLight : appText(c),
              ),
            ),
          ],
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

/// لوحة ترقيم مغربية مرسومة (لا صورة): شكل مختلف للسيارة والدراجة.
///
/// * سيارة: شريط أفقي — أرقام كبيرة + حروف + شريط أحمر للعمالة مع نجمة.
/// * دراجة: لوحة أقرب للمربع — الأرقام في الأعلى والحروف أسفل مع نفس الشريط.
///
/// المعاينة تتغيّر تلقائياً حسب [vehicle]، وتقبل الأجزاء الصريحة
/// (أرقام/حروف/عمالة) أو تستخرجها من نص اللوحة.
class MoroccanPlateBadge extends StatelessWidget {
  final String plate;
  final PlateVehicle vehicle;
  final String? digits;
  final String? letters;
  final String? prefecture;
  final bool compact;

  const MoroccanPlateBadge({
    super.key,
    required this.plate,
    this.vehicle = PlateVehicle.car,
    this.digits,
    this.letters,
    this.prefecture,
    this.compact = false,
  });

  /// يفصل نص اللوحة إلى (أرقام، حروف، عمالة).
  static (String digits, String letters, String suffix) split(String raw) {
    final runs = RegExp(r'\d+').allMatches(raw).map((m) => m.group(0)!).toList();
    final lettersMatch = RegExp(r'[A-Za-z\u0600-\u06FF]+').allMatches(raw)
        .map((m) => m.group(0)!.trim())
        .where((t) => t.isNotEmpty)
        .toList();
    final letters = lettersMatch.isEmpty ? '' : lettersMatch.join(' ');
    if (runs.isEmpty) return (raw.trim(), letters, '');
    return (runs.first, letters, runs.length > 1 ? runs.last : '');
  }

  @override
  Widget build(BuildContext context) {
    final (d0, l0, p0) = split(plate);
    final d = (digits ?? '').trim().isEmpty ? d0 : digits!.trim();
    final l = (letters ?? '').trim().isEmpty ? l0 : letters!.trim();
    final pfx = (prefecture ?? '').trim().isEmpty ? p0 : prefecture!.trim();
    return vehicle == PlateVehicle.motorcycle
        ? _moto(context, d, l, pfx)
        : _car(context, d, l, pfx);
  }

  Color get _red => const Color(0xFFC1272D);

  Widget _shell(BuildContext context, {required double w, required double h, required Widget child}) {
    return Container(
      height: h,
      width: w,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: nightOf(context) ? const Color(0xFF18231E) : const Color(0xFFF7F8F9),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: kEmerald.withValues(alpha: 0.55), width: 1.2),
      ),
      child: child,
    );
  }

  /// الشريط الأحمر: العمالة رأسياً + نجمة.
  Widget _redBand({required double width, required String pfx}) {
    return Container(
      width: width,
      color: _red,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          const Icon(Icons.star_rounded, size: 8, color: kWhite),
          if (pfx.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  pfx,
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                    height: 1.05,
                    color: kWhite,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// لوحة سيارة: شريط أفقي.
  Widget _car(BuildContext context, String d, String l, String pfx) {
    final h = compact ? 38.0 : 46.0;
    final w = compact ? 92.0 : 108.0;
    return _shell(
      context,
      w: w,
      h: h,
      child: Row(
        textDirection: TextDirection.ltr,
        children: <Widget>[
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    d,
                    maxLines: 1,
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                      fontSize: (d.length > 5 ? 13 : 15) * (compact ? 0.92 : 1),
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                      color: appText(context),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (l.isNotEmpty) ...<Widget>[
            Container(width: 1, height: h - 16, color: appBorder(context)),
            SizedBox(
              width: compact ? 26 : 32,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      l,
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: compact ? 9.5 : 11,
                        fontWeight: FontWeight.w900,
                        color: appText(context),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
          Container(width: 1, height: h - 16, color: appBorder(context)),
          _redBand(width: compact ? 18 : 22, pfx: pfx),
        ],
      ),
    );
  }

  /// لوحة دراجة نارية: أقرب للمربع، الأرقام أعلى والحروف أسفل.
  Widget _moto(BuildContext context, String d, String l, String pfx) {
    final h = compact ? 48.0 : 58.0;
    final w = compact ? 74.0 : 86.0;
    return _shell(
      context,
      w: w,
      h: h,
      child: Row(
        textDirection: TextDirection.ltr,
        children: <Widget>[
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      d,
                      maxLines: 1,
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        fontSize: (d.length > 5 ? 12 : compact ? 14 : 16),
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.5,
                        color: appText(context),
                      ),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Container(height: 1, width: double.infinity, color: appBorder(context)),
                  const SizedBox(height: 2),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      l.isEmpty ? '—' : l,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: compact ? 8 : 9,
                        fontWeight: FontWeight.w800,
                        color: appMuted(context),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          _redBand(width: compact ? 16 : 19, pfx: pfx),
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
