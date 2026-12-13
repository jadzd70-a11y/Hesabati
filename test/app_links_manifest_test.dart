import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/sync/account_service.dart';
import 'package:hesabati/sync/http_transport.dart';
import 'package:hesabati/sync/recovery_gateway.dart';
import 'package:hesabati/sync/recovery_redirect.dart';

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
    // مسار App Link يُستقبل في التطبيق مباشرة (autoVerify) — بلا صفحة.
    expect(manifest.contains('android:autoVerify="true"'), isTrue);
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

  test('حزمة النشر: assetlinks.json فقط — لا صفحة وسيط ولا زر', () {
    final root = Directory('docs/applinks/site');
    expect(root.existsSync(), isTrue);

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

    // القلب: أي صفحة HTML على مسار الاسترجاع تعني وسيطاً في الطريق.
    for (final f in <File>[
      File('docs/applinks/site/auth-callback/index.html'),
      File('docs/applinks/site/auth-callback.html'),
      File('docs/applinks/auth-callback/index.html'),
    ]) {
      expect(f.existsSync(), isFalse,
          reason: 'يجب ألا تُنشر أي صفحة على مسار الاسترجاع: ${f.path}');
    }

    // الحزمة المضغوطة تحتوي الملفين فقط، بلا أي HTML.
    final zip = File('docs/applinks/hesabati-applinks.zip');
    expect(zip.existsSync(), isTrue);
    final bytes = zip.readAsBytesSync();
    expect(String.fromCharCodes(bytes).contains('.html'), isFalse,
        reason: 'الـZIP يحتوي صفحة HTML — ممنوع في المسار الجديد');
  });

  test('عنوان الإرجاع = App Link المُعلن = assetlinks (مصدر واحد)', () {
    const config = SupabaseConfig(
      url: 'https://ivdkenslvyvlzkggvpjq.supabase.co',
      anonKey: 'anon',
    );
    final gateway = RecoveryGateway(config: config);

    // 1) العنوان الذي نطلبه من Supabase هو App Link على نطاق نملكه.
    expect(gateway.redirectUri, RecoveryRedirect.appLinkUri);
    expect(gateway.redirectUri, 'https://jadzd70-a11y.github.io/auth-callback');

    // 2) لا يتغيّر بتغيّر إعدادات المشروع (كان الانحراف سبب فشل سابق).
    const other = SupabaseConfig(url: 'https://other.supabase.co', anonKey: 'k');
    expect(RecoveryGateway(config: other).redirectUri, gateway.redirectUri);

    // 3) المانيفست يعلن نفس المضيف ونفس المسار.
    final uri = Uri.parse(gateway.redirectUri);
    expect(manifest.contains('android:host="${uri.host}"'), isTrue);
    expect(manifest.contains('android:pathPrefix="${RecoveryRedirect.appLinkPath}"'), isTrue);

    // 4) وملف assetlinks يحمل الحزمة نفسها.
    final al = jsonDecode(File('docs/applinks/assetlinks.json').readAsStringSync())
        as List<dynamic>;
    final target = (al.first as Map<String, dynamic>)['target'] as Map<String, dynamic>;
    expect(target['package_name'], 'ma.hesabati.preview');
  });

  test('التطبيق يقبل الشرطة النهائية وغيرها (سبب فشل صامت سابق)', () {
    // GoTrue يعيد 301 من /auth-callback إلى /auth-callback/ — والـfragment يبقى.
    // لو قارنّا المسار حرفياً لسقط الرابط بصمت ولم تُفتح أي شاشة.
    final forms = <String>[
      'https://jadzd70-a11y.github.io/auth-callback/',
      'https://jadzd70-a11y.github.io/auth-callback',
      'https://jadzd70-a11y.github.io/auth-callback/#access_token=x&type=recovery',
      'ma.hesabati.preview://auth-callback#access_token=x&type=recovery',
      'https://ivdkenslvyvlzkggvpjq.supabase.co/functions/v1/hesabati-recovery#access_token=x',
    ];
    for (final f in forms) {
      expect(RecoveryRedirect.accepts(Uri.parse(f)), isTrue, reason: f);
    }
    final rejects = <String>[
      'https://evil.example.com/auth-callback/',
      'https://jadzd70-a11y.github.io/other',
      'https://jadzd70-a11y.github.io.evil.com/auth-callback',
      'ma.hesabati.preview://other',
    ];
    for (final f in rejects) {
      expect(RecoveryRedirect.accepts(Uri.parse(f)), isFalse, reason: f);
    }
  });

  test('طلب الاسترجاع يستخدم App Link لا المخطط المخصّص ولا OTP', () async {
    final source = File('lib/sync/account_service.dart').readAsStringSync();
    // العنوان يأتي من المصدر الواحد
    expect(source.contains('_recoveryRedirectUri => RecoveryRedirect.appLinkUri'), isTrue);
    expect(source.contains('redirectTo: _recoveryRedirectUri'), isTrue);
    // ولا يوجد مسار OTP رقمي
    expect(source.contains('verifyRecoveryOtp'), isFalse);

    // ولا يوجد عنوان ثانٍ مشتق من إعدادات المشروع (منع الانحراف)
    final gateway = File('lib/sync/recovery_gateway.dart').readAsStringSync();
    expect(gateway.contains("config.url"), isFalse,
        reason: 'العنوان يجب ألا يُشتق من config.url — يبقى ثابتاً واحداً');
    expect(AccountService, isNotNull);
  });
}
