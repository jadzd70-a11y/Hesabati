import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// ثابت بنيوي: **مسار حساب واحد** في الواجهة.
///
/// بعد التوحيد: كل شاشات الإعدادات تصل إلى `CloudAccountScreen` وحدها،
/// ولا تستورد أي نظام حساب ثانٍ (بطاقة OPAQUE / مديرها / خدمتها).
/// هذا الاختبار يفشل تلقائياً إذا عاد أحدهم إلى الواجهة.
void main() {
  final uiRoot = p.join(Directory.current.path, 'lib', 'ui');

  /// شاشات الحساب فقط. شاشة كلمة المرور المحلية تسمح بحقن خدمة OPAQUE
  /// للاختبار (كهرباء واجهة)، وليست نظام حساب ثانٍ.
  List<File> accountUiFiles() => Directory(p.join(uiRoot, 'settings'))
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'))
      .toList();

  String sourceOf(File f) => f.readAsStringSync();

  test('لا شاشة تستورد نظام الحساب القديم/الثاني', () {
    const forbidden = <String>[
      'cloud_opaque_card.dart',
      'opaque_account_service.dart',
      'cloud_account_manager.dart',
    ];
    for (final f in accountUiFiles()) {
      final src = sourceOf(f);
      for (final bad in forbidden) {
        expect(src.contains(bad), isFalse,
            reason: '${p.basename(f.path)} ما زال يستورد $bad');
      }
    }
  });

  test('ملف بطاقة OPAQUE القديمة غير موجود', () {
    final old = File(p.join(uiRoot, 'settings', 'cloud_opaque_card.dart'));
    expect(old.existsSync(), isFalse);
  });

  test('شاشة كلمة المرور المحلية لا تنشئ خدمة OPAQUE بنفسها (حقن فقط)', () {
    final src = sourceOf(File(p.join(uiRoot, 'auth', 'password_screen.dart')));
    expect(RegExp(r'OpaqueAccountService\(').hasMatch(src), isFalse,
        reason: 'يجب أن تبقى خدمة OPAQUE محقونة للاختبار فقط');
  });

  test('نقطة الدخول للحساب واحدة: CloudAccountScreen', () {
    final settings = sourceOf(File(p.join(uiRoot, 'settings', 'settings_screen.dart')));
    final pushes =
        RegExp(r'CloudAccountScreen\(').allMatches(settings).length;
    expect(pushes, 1, reason: 'يجب أن تبقى شاشة حساب واحدة فقط');
    // ولا يوجد زر «إنشاء حساب» داخل شاشة الإعدادات نفسها.
    expect(settings.contains('إنشاء حساب'), isFalse);
  });

  test('الاسترجاع مسار واحد موصول: بوابة + شاشة + خدمة', () {
    final screen =
        sourceOf(File(p.join(uiRoot, 'settings', 'cloud_account_screen.dart')));
    // الحالة تُعرض من البوابة، لا نصوص مبثوثة.
    expect(screen.contains('RecoveryPath'), isTrue,
        reason: 'يجب أن تعتمد الواجهة بوابة الاسترجاع');
    // الاسترجاع موصول فعلاً بالخدمة عبر شاشة مخصّصة.
    expect(screen.contains('CloudRecoveryScreen('), isTrue);
    expect(screen.contains('_recover('), isTrue);

    final recovery =
        sourceOf(File(p.join(uiRoot, 'settings', 'cloud_recovery_screen.dart')));
    expect(recovery.contains('recoverWithPhone('), isTrue,
        reason: 'شاشة الاسترجاع يجب أن تنادي الخدمة نفسها، لا نسخة ثانية');
    expect(recovery.contains('keyring.dart'), isTrue,
        reason: 'التحقق من صيغة المفتاح قبل أي محاولة');

    final phone =
        sourceOf(File(p.join(uiRoot, 'settings', 'cloud_phone_account_screen.dart')));
    // التسجيل صار رقم + كلمة مرور (نموذج فيسبوك)؛ مسار مفتاح الاستعادة يبقى احتياطياً.
    expect(phone.contains('registerWithPhonePassword('), isTrue);
    expect(phone.contains('registerWithPhone('), isFalse,
        reason: 'لا يعود التسجيل القديم (PIN فقط) إلى الواجهة');
  });
}
