import 'package:flutter/material.dart';

import 'i18n.dart' show AppLang, AppLanguage;
import 'theme.dart' show kBad, kEmeraldDark;

/// أدوات التنسيق — أرقام غربية (0-9) دائماً، شهور بالأسماء العربية أو الفرنسية،
/// عملة DH / MAD. لا تؤثر على القيم المخزنة أو الحسابات.

const List<String> _monthsAr = [
  'يناير', 'فبراير', 'مارس', 'أبريل', 'ماي', 'يونيو',
  'يوليوز', 'غشت', 'شتنبر', 'أكتوبر', 'نونبر', 'دجنبر',
];

const List<String> _monthsFr = [
  'janvier', 'février', 'mars', 'avril', 'mai', 'juin',
  'juillet', 'août', 'septembre', 'octobre', 'novembre', 'décembre',
];

const List<String> _weekdaysAr = [
  'الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد',
];

const List<String> _weekdaysFr = [
  'lundi', 'mardi', 'mercredi', 'jeudi', 'vendredi', 'samedi', 'dimanche',
];

String _two(int n) => n.toString().padLeft(2, '0');

/// مفتاح التخزين الموحد yyyy-MM-dd (لا يتغير أبداً)
String isoDate(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';

DateTime parseIso(String iso) => DateTime.parse(iso);

String _grouped(int intPart) {
  final s = intPart.toString();
  final buf = StringBuffer();
  for (int i = 0; i < s.length; i++) {
    final fromEnd = s.length - i;
    buf.write(s[i]);
    if (fromEnd > 1 && (fromEnd - 1) % 3 == 0) buf.write(' ');
  }
  return buf.toString();
}

/// مبلغ بصيغة «1 234,56 DH» (فرنسية) أو «1 234.56 DH» (عربية) — أرقام 0-9 دائماً
String fmtMoney(num value, {String currency = 'DH'}) {
  final isAr = AppLanguage.instance.value == AppLang.ar;
  final neg = value < 0;
  final abs = value.abs();
  final intPart = abs.truncate();
  final frac = ((abs - intPart) * 100).round();
  final decSep = isAr ? '.' : ',';
  return '${neg ? '-' : ''}${_grouped(intPart)}$decSep${frac.toString().padLeft(2, '0')} $currency';
}

/// مبلغ بدون رمز عملة
String fmtNumber(num value) {
  final isAr = AppLanguage.instance.value == AppLang.ar;
  final neg = value < 0;
  final abs = value.abs();
  final intPart = abs.truncate();
  final frac = ((abs - intPart) * 100).round();
  final decSep = isAr ? '.' : ',';
  return '${neg ? '-' : ''}${_grouped(intPart)}$decSep${frac.toString().padLeft(2, '0')}';
}

/// التاريخ الطويل: «السبت 16 نونبر 2026» أو «samedi 16 novembre 2026»
String formatDateLong(DateTime d) {
  final isAr = AppLanguage.instance.value == AppLang.ar;
  final wd = (isAr ? _weekdaysAr : _weekdaysFr)[d.weekday - 1];
  final m = (isAr ? _monthsAr : _monthsFr)[d.month - 1];
  return isAr ? '$wd ${d.day} $m ${d.year}' : '$wd ${d.day} $m ${d.year}';
}

/// التاريخ القصير dd/MM/yyyy
String formatDateShort(DateTime d) => '${_two(d.day)}/${_two(d.month)}/${d.year}';

/// اسم الشهر فقط
String formatMonthName(int month) {
  final isAr = AppLanguage.instance.value == AppLang.ar;
  return (isAr ? _monthsAr : _monthsFr)[month - 1];
}

/// تحليل مبلغ مكتوب بفاصلة أو نقطة (0-9)
double? parseAmount(String raw) {
  final cleaned = raw.trim().replaceAll(',', '.').replaceAll(' ', '');
  if (cleaned.isEmpty) return null;
  return double.tryParse(cleaned);
}

void showSnack(BuildContext context, String message, {bool isError = false}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError ? kBad : kEmeraldDark,
      ),
    );
}

/// نطاق الفترة حسب نوع التقرير
({String from, String to, DateTime fromDate, DateTime toDate}) periodRange(String kind) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  DateTime from;
  switch (kind) {
    case 'day':
      from = today;
      break;
    case 'week':
      from = today.subtract(Duration(days: today.weekday - 1)); // من الاثنين
      break;
    case 'month':
      from = DateTime(today.year, today.month, 1);
      break;
    case 'year':
      from = DateTime(today.year, 1, 1);
      break;
    default:
      from = today;
  }
  return (from: isoDate(from), to: isoDate(today), fromDate: from, toDate: today);
}
