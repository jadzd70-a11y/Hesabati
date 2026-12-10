/// سلسلة المفاتيح — أساس E2EE.
///
/// المبدأ الحاكم (قرار 1): كلمة المرور **تُصادِق فقط**، وليست مفتاح البيانات.
/// المفتاح الرئيسي (MK) عشوائي 32 بايت، ويُغلَّف ثلاث مرات:
///   1. بكلمة المرور  ⇒ `wrappedByPassword`
///   2. بمفتاح الاسترجاع ⇒ `wrappedByRecovery`
///   3. بمفتاح كل جهاز ⇒ `wrappedByDevice`
///
/// الخادم لا يرى إلا مغلّفات مشفّرة؛ ولا يستطيع فتحها بأي حال، ولا حتى مالك
/// التطبيق. فقدان كل المغلفات = فقدان البيانات، ولهذا يُطلب من المستخدم حفظ
/// مفتاح الاسترجاع.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'aead.dart';
import 'base32.dart';
import 'kdf.dart';

/// مفاتيح مغلّفة لمستخدم واحد.
class WrappedKeySet {
  /// ملح PBKDF2 لكلمة المرور (16 بايت، base64).
  final String passwordSalt;

  /// عدد تكرارات PBKDF2 — يُخزَّن مع المغلف لأن الأجهزة/الإصدارات قد تختلف.
  final int iterations;

  /// MK مغلّف بكلمة المرور (base64: nonce||ciphertext||tag).
  final String wrappedByPassword;

  /// MK مغلّف بمفتاح الاسترجاع.
  final String wrappedByRecovery;

  /// إصدار المفتاح (يزيد عند التدوير، ولا يُعاد استخدامه).
  final int keyVersion;

  const WrappedKeySet({
    required this.passwordSalt,
    required this.iterations,
    required this.wrappedByPassword,
    required this.wrappedByRecovery,
    required this.keyVersion,
  });

  Map<String, Object?> toJson() => <String, Object?>{
        'password_salt': passwordSalt,
        'iterations': iterations,
        'wrapped_by_password': wrappedByPassword,
        'wrapped_by_recovery': wrappedByRecovery,
        'key_version': keyVersion,
      };

  factory WrappedKeySet.fromJson(Map<String, Object?> json) => WrappedKeySet(
        passwordSalt: json['password_salt'] as String,
        iterations: (json['iterations'] as num).toInt(),
        wrappedByPassword: json['wrapped_by_password'] as String,
        wrappedByRecovery: json['wrapped_by_recovery'] as String,
        keyVersion: (json['key_version'] as num).toInt(),
      );
}

class Keyring {
  const Keyring._();

  /// 210,000 تكرار: يوازن بين مقاومة التخمين وزمن الفتح على هاتف متوسط.
  /// الاختبارات تستخدم قيمة أقل صراحةً لتسريعها.
  static const int defaultIterations = 210000;

  static const int masterKeyLength = 32;
  static const int recoverySecretLength = 25; // 200 بت = 40 حرفاً بالضبط
  static const int recoveryChecksumLength = 2;
  static const int groupSize = 4;

  // ---------- مفتاح الاسترجاع ----------

  /// يولّد مفتاح استرجاع جديداً بصيغة `XXXX-XXXX-…` (11 مجموعة).
  /// يعيد (النص المعروض، البايتات السرية).
  static (String, Uint8List) generateRecoveryKey() {
    final secret = secureRandomBytes(recoverySecretLength);
    return (formatRecoveryKey(secret), secret);
  }

  static String formatRecoveryKey(List<int> secret) {
    if (secret.length != recoverySecretLength) {
      throw ArgumentError('سرّ الاسترجاع يجب أن يكون $recoverySecretLength بايت');
    }
    final checksum = sha256.convert(secret).bytes.sublist(0, recoveryChecksumLength);
    final encoded = encodeBase32(secret) + encodeBase32(checksum);
    final groups = <String>[];
    for (var i = 0; i < encoded.length; i += groupSize) {
      groups.add(encoded.substring(i, i + groupSize));
    }
    return groups.join('-');
  }

  /// يتحقق من الصيغة ومجموع التحقق، ويعيد السرّ أو `null`.
  static Uint8List? parseRecoveryKey(String input) {
    final cleaned = input
        .toUpperCase()
        .replaceAll(RegExp(r'[\s\-_]'), '')
        .replaceAll('O', '0')
        .replaceAll('I', '1')
        .replaceAll('L', '1');

    const secretChars = (recoverySecretLength * 8 + 4) ~/ 5; // 40
    const checkChars = (recoveryChecksumLength * 8 + 4) ~/ 5; // 4
    if (cleaned.length != secretChars + checkChars) return null;

    final secretText = cleaned.substring(0, secretChars);
    final secret = decodeBase32(
      secretText,
      expectedBytes: recoverySecretLength,
    );
    if (secret == null) return null;

    final checkText = cleaned.substring(secretChars);
    final provided = decodeBase32(checkText);
    if (provided == null || provided.length < recoveryChecksumLength) return null;

    // صرامة قانونية: البتّات الحشوية (padding) في آخر مجموعة يجب أن تكون أصفاراً،
    // وإلا قُبل مفتاح مختلف نصياً عن المفتاح المولَّد دون كشف الخطأ.
    if (encodeBase32(secret) != secretText) return null;
    if (encodeBase32(provided.sublist(0, recoveryChecksumLength)) != checkText) {
      return null;
    }

    final expected = sha256.convert(secret).bytes.sublist(0, recoveryChecksumLength);
    for (var i = 0; i < recoveryChecksumLength; i++) {
      if (provided[i] != expected[i]) return null;
    }
    return secret;
  }

  static bool isValidRecoveryKey(String input) => parseRecoveryKey(input) != null;

  // ---------- المفتاح الرئيسي ----------

  static Uint8List newMasterKey() => secureRandomBytes(masterKeyLength);

  static Uint8List passwordKey({
    required String password,
    required List<int> salt,
    required int iterations,
  }) =>
      pbkdf2HmacSha256(
        password: password,
        salt: salt,
        iterations: iterations,
        length: 32,
      );

  static Uint8List recoveryKey(List<int> recoverySecret) => hkdf(
        ikm: recoverySecret,
        info: utf8.encode('hesabati/recovery/v1'),
        length: 32,
      );

  static Uint8List deviceKey(List<int> deviceSecret) => hkdf(
        ikm: deviceSecret,
        info: utf8.encode('hesabati/device/v1'),
        length: 32,
      );

  /// يغلّف مفتاحاً بمفتاح آخر، ويربط الناتج بسياق لمنع النقل بين السياقات.
  static String wrap({
    required List<int> keyToWrap,
    required List<int> wrappingKey,
    required String context,
  }) {
    final nonce = secureRandomBytes(Aead.nonceLength);
    final sealed = Aead.seal(
      key: wrappingKey,
      nonce: nonce,
      plaintext: keyToWrap,
      aad: utf8.encode(context),
    );
    return base64Encode(<int>[...nonce, ...sealed]);
  }

  static Uint8List unwrap({
    required String blob,
    required List<int> wrappingKey,
    required String context,
  }) {
    final raw = base64Decode(blob);
    if (raw.length < Aead.nonceLength + Aead.tagLength) {
      throw const AeadFailure('مغلف مفتاح تالف');
    }
    final nonce = raw.sublist(0, Aead.nonceLength);
    final sealed = raw.sublist(Aead.nonceLength);
    final opened = Aead.open(
      key: wrappingKey,
      nonce: nonce,
      sealed: sealed,
      aad: utf8.encode(context),
    );
    if (opened.length != masterKeyLength) {
      throw const AeadFailure('طول المفتاح غير صحيح');
    }
    return opened;
  }

  /// ينشئ حزمة مفاتيح لحساب جديد من كلمة المرور ومفتاح الاسترجاع.
  static ({WrappedKeySet keys, Uint8List masterKey}) createAccountKeys({
    required String password,
    required String recoveryKeyText,
    required String userId,
    int? iterations,
    Uint8List? masterKey,
  }) {
    final recoverySecret = parseRecoveryKey(recoveryKeyText);
    if (recoverySecret == null) {
      throw const AeadFailure('مفتاح استرجاع غير صالح');
    }
    final rounds = iterations ?? defaultIterations;
    final salt = secureRandomBytes(16);
    final mk = masterKey ?? newMasterKey();

    final set = WrappedKeySet(
      passwordSalt: base64Encode(salt),
      iterations: rounds,
      wrappedByPassword: wrap(
        keyToWrap: mk,
        wrappingKey: passwordKey(password: password, salt: salt, iterations: rounds),
        context: 'hesabati/mk/password/$userId',
      ),
      wrappedByRecovery: wrap(
        keyToWrap: mk,
        wrappingKey: recoveryKey(recoverySecret),
        context: 'hesabati/mk/recovery/$userId',
      ),
      keyVersion: 1,
    );
    return (keys: set, masterKey: mk);
  }

  static Uint8List openWithPassword({
    required WrappedKeySet keys,
    required String password,
    required String userId,
  }) =>
      unwrap(
        blob: keys.wrappedByPassword,
        wrappingKey: passwordKey(
          password: password,
          salt: base64Decode(keys.passwordSalt),
          iterations: keys.iterations,
        ),
        context: 'hesabati/mk/password/$userId',
      );

  static Uint8List openWithRecovery({
    required WrappedKeySet keys,
    required String recoveryKeyText,
    required String userId,
  }) {
    final secret = parseRecoveryKey(recoveryKeyText);
    if (secret == null) {
      throw const AeadFailure('مفتاح استرجاع غير صالح');
    }
    return unwrap(
      blob: keys.wrappedByRecovery,
      wrappingKey: recoveryKey(secret),
      context: 'hesabati/mk/recovery/$userId',
    );
  }

  /// يعيد تغليف **نفس** المفتاح الرئيسي بكلمة مرور جديدة.
  ///
  /// لا نغيّر المفتاح هنا: تغييره سيجعل البيانات والعمليات المشفّرة سابقاً
  /// غير مقروءة. تغيير المفتاح له مسار مستقل ومقصود هو [rotate].
  static WrappedKeySet rewrapPassword({
    required WrappedKeySet keys,
    required List<int> masterKey,
    required String password,
    required String userId,
    int? iterations,
  }) {
    final rounds = iterations ?? keys.iterations;
    final salt = secureRandomBytes(16);
    return WrappedKeySet(
      passwordSalt: base64Encode(salt),
      iterations: rounds,
      wrappedByPassword: wrap(
        keyToWrap: masterKey,
        wrappingKey: passwordKey(password: password, salt: salt, iterations: rounds),
        context: 'hesabati/mk/password/$userId',
      ),
      wrappedByRecovery: keys.wrappedByRecovery,
      keyVersion: keys.keyVersion,
    );
  }

  /// يعيد تغليف **نفس** MK بمفتاح استرجاع **جديد** — بلا تغيير MK.
  ///
  /// يُستخدم إذا لم يُعرض مفتاح الاسترجاع (مثلاً ضاع رد التسجيل) أو إذا
  /// أراد المستخدم استبداله. القديم يتوقّف عن العمل فوراً.
  static WrappedKeySet rewrapRecovery({
    required WrappedKeySet keys,
    required List<int> masterKey,
    required String recoveryKeyText,
    required String userId,
  }) {
    final secret = parseRecoveryKey(recoveryKeyText);
    if (secret == null) {
      throw const AeadFailure('مفتاح استرجاع غير صالح');
    }
    return WrappedKeySet(
      passwordSalt: keys.passwordSalt,
      iterations: keys.iterations,
      wrappedByPassword: keys.wrappedByPassword,
      wrappedByRecovery: wrap(
        keyToWrap: masterKey,
        wrappingKey: recoveryKey(secret),
        context: 'hesabati/mk/recovery/$userId',
      ),
      keyVersion: keys.keyVersion,
    );
  }

  /// يغلّف MK لجهازهذا — يُخزَّن على الخادم ليجلبه الجهاز الجديد.
  static String wrapForDevice({
    required List<int> masterKey,
    required List<int> deviceSecret,
    required String userId,
    required String deviceId,
  }) =>
      wrap(
        keyToWrap: masterKey,
        wrappingKey: deviceKey(deviceSecret),
        context: 'hesabati/mk/device/$userId/$deviceId',
      );

  static Uint8List openForDevice({
    required String blob,
    required List<int> deviceSecret,
    required String userId,
    required String deviceId,
  }) =>
      unwrap(
        blob: blob,
        wrappingKey: deviceKey(deviceSecret),
        context: 'hesabati/mk/device/$userId/$deviceId',
      );

  /// تدوير المفتاح: مفتاح جديد بإصدار جديد، مع **إبقاء القديم** مغلّفاً
  /// بمفتاح الاسترجاع كي تبقى البيانات القديمة قابلة للفك (لا حذف أبداً).
  static ({WrappedKeySet keys, Uint8List masterKey, String archivedKey}) rotate({
    required WrappedKeySet current,
    required Uint8List currentMasterKey,
    required String password,
    required String recoveryKeyText,
    required String userId,
    Uint8List? newKey,
    int? iterations,
  }) {
    final recoverySecret = parseRecoveryKey(recoveryKeyText);
    if (recoverySecret == null) {
      throw const AeadFailure('مفتاح استرجاع غير صالح');
    }
    final rounds = iterations ?? current.iterations;
    final salt = secureRandomBytes(16);
    final mk = newKey ?? newMasterKey();

    final archived = wrap(
      keyToWrap: currentMasterKey,
      wrappingKey: recoveryKey(recoverySecret),
      context: 'hesabati/mk/archive/$userId/${current.keyVersion}',
    );

    final set = WrappedKeySet(
      passwordSalt: base64Encode(salt),
      iterations: rounds,
      wrappedByPassword: wrap(
        keyToWrap: mk,
        wrappingKey: passwordKey(password: password, salt: salt, iterations: rounds),
        context: 'hesabati/mk/password/$userId',
      ),
      wrappedByRecovery: wrap(
        keyToWrap: mk,
        wrappingKey: recoveryKey(recoverySecret),
        context: 'hesabati/mk/recovery/$userId',
      ),
      keyVersion: current.keyVersion + 1,
    );
    return (keys: set, masterKey: mk, archivedKey: archived);
  }

  // ---------- تشفير العمليات ----------

  static Uint8List opsKey(List<int> masterKey) =>
      hkdf(ikm: masterKey, info: utf8.encode('hesabati/ops/v1'), length: 32);

  /// يشفّر حمولة عملية قبل رفعها. الخادم يرى: op_id، جهاز، HLC، وحمولة مشفّرة.
  static String sealOp({
    required List<int> masterKey,
    required String userId,
    required Map<String, Object?> payload,
  }) {
    final nonce = secureRandomBytes(Aead.nonceLength);
    final sealed = Aead.seal(
      key: opsKey(masterKey),
      nonce: nonce,
      plaintext: utf8.encode(jsonEncode(payload)),
      aad: utf8.encode('hesabati/op/$userId'),
    );
    return base64Encode(<int>[...nonce, ...sealed]);
  }

  static Map<String, Object?> openOp({
    required List<int> masterKey,
    required String userId,
    required String sealedBase64,
  }) {
    final raw = base64Decode(sealedBase64);
    final nonce = raw.sublist(0, Aead.nonceLength);
    final sealed = raw.sublist(Aead.nonceLength);
    final plain = utf8.decode(
      Aead.open(
        key: opsKey(masterKey),
        nonce: nonce,
        sealed: sealed,
        aad: utf8.encode('hesabati/op/$userId'),
      ),
    );
    return (jsonDecode(plain) as Map).cast<String, Object?>();
  }
}
