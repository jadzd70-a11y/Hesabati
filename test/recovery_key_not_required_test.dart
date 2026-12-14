import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/data/auth_repository.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/ui/auth/recovery_link_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// الاستعمال العادي **لا** يطلب مفتاح الاسترجاع:
/// شاشة تغيير الكود بعد رابط البريد تعرض حقلَي كود فقط، ويبقى مسار
/// «الكود القديم / مفتاح الاسترجاع» مخفياً حتى يفشل غلاف الجهاز.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  testWidgets('شاشة الكود الجديد: حقلان فقط، بلا حقل مفتاح استرجاع افتراضياً',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(412, 915));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late AuthRepository auth;
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('hesabati_nokey_');
      addTearDown(() {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      });
      auth = AuthRepository(dir.path);
    });

    await tester.pumpWidget(MaterialApp(
      home: RecoveryLinkScreen(
        auth: auth,
        session: const SupabaseSession(
          accessToken: 'x',
          refreshToken: 'r',
          userId: 'u-1',
          email: 'deep@example.com',
        ),
        onAuthenticated: (_) async {},
        onCancel: () {},
        config: const SupabaseConfig(url: 'https://example.invalid', anonKey: 'k'),
      ),
    ));
    await tester.pump(const Duration(milliseconds: 300));

    // الحقلان الأساسيان فقط: الكود الجديد وتأكيده.
    expect(find.byType(TextField), findsNWidgets(2),
        reason: 'يجب ألا يظهر أي حقل إضافي في الاستعمال العادي');

    // لا ذكر لمفتاح الاسترجاع، ولا لمسار الكود القديم، قبل أي فشل.
    expect(find.textContaining('مفتاح الاسترجاع'), findsNothing);
    expect(find.text('استخدم الكود القديم'), findsNothing);
    expect(find.text('استخدم مفتاح الاسترجاع'), findsNothing);

    // ولا حتى زر «خيارات متقدمة»: يظهر فقط بعد فشل فتح غلاف الجهاز.
    expect(find.text('خيارات متقدمة'), findsNothing,
        reason: 'المدخل الاحتياطي يجب أن يبقى مخفياً قبل أي فشل');
    expect(find.text('حفظ كلمة المرور'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('المصدر: حقل مفتاح الاسترجاع داخل لوحة متقدمة فقط', (tester) async {
    final source = File('lib/ui/auth/recovery_link_screen.dart').readAsStringSync();
    final keyIndex = source.indexOf('مفتاح الاسترجاع (كما ظهر عند التسجيل)');
    final advancedIndex = source.indexOf('_showAdvanced');
    expect(keyIndex, greaterThan(0), reason: 'حقل مفتاح الاسترجاع اختفى من الشاشة');
    expect(advancedIndex, greaterThan(0));
    expect(source.contains('if (_showAdvanced)'), isTrue,
        reason: 'اللوحة المتقدمة يجب أن تكون مشروطة');
    // حقول الكود الأساسية غير مشروطة.
    final baseFields = source.indexOf("labelText: 'كود سري جديد'");
    expect(baseFields, greaterThan(0));
  });
}
