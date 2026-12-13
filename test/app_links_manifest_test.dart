import 'dart:convert';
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
    // Android App Links: إعلان autoVerify لنطاق نملكه (يصبح Verified بعد نشر
    // assetlinks.json على جذره).
    expect(manifest.contains('android:autoVerify="true"'), isTrue);
    expect(manifest.contains('android:host="jadzd70-a11y.github.io"'), isTrue);
    expect(
      manifest.contains('android:pathPrefix="/auth-callback"'),
      isTrue,
      reason: 'مسار App Link يجب أن يطابق appLinkPath',
    );
    // رابط الاسترجاع يجب أن يُفتح في نفس النشاط دون إنشاء نسخة ثانية
    expect(manifest.contains('android:launchMode="singleTop"'), isTrue);
    expect(manifest.contains('android:exported="true"'), isTrue);
  });

  test('docs/applinks/assetlinks.json: الحزمة والبصمة الصحيحة (وإلا يفشل التحقق)', () {
    final file = File('docs/applinks/assetlinks.json');
    expect(file.existsSync(), isTrue);
    final data = jsonDecode(file.readAsStringSync()) as List<dynamic>;
    expect(data, isNotEmpty);
    final entry = data.first as Map<String, dynamic>;
    expect(entry['relation'], contains('delegate_permission/common.handle_all_urls'));
    final target = entry['target'] as Map<String, dynamic>;
    expect(target['namespace'], 'android_app');
    expect(target['package_name'], 'ma.hesabati.preview');
    final fps = (target['sha256_cert_fingerprints'] as List<dynamic>).cast<String>();
    expect(fps, isNotEmpty);
    // بصمة شهادة APK المنشور (مستخرجة بـopenssl من حزمة v2 signature).
    expect(
      fps.first.toUpperCase(),
      '89:25:DC:7E:10:BA:55:74:43:E6:5C:1F:94:EA:47:CB:D6:F8:2B:D2:EB:55:9E:4B:61:AB:51:F1:FE:8F:04:51',
    );
    // صيغة صحيحة: 32 بايت بصيغة XX:XX:...
    expect(RegExp(r'^([0-9A-F]{2}:){31}[0-9A-F]{2}$').hasMatch(fps.first), isTrue);
  });

  test('حزمة النشر (docs/applinks/site): الملفات الإلزامية موجودة وصحيحة', () {
    final root = Directory('docs/applinks/site');
    expect(root.existsSync(), isTrue);

    // الملف الحاسم
    final al = File('docs/applinks/site/.well-known/assetlinks.json');
    expect(al.existsSync(), isTrue, reason: 'assetlinks.json غير موجود في المسار الصحيح');
    final parsed = jsonDecode(al.readAsStringSync()) as List<dynamic>;
    final target = (parsed.first as Map<String, dynamic>)['target'] as Map<String, dynamic>;
    expect(target['package_name'], 'ma.hesabati.preview');
    expect(
      (target['sha256_cert_fingerprints'] as List<dynamic>).first,
      '89:25:DC:7E:10:BA:55:74:43:E6:5C:1F:94:EA:47:CB:D6:F8:2B:D2:EB:55:9E:4B:61:AB:51:F1:FE:8F:04:51',
    );

    // بدون .nojekyll يتجاهل Jekyll مجلد .well-known ⇒ 404
    expect(File('docs/applinks/site/.nojekyll').existsSync(), isTrue,
        reason: '.nojekyll مطلوب ليُخدَم مجلد .well-known');

    // صفحة الاحتياط تشير إلى مخطط التطبيق وتحفظ الـfragment
    final page = File('docs/applinks/site/auth-callback/index.html').readAsStringSync();
    expect(page.contains('ma.hesabati.preview://auth-callback'), isTrue);
    expect(page.contains('access_token'), isTrue);
    expect(page.contains('history.replaceState'), isTrue,
        reason: 'يجب مسح الرموز من شريط العنوان');

    // الملفات نفسها هي ما في الـZIP الجاهز
    expect(File('docs/applinks/hesabati-applinks.zip').existsSync(), isTrue);
    expect(File('docs/applinks/hesabati-applinks.zip').lengthSync(), greaterThan(1000));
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
