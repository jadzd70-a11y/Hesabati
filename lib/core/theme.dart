import 'package:flutter/material.dart';

/// هوية حساباتي البصرية — الأخضر الزمردي والذهبي والأبيض العاجي
const Color kEmerald = Color(0xFF064B38);
const Color kEmeraldDark = Color(0xFF033629);
const Color kEmeraldDeep = Color(0xFF022A21);
const Color kEmeraldSoft = Color(0xFF0F5D44);
const Color kGold = Color(0xFFD6A638);
const Color kGoldLight = Color(0xFFEAC96B);
const Color kGoldSoft = Color(0xFFF3E3B3);
const Color kIvory = Color(0xFFF7F3E8);
const Color kWhite = Color(0xFFFFFFFF);
const Color kGood = Color(0xFF1B7A43);
const Color kBad = Color(0xFFC0452F);
const Color kMuted = Color(0xFF6B7A70);

LinearGradient get kBrandGradient => const LinearGradient(
      begin: Alignment.topRight,
      end: Alignment.bottomLeft,
      colors: [kEmerald, kEmeraldDark],
    );

LinearGradient get kBrandGradientDeep => const LinearGradient(
      begin: Alignment.topRight,
      end: Alignment.bottomLeft,
      colors: [kEmeraldDark, kEmeraldDeep],
    );

LinearGradient get kGoldGradient => const LinearGradient(
      begin: Alignment.topRight,
      end: Alignment.bottomLeft,
      colors: [kGoldLight, kGold],
    );

BoxShadow get kSoftShadow => const BoxShadow(
      color: Color(0x1A033629),
      blurRadius: 24,
      offset: Offset(0, 10),
    );

ThemeData buildHesabatiTheme() {
  const scheme = ColorScheme.light(
    primary: kEmerald,
    onPrimary: kWhite,
    primaryContainer: Color(0xFFDDEAE1),
    onPrimaryContainer: kEmeraldDark,
    secondary: kGold,
    onSecondary: kEmeraldDark,
    secondaryContainer: kGoldSoft,
    onSecondaryContainer: Color(0xFF4A3A08),
    surface: kWhite,
    onSurface: kEmeraldDark,
    surfaceContainerHighest: Color(0xFFEDEAE0),
    error: kBad,
    onError: kWhite,
  );

  return ThemeData(
    useMaterial3: true,
    fontFamily: 'NotoKufiArabic',
    scaffoldBackgroundColor: kIvory,
    colorScheme: scheme,
    splashFactory: InkSparkle.splashFactory,
    textTheme: const TextTheme(
      headlineLarge: TextStyle(fontWeight: FontWeight.w800, color: kEmeraldDark, fontSize: 28),
      headlineMedium: TextStyle(fontWeight: FontWeight.w800, color: kEmeraldDark, fontSize: 22),
      titleLarge: TextStyle(fontWeight: FontWeight.w700, color: kEmeraldDark, fontSize: 19),
      titleMedium: TextStyle(fontWeight: FontWeight.w700, color: kEmeraldDark, fontSize: 16),
      bodyLarge: TextStyle(color: kEmeraldDark, fontSize: 16),
      bodyMedium: TextStyle(color: kEmeraldDark, fontSize: 14),
      bodySmall: TextStyle(color: kMuted, fontSize: 12),
    ),
    cardTheme: CardThemeData(
      color: kWhite,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      centerTitle: true,
      foregroundColor: kEmeraldDark,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: kEmerald,
        foregroundColor: kWhite,
        disabledBackgroundColor: const Color(0xFFB9C6BD),
        minimumSize: const Size.fromHeight(56),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
        padding: const EdgeInsets.symmetric(horizontal: 20),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: kEmerald,
        minimumSize: const Size.fromHeight(56),
        side: const BorderSide(color: kEmerald, width: 1.6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
        padding: const EdgeInsets.symmetric(horizontal: 20),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFFE3DFD0)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFFE3DFD0)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: kGold, width: 2),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      labelStyle: const TextStyle(color: kMuted, fontWeight: FontWeight.w500),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: kEmeraldDark,
      contentTextStyle: const TextStyle(color: kIvory),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: kWhite,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(20))),
      titleTextStyle: TextStyle(color: kEmeraldDark, fontSize: 18, fontWeight: FontWeight.w700),
      contentTextStyle: TextStyle(color: kEmeraldDark, fontSize: 15),
    ),
    dividerTheme: const DividerThemeData(color: Color(0xFFE7E3D6), thickness: 1),
  );
}
// ---------- الوضع الداكن «ليلي» — زمردي داكن وذهبي على فحم أخضر ----------
const Color kNightBg = Color(0xFF0D1B14); // خلفية أساسية
const Color kNightSurface = Color(0xFF14241C); // أسطح البطاقات
const Color kNightSurfaceHigh = Color(0xFF1B2E24); // أسطح أعلى (حقول/طبقات)
const Color kNightBorder = Color(0xFF24382D); // حدود وفواصل
const Color kNightText = Color(0xFFEDE9DA); // نص أساسي (عاجي دافئ)
const Color kNightMuted = Color(0xFF9DB0A2); // نص ثانوي
const Color kNightGold = Color(0xFFE4BC55); // ذهبي للوضع الداكن
const Color kNightGoldSoft = Color(0xFF3A2F14); // حاوية ذهبية خافتة
const Color kNightEmerald = Color(0xFF35A26F); // زمردي فاتح للأزرار والروابط
const Color kNightEmeraldSoft = Color(0xFF16382A); // حاوية زمردي خافتة
const Color kNightError = Color(0xFFE0715B); // أحمر ناعم للوضع الداكن

BoxShadow get hesabatiCardShadow => const BoxShadow(
      color: Color(0x40000000),
      blurRadius: 24,
      offset: Offset(0, 12),
    );

/// نمط الثيم النشط للتطبيق (فاتح/داكن/النظام) — يُحفظ عبر auth_repository (meta theme_mode)
class AppThemeMode extends ValueNotifier<ThemeMode> {
  AppThemeMode._() : super(ThemeMode.light);
  static final AppThemeMode instance = AppThemeMode._();

  void setFromString(String value) => setMode(switch (value.toLowerCase()) {
        'dark' => ThemeMode.dark,
        'system' => ThemeMode.system,
        _ => ThemeMode.light,
      });

  void setMode(ThemeMode mode) {
    value = mode;
  }

  String get asString => switch (value) {
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
        _ => 'light',
      };
}

ThemeData buildHesabatiDarkTheme() {
  const scheme = ColorScheme.dark(
    primary: kNightEmerald,
    onPrimary: Color(0xFF04231A),
    primaryContainer: kNightEmeraldSoft,
    onPrimaryContainer: Color(0xFFBDE8CF),
    secondary: kNightGold,
    onSecondary: Color(0xFF2E2305),
    secondaryContainer: kNightGoldSoft,
    onSecondaryContainer: Color(0xFFF0DCA0),
    surface: kNightSurface,
    onSurface: kNightText,
    surfaceContainerHighest: kNightSurfaceHigh,
    outline: kNightBorder,
    error: kNightError,
    onError: Color(0xFF2B0903),
  );

  return ThemeData(
    useMaterial3: true,
    fontFamily: 'NotoKufiArabic',
    brightness: Brightness.dark,
    scaffoldBackgroundColor: kNightBg,
    canvasColor: kNightBg,
    colorScheme: scheme,
    textTheme: ThemeData.dark().textTheme.apply(
          fontFamily: 'NotoKufiArabic',
          bodyColor: kNightText,
          displayColor: kNightText,
        ),
    cardTheme: const CardThemeData(
      color: kNightSurface,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(20))),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      centerTitle: true,
      foregroundColor: kNightText,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: kNightEmerald,
        foregroundColor: const Color(0xFF04231A),
        disabledBackgroundColor: const Color(0xFF2A3A30),
        disabledForegroundColor: const Color(0xFF6E8378),
        minimumSize: const Size.fromHeight(56),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
        padding: const EdgeInsets.symmetric(horizontal: 20),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: kNightGold,
        minimumSize: const Size.fromHeight(56),
        side: const BorderSide(color: kNightGold, width: 1.6),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
        padding: const EdgeInsets.symmetric(horizontal: 20),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: kNightSurfaceHigh,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: kNightBorder),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: kNightBorder),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: kNightGold, width: 2),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      labelStyle: const TextStyle(color: kNightMuted, fontWeight: FontWeight.w600),
      hintStyle: const TextStyle(color: kNightMuted),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: kNightSurfaceHigh,
      contentTextStyle: const TextStyle(color: kNightText),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    dividerTheme: const DividerThemeData(color: kNightBorder, thickness: 1),
    dialogTheme: const DialogThemeData(
      backgroundColor: kNightSurface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(20))),
      titleTextStyle: TextStyle(color: kNightText, fontSize: 18, fontWeight: FontWeight.w800),
      contentTextStyle: TextStyle(color: kNightText, fontSize: 15),
    ),
    bottomNavigationBarTheme: const BottomNavigationBarThemeData(
      backgroundColor: kNightSurface,
      selectedItemColor: kNightGold,
      unselectedItemColor: kNightMuted,
      type: BottomNavigationBarType.fixed,
      elevation: 0,
    ),
    listTileTheme: const ListTileThemeData(
      iconColor: kNightGold,
      textColor: kNightText,
    ),
  );
}
