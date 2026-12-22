/// يقرأ إعدادات المصادقة العامة من المشروع ويطبع سطراً واحداً فقط.
/// لا يطبع أي سرّ: الحالة فقط.
import 'dart:convert';
import 'dart:io';

Future<void> main() async {
  final url = (Platform.environment['SUPABASE_URL'] ?? '').trim();
  final key = (Platform.environment['SUPABASE_ANON_KEY'] ?? '').trim();
  if (url.isEmpty || key.isEmpty) {
    print('PROBE error=missing_env');
    return;
  }
  final client = HttpClient();
  try {
    final request = await client.getUrl(Uri.parse('${url.replaceAll(RegExp(r'/+$'), '')}/auth/v1/settings'));
    request.headers.set('apikey', key);
    request.headers.set('Accept', 'application/json');
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    if (response.statusCode != 200) {
      final snippet = body.length > 160 ? body.substring(0, 160) : body;
      print('PROBE status=${response.statusCode} body=${snippet.replaceAll('\n', ' ')}');
      return;
    }
    final json = (jsonDecode(body) as Map).cast<String, Object?>();
    final external = (json['external'] as Map?)?.cast<String, Object?>() ?? const <String, Object?>{};
    print('PROBE email_provider=${external['email']} '
        'autoconfirm=${json['mailer_autoconfirm']} '
        'signup_disabled=${json['disable_signup']} '
        'providers=${external.entries.where((e) => e.value == true).map((e) => e.key).join(",")}');
  } catch (e) {
    print('PROBE exception=${e.toString().replaceAll('\n', ' ')}');
  } finally {
    client.close(force: true);
  }
}
