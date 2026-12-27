/// مراجع لوحة الترقيم المغربية: أزواج الحروف (عربي/لاتيني) والعمالات.
library;

/// زوج حرف في اللوحة: العربي واللاتيني المرتبط به.
class PlateLetterPair {
  final String ar;
  final String lat;
  const PlateLetterPair(this.ar, this.lat);

  String get label => '$ar / $lat';
}

/// الحروف المتاحة في اللوحات المغربية (زوج عربي ↔ لاتيني).
const List<PlateLetterPair> kPlateLetterPairs = <PlateLetterPair>[
  PlateLetterPair('أ', 'A'),
  PlateLetterPair('ب', 'B'),
  PlateLetterPair('ج', 'C'),
  PlateLetterPair('د', 'D'),
  PlateLetterPair('هـ', 'E'),
  PlateLetterPair('و', 'F'),
  PlateLetterPair('ز', 'G'),
  PlateLetterPair('ح', 'H'),
  PlateLetterPair('ط', 'I'),
  PlateLetterPair('ي', 'J'),
  PlateLetterPair('ك', 'K'),
  PlateLetterPair('ل', 'L'),
  PlateLetterPair('م', 'M'),
  PlateLetterPair('ن', 'N'),
  PlateLetterPair('ص', 'O'),
  PlateLetterPair('ع', 'P'),
  PlateLetterPair('ف', 'Q'),
  PlateLetterPair('ق', 'R'),
  PlateLetterPair('ر', 'S'),
  PlateLetterPair('س', 'T'),
  PlateLetterPair('ت', 'U'),
  PlateLetterPair('ث', 'V'),
  PlateLetterPair('خ', 'W'),
  PlateLetterPair('ذ', 'X'),
  PlateLetterPair('ض', 'Y'),
  PlateLetterPair('ظ', 'Z'),
];

/// تنقية أرقام اللوحة: أرقام لاتينية فقط، بحد أقصى خمسة.
String sanitizePlateDigits(String raw) {
  final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
  return digits.length <= 5 ? digits : digits.substring(0, 5);
}

/// أرقام اللوحة المغربية: من 0 إلى 99999 — من رقم واحد إلى خمسة أرقام،
/// والأصفار في البداية مسموحة (مثال: 00127) وتُحفظ كما كُتبت.
bool isValidPlateDigits(String raw) => RegExp(r'^[0-9]{1,5}$').hasMatch(raw.trim());

/// إيجاد زوج بالحرف العربي أو اللاتيني.
PlateLetterPair? platePairFor(String value) {
  final v = value.trim();
  if (v.isEmpty) return null;
  for (final p in kPlateLetterPairs) {
    if (p.ar == v || p.lat.toUpperCase() == v.toUpperCase()) return p;
  }
  return null;
}

/// الحروف اللاتينية المقابلة لنص عربي مكوّن من حروف متتالية (مثال: «أ ب ج» ⇒ «A B C»).
String latinForArabicLetters(String arabic) {
  final parts = arabic
      .replaceAll('|', ' ')
      .split(RegExp(r'[\s,،]+'))
      .where((e) => e.trim().isNotEmpty)
      .toList();
  final out = <String>[];
  for (final part in parts) {
    final pair = platePairFor(part);
    if (pair == null) continue;
    out.add(pair.lat);
  }
  return out.join(' ');
}

/// الحروف العربية المقابلة لنص لاتيني (مثال: «A B C» ⇒ «أ ب ج»).
String arabicForLatinLetters(String latin) {
  final parts = latin
      .replaceAll('|', ' ')
      .split(RegExp(r'[\s,،]+'))
      .where((e) => e.trim().isNotEmpty)
      .toList();
  final out = <String>[];
  for (final part in parts) {
    final pair = platePairFor(part);
    if (pair == null) continue;
    out.add(pair.ar);
  }
  return out.join(' ');
}

/// العمالات/الأقاليم الشائعة (مع رموزها الرقمية) — قائمة قابلة للبحث.
const List<String> kPlatePrefectures = <String>[
  '1', '2', '3', '4', '5', '6', '7', '8', '9', '10',
  '11', '12', '13', '14', '15', '16', '17', '18', '19', '20',
  '21', '22', '23', '24', '25', '26', '27', '28', '29', '30',
  '31', '32', '33', '34', '35', '36', '37', '38', '39', '40',
  '41', '42', '43', '44', '45', '46', '47', '48', '49', '50',
  '51', '52', '53', '54', '55', '56', '57', '58', '59', '60',
  '61', '62', '63', '64', '65', '66', '67', '68', '69', '70',
  '71', '72', '73', '74', '75', '76', '77', '78', '79', '80',
  '81', '82', '83', '84', '85', '86', '87', '88', '89', '90',
  '91', '92', '93', '94', '95', '96', '97', '98', '99',
  'فاس', 'مكناس', 'الرباط', 'سلا', 'الدار البيضاء', 'المحمدية',
  'مراكش', 'طنجة', 'تطوان', 'أكادير', 'وجدة', 'القنيطرة',
  'الجديدة', 'بني ملال', 'خريبكة', 'آسفي', 'العيون', 'الحسيمة',
  'الناظور', 'تازة', 'سطات', 'برشيد', 'الرشيدية', 'ورزازات',
];
