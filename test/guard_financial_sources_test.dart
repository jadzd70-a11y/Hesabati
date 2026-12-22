import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// حراسة مالية: يمنع أي تعديل غير مقصود على معادلة الربح أو على استعلامات
/// التقارير. أي تغيير في هذين الملفين يجب أن يكون قراراً واعياً، فيُحدَّث البصم
/// هنا مع تبرير مكتوب في رسالة الالتزام — لا أن يتغيّر رقماً بصمت.
void main() {
  String digestOf(String path) {
    final file = File(path);
    expect(file.existsSync(), isTrue, reason: 'الملف مفقود: $path');
    return sha256.convert(file.readAsBytesSync()).toString();
  }

  test('معادلة الربح مجمّدة — profit_calculator.dart لم يتغيّر', () {
    expect(
      digestOf('lib/services/profit_calculator.dart'),
      '7c7dc0493c1762a7e3011d115d643cc9e70fe2a836904c38062911e3bc0f755d',
      reason: 'تغيّرت معادلة الربح! هذا ممنوع. أعد الملف كما كان.',
    );
  });

  test('طبقة التقارير مجمّدة — reports_repository.dart لم يتغيّر', () {
    expect(
      digestOf('lib/data/reports_repository.dart'),
      '01d1498a0f7f329e9696df5906db63ccb21abcfcdc13518e91cec42150b6599b',
      reason: 'تغيّرت استعلامات التقارير! هذا ممنوع. أعد الملف كما كان.',
    );
  });
}
