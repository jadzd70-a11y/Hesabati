import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/recovery_gateway.dart';

/// تدقيق ثابت (بلا جهاز): هل التطبيق يعلن استقبال رابط الاسترجاع فعلاً،
/// وهل الرابط الذي نرسله إلى Supabase هو نفسه الذي نعلنه؟
void main() {
  final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

  test('AndroidManifest: يعلن صفحة التسليم على HTTPS ومخطط التطبيق معاً', () {
    // https + المضيف + مسار الصفحة
    expect(
      manifest.contains('android:scheme="https"'),
      isTrue,
      reason: 'لا يوجد intent-filter لـhttps — المتصفح لن يسلّم الرابط للتطبيق',
    );
    expect(manifest.contains('android:host="ivdkenslvyvlzkggvpjq.supabase.co"'), isTrue);
    expect(
      manifest.contains('android:pathPrefix="/functions/v1/hesabati-recovery"'),
      isTrue,
      reason: 'مسار الصفحة في المانيفست لا يطابق handoffPath',
    );
    // يقوم بدور المتصفح لا بديلاً عنه
    expect(RegExp(r'android.intent.category.BROWSABLE').allMatches(manifest).length,
        greaterThanOrEqualTo(2));
    // المخطط المخصّص يبقى مدعوماً
    expect(manifest.contains('android:scheme="ma.hesabati.preview"'), isTrue);
    expect(manifest.contains('android:host="auth-callback"'), isTrue);
    // رابط الاسترجاع يجب أن يُفتح في نفس النشاط دون إنشاء نسخة ثانية
    expect(manifest.contains('android:launchMode="singleTop"'), isTrue);
    expect(manifest.contains('android:exported="true"'), isTrue);
  });

  test('مسار التسليم المُعلن = المسار الذي نطلبه من Supabase', () {
    const config = SupabaseConfig(
      url: 'https://ivdkenslvyvlzkggvpjq.supabase.co',
      anonKey: 'anon',
    );
    final gateway = RecoveryGateway(config: config);
    expect(gateway.redirectUri, endsWith(RecoveryGateway.handoffPath));
    expect(gateway.redirectUri,
        'https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery');
    // المانيفست يعلن نفس المضيف ونفس البادئة
    final host = Uri.parse(gateway.redirectUri).host;
    expect(manifest.contains('android:host="$host"'), isTrue);
    expect(manifest.contains('android:pathPrefix="${RecoveryGateway.handoffPath}"'), isTrue);

    // بلا إعدادات: نعود إلى المخطط المخصّص بدل رابط مشوّه.
    const empty = SupabaseConfig(url: '', anonKey: '');
    expect(RecoveryGateway(config: empty).redirectUri,
        RecoveryGateway.customSchemeUri);
  });

  test('طلب الاسترجاع يستخدم مسار التسليم لا المخطط المخصّص', () async {
    // نتحقق من المصدر: sendPasswordRecovery يأخذ redirectTo من _recoveryRedirectUri
    final source = File('lib/sync/account_service.dart').readAsStringSync();
    expect(source.contains('redirectTo: _recoveryRedirectUri'), isTrue);
    expect(source.contains('functions/v1/hesabati-recovery'), isTrue);
    // ولا يوجد مسار OTP
    expect(source.contains('verifyRecoveryOtp'), isFalse);

    // والدالة المشتقة تعطي رابط https صالحاً
    const config = SupabaseConfig(url: 'https://x.supabase.co', anonKey: 'k');
    final gateway = RecoveryGateway(config: config);
    expect(gateway.redirectUri.startsWith('https://x.supabase.co/'), isTrue);
    expect(AccountService, isNotNull);
  });
}
