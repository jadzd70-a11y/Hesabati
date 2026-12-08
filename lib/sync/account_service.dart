/// خدمة الحساب: تسجيل، دخول، استرجاع، أجهزة، تدوير مفاتيح.
///
/// كل ما يلمس المفاتيح يبقى على الجهاز. الخادم يستقبل مغلّفات فقط.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import '../crypto/aead.dart';
import '../crypto/keyring.dart';
import '../crypto/kdf.dart';
import '../data/app_database.dart';
import 'http_transport.dart';
import 'identity.dart';
import 'keystore.dart';
import 'op_log.dart';
import 'op_recorder.dart';

class AccountException implements Exception {
  final String message;
  const AccountException(this.message);
  @override
  String toString() => message;
}

/// جلسة حساب نشِطة على هذا الجهاز.
class AccountSession {
  final String userId;
  final String email;
  final String accessToken;
  final String deviceId;
  final String deviceName;
  final int keyVersion;
  final Uint8List masterKey;

  /// مفاتيح الإصدارات السابقة — تبقى قابلة للفك، ولا تُحذف أبداً.
  final Map<int, Uint8List> archivedKeys;

  const AccountSession({
    required this.userId,
    required this.email,
    required this.accessToken,
    required this.deviceId,
    required this.deviceName,
    required this.keyVersion,
    required this.masterKey,
    this.archivedKeys = const <int, Uint8List>{},
  });

  /// يجرّب المفتاح الحالي ثم المؤرشفة — العملية القديمة تبقى مقروءة بعد التدوير.
  Map<String, Object?> openOp(String sealedBase64) {
    AeadFailure? last;
    for (final key in <Uint8List>[masterKey, ...archivedKeys.values]) {
      try {
        return Keyring.openOp(
          masterKey: key,
          userId: userId,
          sealedBase64: sealedBase64,
        );
      } on AeadFailure catch (e) {
        last = e;
      }
    }
    throw last ?? const AeadFailure('تعذر فك تشفير العملية');
  }

  String sealOp(Map<String, Object?> payload) =>
      Keyring.sealOp(masterKey: masterKey, userId: userId, payload: payload);
}

class AccountService {
  AccountService({
    required this.rest,
    required this.db,
    this.log = const OpLog(),
  });

  final SupabaseRestClient rest;
  final DatabaseService db;
  final OpLog log;

  static const String kUserId = 'account_user_id';
  static const String kEmail = 'account_email';
  static const String kDeviceSecret = 'account_device_secret';
  static const String kKeyVersion = 'account_key_version';
  static const String kArchivedKeys = 'account_archived_keys';
  static const String kAccessToken = 'account_access_token';
  static const String kPhone = 'account_phone';
  static const String kWrapperVersion = 'account_wrapper_version';

  /// كلمة السرّ الفعلية لغلاف المفتاح الرئيسي.
  ///
  /// مع Keystore: `PIN|pepper` — سرقة الملف وحده لا تكفي.
  /// بدونه: الـPIN كما هو (توافق تام مع الحسابات القديمة).
  Future<String> unlockPassword(String pin) async {
    final pepper = await DeviceKeystore.pepper();
    if (pepper == null) return pin;
    return '$pin|${base64Url.encode(pepper).replaceAll('=', '')}';
  }

  static const String _sealedPrefix = 'ks1:';

  Future<String> _sealToken(String token) async {
    final sealed = await DeviceKeystore.seal(token);
    return sealed == null ? token : '$_sealedPrefix$sealed';
  }

  Future<String> _openToken(String stored) async {
    if (!stored.startsWith(_sealedPrefix)) return stored;
    final opened = await DeviceKeystore.open(stored.substring(_sealedPrefix.length));
    return opened ?? '';
  }

  // ---------- التسجيل ----------

  Future<({AccountSession session, String recoveryKey})> register({
    required String email,
    required String password,
    required String deviceName,
    int iterations = Keyring.defaultIterations,
  }) async {
    final recovery = Keyring.generateRecoveryKey();
    final auth = await rest.signUp(email: email, password: password);

    final created = Keyring.createAccountKeys(
      password: password,
      recoveryKeyText: recovery.$1,
      userId: auth.userId,
      iterations: iterations,
    );
    await rest.upsertKeyring(session: auth, keyring: created.keys.toJson());

    final session = await _bindDevice(
      auth: auth,
      masterKey: created.masterKey,
      deviceName: deviceName,
      keyVersion: created.keys.keyVersion,
      archived: const <int, Uint8List>{},
    );
    return (session: session, recoveryKey: recovery.$1);
  }

  // ---------- الدخول ----------

  Future<AccountSession> login({
    required String email,
    required String password,
    required String deviceName,
  }) async {
    final auth = await rest.signIn(email: email, password: password);
    final keys = await _fetchKeys(auth);
    final masterKey = Keyring.openWithPassword(
      keys: keys,
      password: password,
      userId: auth.userId,
    );
    return _bindDevice(
      auth: auth,
      masterKey: masterKey,
      deviceName: deviceName,
      keyVersion: keys.keyVersion,
      archived: await _loadArchived(),
    );
  }

  // ---------- الاسترجاع على جهاز جديد / بعد فقدان كلمة المرور ----------

  /// يفترض أن كلمة المرور الجديدة صارت فعّالة (عبر بريد الاستعادة)، ثم يفتح
  /// البيانات بمفتاح الاسترجاع ويعيد تغليف المفتاح الرئيسي بكلمة المرور الجديدة.
  Future<AccountSession> recoverWithKey({
    required String email,
    required String newPassword,
    required String recoveryKeyText,
    required String deviceName,
  }) async {
    if (!Keyring.isValidRecoveryKey(recoveryKeyText)) {
      throw const AccountException('مفتاح الاسترجاع غير صالح — تحقق من الحروف');
    }
    final auth = await rest.signIn(email: email, password: newPassword);
    final keys = await _fetchKeys(auth);

    Uint8List masterKey;
    try {
      masterKey = Keyring.openWithRecovery(
        keys: keys,
        recoveryKeyText: recoveryKeyText,
        userId: auth.userId,
      );
    } on AeadFailure {
      throw const AccountException(
        'مفتاح الاسترجاع لا يطابق هذا الحساب. لا تُجرّب مفاتيح أخرى — البيانات لن تُمسّ.',
      );
    }

    // إعادة التغليف بكلمة المرور الجديدة (نفس المفتاح الرئيسي: لا نغيّره كي
    // تبقى البيانات المشفّرة سابقاً مقروءة).
    final rewrapped = Keyring.rewrapPassword(
      keys: keys,
      masterKey: masterKey,
      password: newPassword,
      userId: auth.userId,
      iterations: keys.iterations,
    );
    await rest.upsertKeyring(session: auth, keyring: rewrapped.toJson());

    return _bindDevice(
      auth: auth,
      masterKey: masterKey,
      deviceName: deviceName,
      keyVersion: rewrapped.keyVersion,
      archived: await _loadArchived(),
    );
  }

  /// محاولة استئناف الجلسة على نفس الجهاز بلا كلمة مرور (سرّ الجهاز المحفوظ).
  Future<AccountSession?> resumeLocal() async {
    final database = await db.database;
    final userId = await log.getState(database, kUserId);
    final secretB64 = await log.getState(database, kDeviceSecret);
    if (userId == null || secretB64 == null) return null;

    final deviceId = await DeviceIdentity.ensure(database);
    final secret = base64Decode(secretB64);

    final token = await _openToken(await log.getState(database, kAccessToken) ?? '');
    if (token.isEmpty) return null; // لا توكن محفوظ ⇒ تسجيل دخول مطلوب
    final auth = SupabaseSession(
      accessToken: token,
      refreshToken: '',
      userId: userId,
      email: await log.getState(database, kEmail) ?? '',
    );

    final blob = await rest.fetchDeviceKeyBlob(session: auth, deviceId: deviceId);
    if (blob == null) return null;
    final masterKey = Keyring.openForDevice(
      blob: blob,
      deviceSecret: secret,
      userId: userId,
      deviceId: deviceId,
    );
    final version = int.tryParse(await log.getState(database, kKeyVersion) ?? '') ?? 1;
    return AccountSession(
      userId: userId,
      email: auth.email,
      accessToken: auth.accessToken,
      deviceId: deviceId,
      deviceName: '',
      keyVersion: version,
      masterKey: masterKey,
      archivedKeys: await _loadArchived(),
    );
  }


  // ---------- رقم الهاتف: تسجيل واسترجاع على جهاز جديد ----------

  /// تسجيل حساب جديد بـ«رقم + PIN» فقط. البريد الظاهر للمستخدم غير مطلوب.
  ///
  /// - معرّف الدخول = بريد تقني مشتق من بصمة الرقم (لا يُرسل الرقم نفسه).
  /// - اعتماد الخادم = PBKDF2(مفتاح الاسترجاع) في نطاق مستقل عن تغليف المفتاح.
  /// - غلاف المفتاح الرئيسي = PBKDF2(PIN [× سرّ Keystore]).
  Future<({AccountSession session, String recoveryKey})> registerWithPhone({
    required String phone,
    required String pin,
    required String deviceName,
    int iterations = Keyring.defaultIterations,
    int loginIterations = CloudIdentity.loginIterations,
  }) async {
    if (CloudIdentity.phoneDigits(phone).isEmpty) {
      throw const AccountException('رقم الهاتف غير صالح');
    }
    final recovery = Keyring.generateRecoveryKey();
    final email = CloudIdentity.loginEmail(phone);
    final loginPassword = CloudIdentity.loginPasswordFromSecret(
      recovery.$2,
      iterations: loginIterations,
    );

    final auth = await rest.signUp(email: email, password: loginPassword);

    final unlock = await unlockPassword(pin);
    final created = Keyring.createAccountKeys(
      password: unlock,
      recoveryKeyText: recovery.$1,
      userId: auth.userId,
      iterations: iterations,
    );
    await rest.upsertKeyring(session: auth, keyring: created.keys.toJson());

    final database = await db.database;
    await log.putState(database, kPhone, CloudIdentity.phoneDigits(phone));

    final session = await _bindDevice(
      auth: auth,
      masterKey: created.masterKey,
      deviceName: deviceName,
      keyVersion: created.keys.keyVersion,
      archived: await _loadArchived(),
    );
    return (session: session, recoveryKey: recovery.$1);
  }

  /// استرجاع حساب موجود على هاتف جديد: رقم + مفتاح الاسترجاع + PIN جديد.
  ///
  /// لا يوجد أي استعلام «هل الرقم مسجّل؟»: المحاولة الوحيدة هي تسجيل دخول
  /// يُرجع رسالة موحّدة عند الفشل، فلا يتسرّب وجود الحساب.
  Future<AccountSession> recoverWithPhone({
    required String phone,
    required String pin,
    required String recoveryKeyText,
    required String deviceName,
    int loginIterations = CloudIdentity.loginIterations,
  }) async {
    if (!Keyring.isValidRecoveryKey(recoveryKeyText)) {
      throw const AccountException('مفتاح الاسترجاع غير صالح — تحقّق من الحروف');
    }
    if (CloudIdentity.phoneDigits(phone).isEmpty) {
      throw const AccountException('رقم الهاتف غير صالح');
    }

    final email = CloudIdentity.loginEmail(phone);
    final loginPassword = CloudIdentity.loginPasswordFromRecovery(
      recoveryKeyText,
      iterations: loginIterations,
    );

    final SupabaseSession auth;
    try {
      auth = await rest.signIn(email: email, password: loginPassword);
    } on HttpTransportException catch (e) {
      if (e.statusCode == 400 || e.statusCode == 401 || e.statusCode == 422) {
        throw const AccountException(
          'الرقم أو مفتاح الاسترجاع غير صحيح. لم يتغيّر شيء في حسابك.',
        );
      }
      rethrow;
    }

    final keys = await _fetchKeys(auth);
    final Uint8List masterKey;
    try {
      masterKey = Keyring.openWithRecovery(
        keys: keys,
        recoveryKeyText: recoveryKeyText,
        userId: auth.userId,
      );
    } on AeadFailure {
      throw const AccountException(
        'مفتاح الاسترجاع لا يطابق هذا الحساب. البيانات لم تُمسّ.',
      );
    }

    final unlock = await unlockPassword(pin);
    final rewrapped = Keyring.rewrapPassword(
      keys: keys,
      masterKey: masterKey,
      password: unlock,
      userId: auth.userId,
      iterations: keys.iterations,
    );
    await rest.upsertKeyring(session: auth, keyring: rewrapped.toJson());

    final database = await db.database;
    await log.putState(database, kPhone, CloudIdentity.phoneDigits(phone));

    return _bindDevice(
      auth: auth,
      masterKey: masterKey,
      deviceName: deviceName,
      keyVersion: rewrapped.keyVersion,
      archived: await _loadArchived(),
    );
  }

  // ---------- الأجهزة ----------


  Future<List<Map<String, Object?>>> devices(SupabaseSession auth) =>
      rest.listDevices(auth);

  /// يلغي جهازاً آخر. يعيد عدد العمليات غير المرفوعة **على هذا الجهاز** كتحذير
  /// للمستخدم: إلغاء جهاز آخر قد يمنعه من رفع ما لديه.
  Future<int> revokeDevice({
    required SupabaseSession auth,
    required String deviceId,
  }) async {
    await rest.revokeDevice(session: auth, deviceId: deviceId);
    final database = await db.database;
    return log.pendingCount(database);
  }

  // ---------- التدوير ----------

  /// تدوير المفتاح الرئيسي: إصدار جديد لكل البيانات القادمة، والقديم يُحفظ
  /// مؤرشفاً (مغلّفاً بمفتاح الجهاز + مفتاح الاسترجاع) ليظل قابلاً للفك.
  Future<AccountSession> rotateKeys({
    required AccountSession session,
    required String password,
    required String recoveryKeyText,
    String deviceName = '',
  }) async {
    final auth = await rest.signIn(email: session.email, password: password);
    final keys = await _fetchKeys(auth);

    final rotated = Keyring.rotate(
      current: keys,
      currentMasterKey: session.masterKey,
      password: password,
      recoveryKeyText: recoveryKeyText,
      userId: auth.userId,
    );
    await rest.upsertKeyring(session: auth, keyring: rotated.keys.toJson());

    final database = await db.database;
    final secret = await _deviceSecret(database);
    final deviceId = await DeviceIdentity.ensure(database);

    // أرشفة المفتاح القديم محلياً بمفتاح الجهاز (لا يُحذف أبداً)
    final archived = Map<int, Uint8List>.from(session.archivedKeys);
    archived[session.keyVersion] = session.masterKey;

    final archiveBlobs = <String, String>{};
    for (final entry in archived.entries) {
      archiveBlobs['${entry.key}'] = Keyring.wrap(
        keyToWrap: entry.value,
        wrappingKey: Keyring.deviceKey(secret),
        context: 'hesabati/archive/${auth.userId}/${entry.key}',
      );
    }
    await log.putState(database, kArchivedKeys, jsonEncode(archiveBlobs));

    await rest.registerDevice(
      session: auth,
      deviceId: deviceId,
      deviceName: deviceName.isEmpty ? session.deviceName : deviceName,
      wrappedMasterKey: Keyring.wrapForDevice(
        masterKey: rotated.masterKey,
        deviceSecret: secret,
        userId: auth.userId,
        deviceId: deviceId,
      ),
    );

    await log.putState(database, kKeyVersion, '${rotated.keys.keyVersion}');
    return AccountSession(
      userId: auth.userId,
      email: auth.email,
      accessToken: auth.accessToken,
      deviceId: deviceId,
      deviceName: deviceName.isEmpty ? session.deviceName : deviceName,
      keyVersion: rotated.keys.keyVersion,
      masterKey: rotated.masterKey,
      archivedKeys: archived,
    );
  }

  // ---------- داخلي ----------

  Future<WrappedKeySet> _fetchKeys(SupabaseSession auth) async {
    final json = await rest.fetchKeyring(auth);
    if (json == null) {
      throw const AccountException('لا توجد مفاتيح محفوظة لهذا الحساب');
    }
    return WrappedKeySet.fromJson(json);
  }

  Future<AccountSession> _bindDevice({
    required SupabaseSession auth,
    required Uint8List masterKey,
    required String deviceName,
    required int keyVersion,
    required Map<int, Uint8List> archived,
  }) async {
    final database = await db.database;
    final deviceId = await DeviceIdentity.ensure(database);
    final secret = await _deviceSecret(database);

    await rest.registerDevice(
      session: auth,
      deviceId: deviceId,
      deviceName: deviceName,
      wrappedMasterKey: Keyring.wrapForDevice(
        masterKey: masterKey,
        deviceSecret: secret,
        userId: auth.userId,
        deviceId: deviceId,
      ),
    );

    await log.putState(database, kUserId, auth.userId);
    await log.putState(database, kEmail, auth.email);
    await log.putState(database, kKeyVersion, '$keyVersion');
    await log.putState(database, kAccessToken, await _sealToken(auth.accessToken));

    return AccountSession(
      userId: auth.userId,
      email: auth.email,
      accessToken: auth.accessToken,
      deviceId: deviceId,
      deviceName: deviceName,
      keyVersion: keyVersion,
      masterKey: masterKey,
      archivedKeys: archived,
    );
  }

  Future<Uint8List> _deviceSecret(DatabaseExecutor database) async {
    final stored = await log.getState(database, kDeviceSecret);
    if (stored != null && stored.isNotEmpty) {
      return base64Decode(stored);
    }
    final secret = secureRandomBytes(32);
    await log.putState(database, kDeviceSecret, base64Encode(secret));
    return secret;
  }

  Future<Map<int, Uint8List>> _loadArchived() async {
    final database = await db.database;
    final raw = await log.getState(database, kArchivedKeys);
    if (raw == null || raw.isEmpty) return const <int, Uint8List>{};
    final secret = await _deviceSecret(database);
    final decoded = (jsonDecode(raw) as Map).cast<String, Object?>();
    final userId = await log.getState(database, kUserId) ?? '';
    final out = <int, Uint8List>{};
    for (final entry in decoded.entries) {
      final version = int.tryParse(entry.key);
      if (version == null) continue;
      try {
        out[version] = Keyring.unwrap(
          blob: entry.value as String,
          wrappingKey: Keyring.deviceKey(secret),
          context: 'hesabati/archive/$userId/$version',
        );
      } on AeadFailure {
        // أرشيف تالف لا يمنع العمل — يُتجاهل ويُبلَّغ عنه لاحقاً.
      }
    }
    return out;
  }
}
