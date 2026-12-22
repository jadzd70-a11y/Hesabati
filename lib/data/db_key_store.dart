/// مفتاح تشفير قاعدة البيانات المحلية — يُولَّد على الجهاز ويُخزَّن **مغلّفاً**
/// بمفتاح Android Keystore (AES-GCM عبر جسر `hesabati/keystore`).
///
/// لا يظهر المفتاح كنص صريح في أي ملف: الملف الوحيد على القرص هو
/// `db_key.sealed` ومحتواه ناتج تشفير لا يُفكّ إلا على نفس الجهاز بنفس مفتاح
/// Keystore. على المنصّات التي لا يوجد فيها Keystore (اختبارات/سطح المكتب)
/// تُعاد `null` — فيعمل التطبيق بقاعدة عادية كما كان، بلا تعطيل.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../sync/keystore.dart';

class DbKeyStore {
  DbKeyStore({required this.directory, DeviceKeystoreAdapter? keystore})
      : _keystore = keystore ?? const DeviceKeystoreAdapter();

  /// مجلد قواعد بيانات التطبيق (يُشاركه كل حسابات الجهاز).
  final String directory;
  final DeviceKeystoreAdapter _keystore;

  static const String fileName = 'db_key.sealed';
  static const int keyBytes = 32;

  String get sealedPath => p.join(directory, fileName);

  /// يعيد كلمة مرور قاعدة البيانات، أو `null` إن لم يمكن تأمينها.
  ///
  /// إن تعذّر فكّ المفتاح المحفوظ (تغيّر Keystore) تعاد `null` بدل توليد مفتاح
  /// جديد: توليد مفتاح جديد سيعني قاعدة غير قابلة للفك، وهو أسوأ من عدم
  /// التشفير. مسار الاسترجاع من النسخة السحابية/نسخة الأمان يبقى متاحاً.
  Future<String?> obtain() async {
    if (!await _keystore.available()) return null;
    final file = File(sealedPath);
    if (await file.exists()) {
      final sealed = (await file.readAsString()).trim();
      if (sealed.isEmpty) return null;
      final opened = await _keystore.open(sealed);
      if (opened == null || opened.length < 16) return null;
      return opened;
    }

    final random = Random.secure();
    final bytes = List<int>.generate(keyBytes, (_) => random.nextInt(256));
    final password = base64Url.encode(bytes).replaceAll('=', '');
    final sealed = await _keystore.seal(password);
    if (sealed == null) return null;
    await Directory(directory).create(recursive: true);
    await file.writeAsString(sealed, flush: true);
    return password;
  }

  /// حذف مفتاح الجهاز — لا يُستدعى تلقائياً أبداً.
  Future<void> destroy() async {
    final f = File(sealedPath);
    if (await f.exists()) await f.delete();
  }
}

/// غلاف رقيق حول `DeviceKeystore` يسهّل الاختبار بلا منصّة.
class DeviceKeystoreAdapter {
  const DeviceKeystoreAdapter();

  Future<bool> available() => DeviceKeystore.ensureReady();

  Future<String?> seal(String plain) => DeviceKeystore.seal(plain);

  Future<String?> open(String sealed) => DeviceKeystore.open(sealed);
}
