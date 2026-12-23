import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/theme.dart';
import '../design/adaptive.dart';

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
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active ? appEmerald(c) : appSurface(c),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? appGold(c) : appBorder(c)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w800,
            color: active ? kGoldLight : appText(c),
          ),
        ),
      ),
    );
  }
}
