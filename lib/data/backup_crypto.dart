/// غلاف تشفير للنسخ الاحتياطية — ملف واحد، كلمة مرور واحدة.
///
/// الصيغة (v1):
/// ```
///   magic  "HSBTENC1"            8 بايت
///   ver    0x01                  1 بايت
///   iter   uint32 big-endian     4 بايت  (تكرارات PBKDF2-HMAC-SHA256)
///   salt   16 بايت
///   nonce  12 بايت
///   body   ciphertext || tag     ChaCha20-Poly1305
/// ```
/// المفتاح = PBKDF2-HMAC-SHA256(كلمة المرور، salt، iter) ← 32 بايت.
/// AAD = الترويسة كاملة (magic..nonce)، فأي تعديل على المعاملات يُبطل الفك.
///
/// النسخ غير المشفّرة القديمة تبقى مقروءة كما هي: هذا الغلاف **إضافة**،
/// والاسترجاع يكتشف الترويسة ويطلب كلمة المرور فقط للملفات المشفّرة.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../crypto/aead.dart';
import '../crypto/kdf.dart';

class BackupCryptoException implements Exception {
  final String message;
  const BackupCryptoException(this.message);
  @override
  String toString() => message;
}

class BackupCrypto {
  const BackupCrypto._();

  static const List<int> magic = <int>[0x48, 0x53, 0x42, 0x54, 0x45, 0x4E, 0x43, 0x31]; // HSBTENC1
  static const int version = 1;
  static const int defaultIterations = 210000;
  static const int saltLength = 16;
  static const int nonceLength = Aead.nonceLength;

  static int get headerLength => magic.length + 1 + 4 + saltLength + nonceLength;

  /// هل هذا الملف نسخة مشفّرة؟ (قراءة أول 8 بايت فقط)
  static bool looksEncrypted(List<int> head) {
    if (head.length < magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (head[i] != magic[i]) return false;
    }
    return true;
  }

  static Future<bool> isEncryptedFile(String path) async {
    final file = File(path);
    if (!await file.exists()) return false;
    final handle = await file.open();
    try {
      final head = await handle.read(magic.length);
      return looksEncrypted(head);
    } finally {
      await handle.close();
    }
  }

  static Uint8List seal({
    required List<int> plaintext,
    required String password,
    int iterations = defaultIterations,
    Random? rng,
  }) {
    if (password.length < 6) {
      throw const BackupCryptoException(
        'كلمة مرور النسخة الاحتياطية قصيرة — 6 أحرف على الأقل',
      );
    }
    final random = rng ?? Random.secure();
    final salt = Uint8List.fromList(
      List<int>.generate(saltLength, (_) => random.nextInt(256)),
    );
    final nonce = Uint8List.fromList(
      List<int>.generate(nonceLength, (_) => random.nextInt(256)),
    );
    final header = BytesBuilder(copy: false)
      ..add(magic)
      ..addByte(version)
      ..add(<int>[
        (iterations >> 24) & 0xFF,
        (iterations >> 16) & 0xFF,
        (iterations >> 8) & 0xFF,
        iterations & 0xFF,
      ])
      ..add(salt)
      ..add(nonce);
    final aad = header.toBytes();

    final key = pbkdf2HmacSha256(
      password: password,
      salt: salt,
      iterations: iterations,
      length: Aead.keyLength,
    );
    final sealed = Aead.seal(
      key: key,
      nonce: nonce,
      plaintext: plaintext,
      aad: aad,
    );
    return (BytesBuilder(copy: false)
          ..add(aad)
          ..add(sealed))
        .takeBytes();
  }

  static Uint8List open({
    required List<int> blob,
    required String password,
  }) {
    if (blob.length < headerLength + Aead.tagLength) {
      throw const BackupCryptoException('الملف المشفّر أقصر من أن يكون صالحاً');
    }
    if (!looksEncrypted(blob)) {
      throw const BackupCryptoException('هذا الملف ليس نسخة احتياطية مشفّرة');
    }
    final bytes = Uint8List.fromList(blob);
    final ver = bytes[magic.length];
    if (ver != version) {
      throw BackupCryptoException('إصدار تشفير غير معروف: $ver');
    }
    var offset = magic.length + 1;
    final iterations = (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
    offset += 4;
    if (iterations < 1000) {
      throw const BackupCryptoException('معامل تكرار غير صالح');
    }
    final salt = bytes.sublist(offset, offset + saltLength);
    offset += saltLength;
    final nonce = bytes.sublist(offset, offset + nonceLength);
    offset += nonceLength;
    final aad = bytes.sublist(0, offset);
    final body = bytes.sublist(offset);

    final key = pbkdf2HmacSha256(
      password: password,
      salt: salt,
      iterations: iterations,
      length: Aead.keyLength,
    );
    try {
      return Aead.open(key: key, nonce: nonce, sealed: body, aad: aad);
    } on AeadFailure {
      throw const BackupCryptoException(
        'كلمة المرور غير صحيحة أو الملف تالف — لم يُغيَّر شيء',
      );
    }
  }

  /// يشفّر ملفاً موجوداً إلى مسار آخر، ويتحقق من فكّه فعلياً قبل اعتباره ناجحاً.
  static Future<void> encryptFile({
    required String sourcePath,
    required String targetPath,
    required String password,
    int iterations = defaultIterations,
  }) async {
    final plain = await File(sourcePath).readAsBytes();
    final sealed = seal(
      plaintext: plain,
      password: password,
      iterations: iterations,
    );
    // تحقّق ذاتي: الملف الناتج يجب أن يُفكّ بنفس كلمة المرور ويطابق الأصل.
    final check = open(blob: sealed, password: password);
    if (!_bytesEqual(check, plain)) {
      throw const BackupCryptoException('فشل التحقق الذاتي من النسخة المشفّرة');
    }
    final target = File(targetPath);
    await target.parent.create(recursive: true);
    final tmp = File('$targetPath.tmp.${DateTime.now().microsecondsSinceEpoch}');
    await tmp.writeAsBytes(sealed, flush: true);
    if (await target.exists()) await target.delete();
    await tmp.rename(targetPath);
  }

  /// يفكّ ملفاً مشفّراً إلى مسار نصّي/ثنائي عادي (يُستعمل للاسترجاع فقط).
  static Future<void> decryptFile({
    required String sourcePath,
    required String targetPath,
    required String password,
  }) async {
    final blob = await File(sourcePath).readAsBytes();
    final plain = open(blob: blob, password: password);
    final target = File(targetPath);
    await target.parent.create(recursive: true);
    await target.writeAsBytes(plain, flush: true);
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// اسم ملف مشفّر مقترح من اسم عادي.
  static String encryptedName(String baseName) {
    final dot = baseName.lastIndexOf('.');
    final stem = dot > 0 ? baseName.substring(0, dot) : baseName;
    return '$stem.hsbenc';
  }

  static String describe() =>
      'نسخة مشفّرة: ChaCha20-Poly1305 + PBKDF2-SHA256 ($defaultIterations تكرار). '
      'الكلمة لا تُخزَّن ولا تُرسل؛ بفقدانها لا يمكن فكّ النسخة.';
}

/// كشف صيغة ملف من بايتاته (JSON أو SQLite أو مشفّر) — يُستخدم قبل الاسترجاع.
String backupKindOf(List<int> head) {
  if (BackupCrypto.looksEncrypted(head)) return 'encrypted';
  if (head.length >= 16 &&
      head[0] == 0x53 &&
      head[1] == 0x51 &&
      head[2] == 0x4C &&
      head[3] == 0x69) {
    return 'sqlite';
  }
  final text = utf8.decode(head, allowMalformed: true).trimLeft();
  if (text.startsWith('{')) return 'json';
  return 'unknown';
}
