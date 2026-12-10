import 'package:flutter/material.dart';

/// ═══════════════════════════════════════════════════════════════════════
///  Hesabati 2027 — نظام الرموز (Design Tokens)
///  المصدر الوحيد للمسافات والأنصاف والمدد والتدرّجات في كل الواجهة.
///  الألوان الأساسية تبقى في `core/theme.dart` (kEmerald / kGold / kIvory …)
///  لتفادي أي دورة استيراد، وتُستهلك عبر `ui/design/adaptive.dart`.
/// ═══════════════════════════════════════════════════════════════════════
abstract final class HC {
  // ── سلّم المسافات (كل الحشو والفواصل من هنا) ─────────────────────────
  static const double s2 = 2;
  static const double s4 = 4;
  static const double s8 = 8;
  static const double s12 = 12;
  static const double s16 = 16;
  static const double s20 = 20;
  static const double s24 = 24;
  static const double s32 = 32;

  // ── أنصاف الأقطار ────────────────────────────────────────────────────
  static const double rField = 14; // حقول الإدخال
  static const double rTile = 16; // أزرار وأقراص صغيرة
  static const double rChip = 999; // شرائح
  static const double rCard = 20; // البطاقات
  static const double rHero = 22; // البطاقات الزمردية البطلة
  static const double rSheet = 24; // الأوراق والحوارات
  static const double rHeader = 24; // الترويسة العلوية

  // ── إتاحة ───────────────────────────────────────────────────────────
  static const double tapMin = 48;

  // ── حركة ────────────────────────────────────────────────────────────
  static const Duration fast = Duration(milliseconds: 160);
  static const Duration normal = Duration(milliseconds: 220);
  static const Curve ease = Curves.easeOutCubic;

  // ── تدرّجات الهوية ──────────────────────────────────────────────────
  static const LinearGradient brand = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFF085A43), Color(0xFF04392B)],
  );

  static const LinearGradient header = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0xFF075640), Color(0xFF033629)],
  );

  static const LinearGradient gold = LinearGradient(
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
    colors: [Color(0xFFEAC96B), Color(0xFFD6A638)],
  );

  // ── الحشو القياسي ────────────────────────────────────────────────────
  static const EdgeInsets pagePadding = EdgeInsets.fromLTRB(s16, s16, s16, s24);
  static const EdgeInsets cardPadding = EdgeInsets.all(s16);
  static const EdgeInsets tilePadding = EdgeInsets.symmetric(horizontal: s12, vertical: s12);

  /// فاصل زمني ثابت للحركة — يُستخدم للتوقيت في الاختبارات
  static const Duration debounce = Duration(milliseconds: 300);
}
