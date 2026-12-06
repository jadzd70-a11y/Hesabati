import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'i18n.dart' show AppLang, AppLanguage;
import 'theme.dart' show kBad, kEmeraldDark;

/// أدوات التنسيق الموحّدة — أرقام لاتينية غربية (0123456789) دائماً في جميع أجزاء التطبيق،
/// مع الحفاظ على اللغة العربية واتجاه RTL وأسماء الأشهر المغربية المعتمدة.
/// لا تغيّر القيم المخزّنة في قاعدة البيانات أبداً.

const List<String> kMonthsAr = [
  'يناير',
  'فبراير',
  'مارس',
  'أبريل',
  'ماي',
  'يونيو',
  'يوليوز',
  'غشت',
  'شتنبر',
  'أكتوبر',
  'نونبر',
  'دجنبر',
];

const List<String> kMonthsFr = [
  'janvier',
  'février',
  'mars',
  'avril',
  'mai',
  'juin',
  'juillet',
  'août',
  'septembre',
  'octobre',
  'novembre',
  'décembre',
];

const List<String> kMonthsFrShort = [
  'janv.',
  'févr.',
  'mars',
  'avr.',
  'mai',
  'juin',
  'juil.',
  'août',
  'sept.',
  'oct.',
  'nov.',
  'déc.',
];

const List<String> kWeekdaysAr = [
  'الاثنين',
  'الثلاثاء',
  'الأربعاء',
  'الخميس',
  'الجمعة',
  'السبت',
  'الأحد',
];

const List<String> kWeekdaysArShort = [
  'إثن',
  'ثلا',
  'أرب',
  'خمي',
  'جمع',
  'سبت',
  'أحد',
];

const List<String> kWeekdaysFr = [
  'lundi',
  'mardi',
  'mercredi',
  'jeudi',
  'vendredi',
  'samedi',
  'dimanche',
];

const List<String> kWeekdaysFrShort = [
  'lun',
  'mar',
  'mer',
  'jeu',
  'ven',
  'sam',
  'dim',
];

/// تحويل أي أرقام عربية شرقية (٠١٢٣٤٥٦٧٨٩) أو فارسية (۰۱۲۳۴۵۶۷۸۹) إلى أرقام لاتينية غربية (0123456789)
String toWesternDigits(String input) {
  if (input.isEmpty) return input;
  final buf = StringBuffer();
  for (int i = 0; i < input.length; i++) {
    final code = input.codeUnitAt(i);
    if (code >= 0x0660 && code <= 0x0669) {
      buf.writeCharCode(0x30 + (code - 0x0660));
    } else if (code >= 0x06F0 && code <= 0x06F9) {
      buf.writeCharCode(0x30 + (code - 0x06F0));
    } else if (code == 0x066B) {
      // الفاصلة العشرية العربية «٫» -> «.»
      buf.write('.');
    } else if (code == 0x066C) {
      // فاصل الآلاف العربي «٬» -> يحذف لتسهيل التحليل الرقمي
      continue;
    } else {
      buf.writeCharCode(code);
    }
  }
  return buf.toString();
}

/// التحقق من خلو النص من الأرقام الشرقية (مفيد للاختبارات الآلية)
bool hasEasternDigits(String input) {
  for (int i = 0; i < input.length; i++) {
    final code = input.codeUnitAt(i);
    if ((code >= 0x0660 && code <= 0x0669) || (code >= 0x06F0 && code <= 0x06F9)) {
      return true;
    }
  }
  return false;
}

/// منسّق حقول الإدخال — يحوّل أي أرقام شرقية مكتوبة أو ملصقة إلى (0123456789) فوراً
class WesternDigitsTextInputFormatter extends TextInputFormatter {
  const WesternDigitsTextInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final converted = toWesternDigits(newValue.text);
    if (converted == newValue.text) return newValue;
    final delta = newValue.text.length - converted.length;
    final baseOffset = (newValue.selection.baseOffset - delta).clamp(0, converted.length);
    final extentOffset = (newValue.selection.extentOffset - delta).clamp(0, converted.length);
    return TextEditingValue(
      text: converted,
      selection: TextSelection(baseOffset: baseOffset, extentOffset: extentOffset),
      composing: TextRange.empty,
    );
  }
}

const TextInputFormatter westernDigitsInputFormatter = WesternDigitsTextInputFormatter();

String _two(int n) => toWesternDigits(n.toString().padLeft(2, '0'));

/// مفتاح التخزين الموحد yyyy-MM-dd (لا يتغير أبداً)
String isoDate(DateTime d) =>
    toWesternDigits('${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}');

DateTime parseIso(String iso) => DateTime.parse(toWesternDigits(iso.trim()));

String _grouped(int intPart) {
  final s = toWesternDigits(intPart.toString());
  final buf = StringBuffer();
  for (int i = 0; i < s.length; i++) {
    final fromEnd = s.length - i;
    buf.write(s[i]);
    if (fromEnd > 1 && (fromEnd - 1) % 3 == 0) buf.write(' ');
  }
  return buf.toString();
}

/// عدد صحيح بدون كسور بصيغة 0-9 دائماً (مثل «12» أو «1 250»)
String fmtInt(num value, {bool grouped = false}) {
  final n = value.round();
  final neg = n < 0;
  final abs = n.abs();
  final body = grouped ? _grouped(abs) : toWesternDigits(abs.toString());
  return '${neg ? '-' : ''}$body';
}

/// مبلغ بصيغة «1 234,56 DH» (فرنسية) أو «1 234.56 DH» (عربية) — أرقام 0123456789 دائماً
String fmtMoney(num value, {String currency = 'DH'}) {
  final isAr = AppLanguage.instance.value == AppLang.ar;
  final neg = value < 0;
  final abs = value.abs();
  final intPart = abs.truncate();
  final frac = ((abs - intPart) * 100).round();
  final safeInt = frac == 100 ? intPart + 1 : intPart;
  final safeFrac = frac == 100 ? 0 : frac;
  final decSep = isAr ? '.' : ',';
  return toWesternDigits(
    '${neg ? '-' : ''}${_grouped(safeInt)}$decSep${safeFrac.toString().padLeft(2, '0')} $currency',
  );
}

/// مبلغ بدون رمز عملة (0123456789 دائماً)
String fmtNumber(num value) {
  final isAr = AppLanguage.instance.value == AppLang.ar;
  final neg = value < 0;
  final abs = value.abs();
  final intPart = abs.truncate();
  final frac = ((abs - intPart) * 100).round();
  final safeInt = frac == 100 ? intPart + 1 : intPart;
  final safeFrac = frac == 100 ? 0 : frac;
  final decSep = isAr ? '.' : ',';
  return toWesternDigits(
    '${neg ? '-' : ''}${_grouped(safeInt)}$decSep${safeFrac.toString().padLeft(2, '0')}',
  );
}

/// مبلغ مختصر واضح للرسوم البيانية (أرقام 0123456789 دائماً)
String fmtCompactAmount(num value) {
  final neg = value < 0;
  final abs = value.abs();
  if (abs == 0) return '0';
  if (abs == abs.roundToDouble()) {
    return '${neg ? '-' : ''}${_grouped(abs.round())}';
  }
  return fmtNumber(value);
}

/// التاريخ الطويل: «السبت 16 نونبر 2026» أو «samedi 16 novembre 2026» (أرقام 0-9 دائماً)
String formatDateLong(DateTime d) {
  final isAr = AppLanguage.instance.value == AppLang.ar;
  final wd = (isAr ? kWeekdaysAr : kWeekdaysFr)[d.weekday - 1];
  final m = (isAr ? kMonthsAr : kMonthsFr)[d.month - 1];
  return toWesternDigits('$wd ${d.day} $m ${d.year}');
}

/// التاريخ المتوسط بدون اسم اليوم: «16 نونبر 2026»
String formatDateMedium(DateTime d) {
  final isAr = AppLanguage.instance.value == AppLang.ar;
  final m = (isAr ? kMonthsAr : kMonthsFr)[d.month - 1];
  return toWesternDigits('${d.day} $m ${d.year}');
}

/// التاريخ القصير dd/MM/yyyy (أرقام 0-9 دائماً)
String formatDateShort(DateTime d) => toWesternDigits('${_two(d.day)}/${_two(d.month)}/${d.year}');

/// عنوان نطاق تاريخ واضح: «1 دجنبر 2026 — 4 دجنبر 2026»
String formatDateRangeLabel(DateTime from, DateTime to) {
  final sameDay = from.year == to.year && from.month == to.month && from.day == to.day;
  if (sameDay) return formatDateLong(from);
  return '${formatDateMedium(from)} — ${formatDateMedium(to)}';
}

/// اسم الشهر فقط (بالأشهر العربية المغربية المعتمدة أو الفرنسية)
String formatMonthName(int month) {
  final safeMonth = month.clamp(1, 12);
  final isAr = AppLanguage.instance.value == AppLang.ar;
  return (isAr ? kMonthsAr : kMonthsFr)[safeMonth - 1];
}

/// اسم الشهر المختصر للرسوم البيانية
String formatMonthShort(int month) {
  final safeMonth = month.clamp(1, 12);
  final isAr = AppLanguage.instance.value == AppLang.ar;
  return (isAr ? kMonthsAr : kMonthsFrShort)[safeMonth - 1];
}

/// اسم اليوم المختصر للرسوم البيانية الأسبوعية
String formatWeekdayShort(int weekday) {
  final safe = weekday.clamp(1, 7);
  final isAr = AppLanguage.instance.value == AppLang.ar;
  return (isAr ? kWeekdaysArShort : kWeekdaysFrShort)[safe - 1];
}

/// تحليل مبلغ مكتوب بأرقام لاتينية أو شرقية وبفاصلة أو نقطة -> يرجع double آمن
double? parseAmount(String raw) {
  final western = toWesternDigits(raw);
  final cleaned = western.trim().replaceAll(',', '.').replaceAll(' ', '');
  if (cleaned.isEmpty) return null;
  return double.tryParse(cleaned);
}

void showSnack(BuildContext context, String message, {bool isError = false}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(toWesternDigits(message)),
        backgroundColor: isError ? kBad : kEmeraldDark,
      ),
    );
}

/// نطاق الفترة حسب نوع التقرير القياسي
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

/// نطاق فترة مخصصة من تاريخ إلى تاريخ (يرتّب التاريخين تلقائياً إن عُكسا)
({String from, String to, DateTime fromDate, DateTime toDate}) customPeriodRange(
  DateTime start,
  DateTime end,
) {
  final a = DateTime(start.year, start.month, start.day);
  final b = DateTime(end.year, end.month, end.day);
  final fromDate = a.isAfter(b) ? b : a;
  final toDate = a.isAfter(b) ? a : b;
  return (
    from: isoDate(fromDate),
    to: isoDate(toDate),
    fromDate: fromDate,
    toDate: toDate,
  );
}

/// تغليف MaterialLocalizations لضمان ظهور الأرقام اللاتينية (0123456789) والأشهر المغربية
/// داخل جميع نوافذ التقويم (DatePicker / DateRangePicker) وحقول Material دون المساس باتجاه RTL
class WesternDigitsMaterialLocalizationsDelegate extends LocalizationsDelegate<MaterialLocalizations> {
  const WesternDigitsMaterialLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      GlobalMaterialLocalizations.delegate.isSupported(Locale(locale.languageCode));

  @override
  Future<MaterialLocalizations> load(Locale locale) async {
    final base = await GlobalMaterialLocalizations.delegate.load(Locale(locale.languageCode));
    if (locale.languageCode != 'ar') return base;
    return _WesternArabicMaterialLocalizations(base);
  }

  @override
  bool shouldReload(WesternDigitsMaterialLocalizationsDelegate old) => false;
}

class _WesternArabicMaterialLocalizations extends DefaultMaterialLocalizations {
  final MaterialLocalizations _base;
  const _WesternArabicMaterialLocalizations(this._base);

  @override
  String formatDecimal(int number) => toWesternDigits(number.toString());

  @override
  String formatYear(DateTime date) => toWesternDigits(date.year.toString());

  @override
  String formatCompactDate(DateTime date) => formatDateShort(date);

  @override
  String formatShortDate(DateTime date) =>
      toWesternDigits('${date.day} ${kMonthsAr[date.month - 1]} ${date.year}');

  @override
  String formatMediumDate(DateTime date) =>
      toWesternDigits('${kWeekdaysAr[date.weekday - 1]}، ${date.day} ${kMonthsAr[date.month - 1]}');

  @override
  String formatFullDate(DateTime date) =>
      toWesternDigits('${kWeekdaysAr[date.weekday - 1]}، ${date.day} ${kMonthsAr[date.month - 1]} ${date.year}');

  @override
  String formatMonthYear(DateTime date) =>
      toWesternDigits('${kMonthsAr[date.month - 1]} ${date.year}');

  @override
  String formatShortMonthDay(DateTime date) =>
      toWesternDigits('${date.day} ${kMonthsAr[date.month - 1]}');

  @override
  String formatHour(TimeOfDay timeOfDay, {bool alwaysUse24HourFormat = false}) =>
      toWesternDigits(_base.formatHour(timeOfDay, alwaysUse24HourFormat: alwaysUse24HourFormat));

  @override
  String formatMinute(TimeOfDay timeOfDay) => toWesternDigits(_base.formatMinute(timeOfDay));

  @override
  DateTime? parseCompactDate(String? inputString) {
    if (inputString == null || inputString.trim().isEmpty) return null;
    final clean = toWesternDigits(inputString.trim());
    final slashParts = clean.split('/');
    if (slashParts.length == 3) {
      final d = int.tryParse(slashParts[0]);
      final m = int.tryParse(slashParts[1]);
      final y = int.tryParse(slashParts[2]);
      if (d != null && m != null && y != null && y >= 1900 && m >= 1 && m <= 12 && d >= 1 && d <= 31) {
        return DateTime(y, m, d);
      }
    }
    return _base.parseCompactDate(clean);
  }

  @override
  List<String> get narrowWeekdays => const ['ح', 'ن', 'ث', 'ر', 'خ', 'ج', 'س'];

  @override
  int get firstDayOfWeekIndex => 1; // الاثنين

  @override
  String get okButtonLabel => _base.okButtonLabel;
  @override
  String get cancelButtonLabel => _base.cancelButtonLabel;
  @override
  String get closeButtonLabel => _base.closeButtonLabel;
  @override
  String get saveButtonLabel => _base.saveButtonLabel;
  @override
  String get datePickerHelpText => _base.datePickerHelpText;
  @override
  String get dateRangePickerHelpText => _base.dateRangePickerHelpText;
  @override
  String get dateRangeStartLabel => _base.dateRangeStartLabel;
  @override
  String get dateRangeEndLabel => _base.dateRangeEndLabel;
  @override
  String get invalidDateFormatLabel => _base.invalidDateFormatLabel;
  @override
  String get invalidDateRangeLabel => _base.invalidDateRangeLabel;
  @override
  String get dateOutOfRangeLabel => _base.dateOutOfRangeLabel;
  @override
  String get backButtonTooltip => _base.backButtonTooltip;
  @override
  String get nextMonthTooltip => _base.nextMonthTooltip;
  @override
  String get previousMonthTooltip => _base.previousMonthTooltip;
  @override
  String get selectYearSemanticsLabel => _base.selectYearSemanticsLabel;
  @override
  String get calendarModeButtonLabel => _base.calendarModeButtonLabel;
  @override
  String get inputDateModeButtonLabel => _base.inputDateModeButtonLabel;
  @override
  ScriptCategory get scriptCategory => _base.scriptCategory;
}
