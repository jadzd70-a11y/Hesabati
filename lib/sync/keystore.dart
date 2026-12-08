/// جسر Android Keystore — بلا أي حزمة خارجية.
///
/// يُستخدم لغرضين فقط:
///  1) `pepper`: سرّ جهازي 32 بايت غير قابل للتصدير، يُدمج في غلاف المفتاح
///     الرئيسي. سرقة ملف SQLite وحده لا تُجدي معه.
///  2) `seal/open`: تشفير ما يُخزَّن على القرص (توكن الجلسة).
///
/// على المنصّات/الاختبارات التي لا يوجد فيها Keystore يعود `available=false`
/// ويعمل التطبيق بالسلوك القديم (توافق كامل مع الحسابات القائمة).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';

class DeviceKeystore {
  const DeviceKeystore._();

  static const MethodChannel _channel = MethodChannel('hesabati/keystore');

  static bool _available = false;
  static bool _probed = false;
  static Uint8List? _pepperCache;

  /// للاختبارات فقط: تعطيل الجسر أو محاكاته دون منصّة.
  static void debugSetAvailable(bool value, {Uint8List? pepper}) {
    _available = value;
    _probed = true;
    _pepperCache = pepper;
  }

  static bool get available => _available;

  /// يُستدعى مرة عند بدء التطبيق. لا يرمي أبداً.
  static Future<bool> ensureReady() async {
    if (_probed) return _available;
    _probed = true;
    try {
      _available = await _channel.invokeMethod<bool>('isAvailable') ?? false;
    } on MissingPluginException {
      _available = false;
    } on PlatformException {
      _available = false;
    } catch (_) {
      _available = false;
    }
    return _available;
  }

  /// سرّ ثابت للجهاز (32 بايت). `null` إن لم يكن Keystore متاحاً.
  static Future<Uint8List?> pepper() async {
    if (!await ensureReady()) return null;
    if (_pepperCache != null) return _pepperCache;
    try {
      final encoded = await _channel.invokeMethod<String>('pepper');
      if (encoded == null || encoded.isEmpty) return null;
      final bytes = base64Decode(encoded);
      if (bytes.length != 32) return null;
      _pepperCache = bytes;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// يشفّر نصاً بـKeystore (AES-GCM). يعيد Base64 أو `null`.
  static Future<String?> seal(String plain) async {
    if (!await ensureReady()) return null;
    try {
      return await _channel.invokeMethod<String>('seal', <String, Object?>{'plain': plain});
    } catch (_) {
      return null;
    }
  }

  /// يفكّ ما شُفّر بـ`seal`. `null` عند الفشل (مفتاح مختلف/جهاز آخر).
  static Future<String?> open(String sealed) async {
    if (!await ensureReady()) return null;
    try {
      return await _channel.invokeMethod<String>('open', <String, Object?>{'sealed': sealed});
    } catch (_) {
      return null;
    }
  }
}
