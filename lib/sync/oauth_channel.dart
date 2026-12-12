/// قناة أصليّة صغيرة: فتح المتصفح + استلام رابط العودة.
/// بلا أي حزمة إضافية (لا url_launcher ولا app_links).
library;

import 'package:flutter/services.dart';

class OAuthChannel {
  const OAuthChannel._();

  static const MethodChannel _channel = MethodChannel('hesabati/oauth');

  static Future<bool> open(String url) async {
    try {
      return await _channel.invokeMethod<bool>('open', <String, Object?>{'url': url}) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<String?> consume() async {
    try {
      return await _channel.invokeMethod<String>('consume');
    } catch (_) {
      return null;
    }
  }

  /// ينتظر عودة المتصفح (deep link) حتى المهلة.
  static Future<Uri?> awaitCallback(Duration timeout) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final value = await consume();
      if (value != null && value.isNotEmpty) return Uri.tryParse(value);
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }
    return null;
  }
}
