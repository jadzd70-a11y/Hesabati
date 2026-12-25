import 'dart:convert';
import 'dart:typed_data';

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
  /// نوع المركبة يحدّد الشكل (أفقي للسيارة، سطران للدراجة).
  final PlateVehicle vehicle;

  /// أجزاء اللوحة كما في التصميم المغربي: الأرقام، الحروف العربية،
  /// مقابلها بالحروف اللاتينية، ثم العمالة.
  final String digits;
  final String letters;
  final String latin;
  final String prefecture;

  /// الكاج المختار (يُرسم إطاراً حول اللوحة، ولوغو صغير إن كان «كاج بلوغو»).
  final PlateCage cage;

  /// نوع اللوحة: بلوغو ⇒ تظهر صورة اللوغو مكان خانة «MA».
  final bool plateLogo;

  /// صورة اللوغو (base64) إن وُجدت.
  final String? logoB64;
  final bool compact;

  /// نص اللوحة القديم (احتياط): يُستخرج منه الأرقام/الحروف/العمالة إن لم
  /// تُمرَّر الأجزاء صراحةً.
  final String plateNo;

  const MoroccanPlateBadge({
    super.key,
    this.vehicle = PlateVehicle.car,
    this.digits = '',
    this.letters = '',
    this.latin = '',
    this.prefecture = '',
    this.cage = PlateCage.none,
    this.plateLogo = false,
    this.logoB64,
    this.compact = false,
    this.plateNo = '',
  });

  static const Color _ink = Color(0xFF111315);
  static const Color _plate = Color(0xFFF4F4F2);

  Uint8List? get _logoBytes {
    final raw = logoB64;
    if (raw == null || raw.isEmpty) return null;
    try {
      return Uint8List.fromList(base64Decode(raw));
    } catch (_) {
      return null;
    }
  }

  List<String> get _runs =>
      RegExp(r'\d+').allMatches(plateNo).map((m) => m.group(0)!).toList();

  String get _d {
    if (digits.trim().isNotEmpty) return digits.trim();
    final runs = _runs;
    return runs.isEmpty ? '00000' : runs.first;
  }

  String get _l {
    if (letters.trim().isNotEmpty) return letters.trim();
    final match = RegExp(r'[A-Za-z\u0600-\u06FF]+').allMatches(plateNo)
        .map((m) => m.group(0)!.trim())
        .where((t) => t.isNotEmpty)
        .toList();
    return match.isEmpty ? '' : match.join(' ');
  }

  String get _la => latin.trim();

  String get _p {
    if (prefecture.trim().isNotEmpty) return prefecture.trim();
    final runs = _runs;
    if (runs.length > 1) return runs.last;
    return '00';
  }

  @override
  Widget build(BuildContext context) {
    Widget plate = vehicle == PlateVehicle.motorcycle ? _moto() : _car();
    final logo = _logoBytes;
    if (plateLogo && logo != null) {
      plate = Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          plate,
          PositionedDirectional(
            top: compact ? 3 : 4,
            start: compact ? 3 : 4,
            child: Container(
              width: compact ? 15 : 19,
              height: compact ? 15 : 19,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: kWhite,
                border: Border.all(color: _ink, width: 1),
              ),
              clipBehavior: Clip.antiAlias,
              child: Image.memory(logo, fit: BoxFit.cover, gaplessPlayback: true),
            ),
          ),
        ],
      );
    }
    if (cage == PlateCage.none) return plate;
    return _withCage(context, plate);
  }

  /// إطار الكاج + لوغو صغير في الزاوية عند «كاج بلوغو».
  Widget _withCage(BuildContext context, Widget plate) {
    final logo = _logoBytes;
    final isLogo = cage == PlateCage.logo;
    return Container(
      padding: EdgeInsets.all(compact ? 2.5 : 3.5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(compact ? 9 : 11),
        border: Border.all(
          color: isLogo ? kGold : kEmerald,
          width: compact ? 2 : 2.6,
        ),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: const Color(0xFF000000).withValues(alpha: 0.16),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          plate,
          if (isLogo)
            PositionedDirectional(
              top: compact ? -7 : -9,
              start: compact ? -6 : -8,
              child: Container(
                width: compact ? 13 : 16,
                height: compact ? 13 : 16,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: kWhite,
                  border: Border.all(color: kGold, width: 1.4),
                ),
                clipBehavior: Clip.antiAlias,
                child: logo == null
                    ? Icon(Icons.workspace_premium_rounded,
                        size: compact ? 9 : 11, color: const Color(0xFFB8860B))
                    : Image.memory(
                        logo,
                        width: compact ? 13 : 16,
                        height: compact ? 13 : 16,
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                      ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _maBox({required double width, required double height}) {
    return Container(
      width: width,
      height: height,
      decoration: const BoxDecoration(
        border: BorderDirectional(end: BorderSide(color: _ink, width: 1.6)),
      ),
      alignment: Alignment.center,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(
          'MA',
          style: TextStyle(
            fontSize: compact ? 11 : 14,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.4,
            color: _ink,
          ),
        ),
      ),
    );
  }

  Widget _cell({required Widget child}) => Center(child: child);

  /// لوحة سيارة: [MA] | أرقام | الحروف (عربي فوق لاتيني) | العمالة.
  Widget _car() {
    final h = compact ? 44.0 : 64.0;
    return Container(
      height: h,
      width: compact ? 128 : 210,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: _plate,
        borderRadius: BorderRadius.circular(compact ? 5 : 7),
        border: Border.all(color: _ink, width: compact ? 1.4 : 1.8),
      ),
      child: Row(
        textDirection: TextDirection.ltr,
        children: <Widget>[
          _maBox(width: compact ? 26 : 34, height: h),
          Expanded(
            flex: 5,
            child: _cell(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    _d,
                    textDirection: TextDirection.ltr,
                    style: TextStyle(
                      fontSize: compact ? 21 : 30,
                      fontWeight: FontWeight.w900,
                      height: 1,
                      letterSpacing: 1,
                      color: _ink,
                    ),
                  ),
                ),
              ),
            ),
          ),
          Container(width: 1.4, height: h, color: _ink),
          SizedBox(
            width: compact ? 34 : 46,
            child: Column(
              children: <Widget>[
                Expanded(
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _l.isEmpty ? '—' : _l,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: compact ? 12 : 15,
                          fontWeight: FontWeight.w900,
                          color: _ink,
                        ),
                      ),
                    ),
                  ),
                ),
                Container(height: 1.2, color: _ink),
                Expanded(
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        _la.isEmpty ? '—' : _la.toUpperCase(),
                        maxLines: 1,
                        textDirection: TextDirection.ltr,
                        style: TextStyle(
                          fontSize: compact ? 9 : 11,
                          fontWeight: FontWeight.w800,
                          color: _ink,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Container(width: 1.4, height: h, color: _ink),
          Expanded(
            flex: 3,
            child: _cell(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  _p,
                  textDirection: TextDirection.ltr,
                  style: TextStyle(
                    fontSize: compact ? 18 : 24,
                    fontWeight: FontWeight.w900,
                    height: 1,
                    color: _ink,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// لوحة دراجة نارية: MA على الجانب، ثم سطران (أرقام / حروف + عمالة).
  Widget _moto() {
    final h = compact ? 56.0 : 78.0;
    return Container(
      height: h,
      width: compact ? 108 : 160,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: _plate,
        borderRadius: BorderRadius.circular(compact ? 5 : 7),
        border: Border.all(color: _ink, width: compact ? 1.4 : 1.8),
      ),
      child: Row(
        textDirection: TextDirection.ltr,
        children: <Widget>[
          _maBox(width: compact ? 22 : 28, height: h),
          Expanded(
            child: Column(
              children: <Widget>[
                Expanded(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          _d,
                          textDirection: TextDirection.ltr,
                          style: TextStyle(
                            fontSize: compact ? 20 : 27,
                            fontWeight: FontWeight.w900,
                            height: 1,
                            letterSpacing: 0.8,
                            color: _ink,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Container(height: 1.4, color: _ink),
                Expanded(
                  child: Row(
                    textDirection: TextDirection.ltr,
                    children: <Widget>[
                      Expanded(
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _la.isEmpty ? (_l.isEmpty ? '—' : _l) : '${_l.isEmpty ? '' : '$_l '}${_la.toUpperCase()}',
                              maxLines: 1,
                              style: TextStyle(
                                fontSize: compact ? 9 : 11,
                                fontWeight: FontWeight.w900,
                                color: _ink,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Container(width: 1.2, height: double.infinity, color: _ink),
                      Expanded(
                        child: Center(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              _p,
                              textDirection: TextDirection.ltr,
                              style: TextStyle(
                                fontSize: compact ? 16 : 20,
                                fontWeight: FontWeight.w900,
                                height: 1,
                                color: _ink,
                              ),
                            ),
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
