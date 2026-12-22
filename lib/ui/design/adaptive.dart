import 'package:flutter/material.dart';

import '../../core/theme.dart';

/// ═══════════════════════════════════════════════════════════════════════
///  Hesabati 2027 — طبقة التكيّف (فاتح / داكن)
///  `nightOf` هي المفتاح الوحيد للوضع الداكن في كل التطبيق.
///  كل لون سطح/حد/نص يجب أن يمرّ من هنا بدل الألوان الصريحة.
/// ═══════════════════════════════════════════════════════════════════════

/// هل نحن في الوضع الداكن فعلاً؟ (يقرأ الثيم النشط، لا قيمة ثابتة)
bool nightOf(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark;

// ── الأسطح ──────────────────────────────────────────────────────────────
Color appBg(BuildContext c) => nightOf(c) ? kNightBg : kIvory;
Color appSurface(BuildContext c) => nightOf(c) ? kNightSurface : kWhite;
Color appSurfaceHigh(BuildContext c) =>
    nightOf(c) ? kNightSurfaceHigh : const Color(0xFFEDEAE0);
Color appSurfaceSoft(BuildContext c) =>
    nightOf(c) ? kNightSurface : const Color(0xFFFCFBF7);

// ── الحدود والفواصل ────────────────────────────────────────────────────
Color appBorder(BuildContext c) =>
    nightOf(c) ? kNightBorder : const Color(0x14033629);
Color appDivider(BuildContext c) =>
    nightOf(c) ? kNightBorder : const Color(0xFFE7E1D2);
Color appGoldHairline(BuildContext c) =>
    (nightOf(c) ? kNightGold : kGold).withValues(alpha: 0.45);

// ── النصوص ─────────────────────────────────────────────────────────────
Color appText(BuildContext c) => nightOf(c) ? kNightText : kEmeraldDark;
Color appMuted(BuildContext c) => nightOf(c) ? kNightMuted : kMuted;

// ── اللونان الأساسيان ──────────────────────────────────────────────────
Color appGold(BuildContext c) => nightOf(c) ? kNightGold : kGold;
Color appGoldSoft(BuildContext c) =>
    nightOf(c) ? kNightGoldSoft : kGoldSoft.withValues(alpha: 0.55);
Color appEmerald(BuildContext c) => nightOf(c) ? kNightEmerald : kEmerald;
Color appEmeraldDeep(BuildContext c) => nightOf(c) ? kNightSurface : kEmeraldDark;

// ── دلالات ─────────────────────────────────────────────────────────────
Color appGood(BuildContext c) =>
    nightOf(c) ? const Color(0xFF5BD49A) : kGood;
Color appBad(BuildContext c) => nightOf(c) ? const Color(0xFFFF8A70) : kBad;

// ── الظل الموحّد (ظل واحد فقط لكل الأسطح المرتفعة) ────────────────────
BoxShadow appShadow(BuildContext c) => nightOf(c)
    ? const BoxShadow(color: Color(0x4D000000), blurRadius: 24, offset: Offset(0, 10))
    : const BoxShadow(color: Color(0x14033629), blurRadius: 20, offset: Offset(0, 8));

List<BoxShadow> appShadowList(BuildContext c) => [appShadow(c)];

// ── توافق خلفي: الأسماء القديمة المستخدمة في الشاشات ──────────────────
Color darkSafeText(BuildContext c) => appText(c);
Color darkSafeMuted(BuildContext c) => appMuted(c);
Color darkSafeCard(BuildContext c) => appSurface(c);
Color darkSafeHigh(BuildContext c) => appSurfaceHigh(c);
Color darkSafeBorder(BuildContext c) => appBorder(c);
Color darkSafeBrand(BuildContext c) => appEmerald(c);
Color darkSafeGold(BuildContext c) => appGold(c);
Color darkSafeGood(BuildContext c) => appGood(c);
Color darkSafeBad(BuildContext c) => appBad(c);
