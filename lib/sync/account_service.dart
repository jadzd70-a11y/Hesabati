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
import '../core/ids.dart';
import 'http_transport.dart';
import 'recovery_redirect.dart';
import 'recovery_unlock.dart';
import 'identity.dart';
import 'registration_journal.dart';
import 'keystore.dart';
import 'op_log.dart';
import 'op_recorder.dart';

class AccountException implements Exception {
  final String message;
  const AccountException(this.message);
  @override
  String toString() => message;
}

/// الحساب محمي بالتحقق الثنائي ويحتاج رمزاً من تطبيق المصادقة قبل المتابعة.
///
/// لا يُفتح أي مفتاح ولا تُسحب أي بيانات قبل تجاوز هذه البوابة.
class TotpRequiredException extends AccountException {
  const TotpRequiredException(this.factorId)
      : super('هذا الحساب محمي بالتحقق الثنائي (TOTP). '
            'أدخل الرمز من تطبيق المصادقة — أو استخدم مفتاح الاستعادة.');
  final String factorId;
}

/// نتيجة بدء تفعيل TOTP: ما يُعرض للمستخدم مرة واحدة فقط.
class TotpEnrollment {
  const TotpEnrollment({
    required this.factorId,
    required this.secret,
    required this.uri,
  });

  final String factorId;

  /// المفتاح السري (Base32) للإدخال اليدوي في تطبيق المصادقة.
  final String secret;

  /// `otpauth://...` — يُولَّد منه رمز QR محلياً.
  final String uri;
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

  /// مفتاح استرداد **جديد** يُعرض مرة واحدة فقط: يُنشأ عند أول دخول بعد
  /// تأكيد البريد (حساب جديد بلا مفاتيح). `null` في الدخول العادي.
  final String? freshRecoveryKey;

  const AccountSession({
    required this.userId,
    required this.email,
    required this.accessToken,
    required this.deviceId,
    required this.deviceName,
    required this.keyVersion,
    required this.masterKey,
    this.archivedKeys = const <int, Uint8List>{},
    this.freshRecoveryKey,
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

/// نتيجة تسجيل مبني على سجلّ المحاولة (idempotent).
enum RegistrationOutcome {
  /// أُنشئ الحساب في هذه المحاولة.
  created,

  /// الحساب كان موجوداً من محاولة سابقة ضاع ردها — استُعيد ولم يُكرَّر.
  recoveredAfterRetry,
}

class RegistrationResult {
  const RegistrationResult({
    required this.session,
    required this.outcome,
    required this.recoveryKeyText,
    required this.reusedExistingKeys,
  });

  final AccountSession session;
  final RegistrationOutcome outcome;

  /// `null` عند الاستعادة: مفتاح الاسترجاع الذي أُنشئ في المحاولة الضائعة
  /// لم يُعرَض ولن يُعرض — يجب إصدار مفتاح جديد.
  final String? recoveryKeyText;

  /// `true` إذا وُجدت حزمة مفاتيح على الخادم فأُعيد استخدامها بدل توليد MK جديد.
  final bool reusedExistingKeys;
}

/// ترجمة أخطاء GoTrue الحقيقية إلى رسالة مفهومة **مع رمز الخطأ** —
/// لا نُخفي السبب خلف «تعذّر التحقق» عام.
String friendlyAuthError(HttpTransportException e) {
  final code = (e.errorCode ?? '').toLowerCase();
  final serverText = (e.errorText ?? '').trim();
  final probe = '${e.errorText ?? ''} ${e.message}'.toLowerCase();

  String? arabic;
  if (code == 'invalid_credentials' ||
      probe.contains('invalid login credentials') ||
      probe.contains('invalid_grant')) {
    arabic = 'البريد أو الكود السري غير صحيح';
  } else if (code == 'email_not_confirmed' ||
      probe.contains('email not confirmed')) {
    arabic = 'بريدك لم يُؤكَّد بعد. اضغط رابط التأكيد في الرسالة ثم أعد الدخول';
  } else if (code == 'user_already_exists' ||
      code == 'email_exists' ||
      probe.contains('already registered') ||
      probe.contains('already been registered')) {
    arabic = 'هذا البريد مسجّل بالفعل. سجّل الدخول أو استخدم «نسيت الكود السري؟»';
  } else if (code == 'over_email_send_rate_limit' ||
      code == 'over_request_rate_limit' ||
      probe.contains('rate limit')) {
    arabic = 'محاولات/رسائل كثيرة في وقت قصير. انتظر قليلاً ثم أعد المحاولة';
  } else if (code == 'weak_password') {
    arabic = 'الكود السري ضعيف — 8 أحرف على الأقل';
  } else if (code == 'signup_disabled') {
    arabic = 'إنشاء الحسابات معطّل في المشروع';
  } else if (code == 'otp_expired' || code == 'token_expired' ||
      probe.contains('expired') ||
      probe.contains('invalid token') ||
      probe.contains('invalid or has expired')) {
    arabic = 'الرمز غير صحيح أو انتهت صلاحيته';
  } else if (code == 'validation_failed' || probe.contains('invalid format')) {
    arabic = 'بيانات غير صالحة (تحقّق من صيغة البريد)';
  }

  final detail = [
    if (code.isNotEmpty) code,
    if (serverText.isNotEmpty) serverText,
  ].join(' · ');

  if (arabic == null) {
    return 'تعذّر إتمام الطلب (HTTP ${e.statusCode})'
        '${detail.isEmpty ? '' : ' — $detail'}';
  }
  return '$arabic${detail.isEmpty ? '' : ' ($detail)'}. لم يتغيّر شيء.';
}

class AccountService {
  AccountService({
    required this.rest,
    required this.db,
    this.log = const OpLog(),
    RegistrationJournal? journal,
  }) : journal = journal ?? const RegistrationJournal();

  final SupabaseRestClient rest;
  final DatabaseService db;
  final OpLog log;
  final RegistrationJournal journal;

  static const String kUserId = 'account_user_id';
  static const String kEmail = 'account_email';
  static const String kDeviceSecret = 'account_device_secret';
  static const String kKeyVersion = 'account_key_version';
  static const String kArchivedKeys = 'account_archived_keys';
  static const String kAccessToken = 'account_access_token';
  static const String kPhone = 'account_phone';
  static const String kWrapperVersion = 'account_wrapper_version';
  static const String kRefreshToken = 'account_refresh_token';

  /// نسخة محلية من المفتاح الرئيسي **مغلّفة بمفتاح الجهاز/قاعدة مشفّرة**،
  /// تسمح بفتح الحساب دون إنترنت بعد أول دخول ناجح على هذا الجهاز.
  /// لا تُنشأ على جهاز لم يسجّل دخولاً، ولا تُرسل إلى أي خادم.
  static const String kMasterKeyCache = 'account_master_key_cache';

  /// بصمة عوامل TOTP الموثوقة على هذا الجهاز (لا يُخزَّن الرمز السري).
  static const String kTotpTrusted = 'account_totp_trusted';

  /// نسخة احتياطية محلية من حزمة المفاتيح **قبل** تغيير كلمة المرور، كي يمكن
  /// الرجوع عنها لو فشل تغيير الكلمة على الخادم بعد رفع الحزمة الجديدة.
  static const String kKeyringBackup = 'account_keyring_backup';

  /// كلمة السرّ الفعلية لغلاف المفتاح الرئيسي.
  ///
  /// مع Keystore: `PIN|pepper` — سرقة الملف وحده لا تكفي.
  /// بدونه: الـPIN كما هو (توافق تام مع الحسابات القديمة).
  Future<String> unlockPassword(String pin) async {
    final pepper = await DeviceKeystore.pepper();
    if (pepper == null) return pin;
    return '$pin|${base64Url.encode(pepper).replaceAll('=', '')}';
  }

  /// رقم الهاتف المحفوظ لهذا الحساب على هذا الجهاز (`null` لحساب البريد).
  /// يُستخدم لعرض حالة الاسترجاع الحقيقية بدل الوعد العام.
  Future<String?> storedPhone() async {
    final database = await db.database;
    final value = await log.getState(database, kPhone);
    return (value == null || value.isEmpty) ? null : value;
  }

  /// هل انتهت صلاحية رمز الجلسة؟ (بلا تحقق توقيع — القرار النهائي للخادم)
  static bool isSessionExpired(AccountSession session) =>
      _isExpired(session.accessToken);

  /// هل تصلح هذه الجلسة المسبقة للهوية المطلوبة؟
  ///
  /// الشرط هو تطابق البريد ووجود رمز وصول؛ **صلاحية الرمز يحكمها الخادم** —
  /// لا نخمّنها محلياً كي لا نولّد جلسة ثانية بلا داعٍ عند رمز غير JWT.
  /// المستدعي (شاشة الدخول/الاسترجاع) حصل عليها قبل أجزاء من الثانية.
  static bool _sameIdentity(SupabaseSession? pre, String email) =>
      pre != null &&
      pre.accessToken.isNotEmpty &&
      pre.email.trim().toLowerCase() == email.trim().toLowerCase();

  /// نداء دخول واحد بالبريد، مع رسالة خطأ GoTrue القياسية.
  Future<SupabaseSession> _signInWithEmailOrThrow(
    String email,
    String password,
  ) async {
    try {
      return await rest.signIn(email: email, password: password);
    } on HttpTransportException catch (e) {
      throw AccountException('فشل تسجيل الدخول — ${friendlyAuthError(e)}');
    }
  }

  /// نداء دخول واحد لحساب «هاتف + كلمة مرور»، مع تمييز بيانات الاعتماد.
  Future<SupabaseSession> _signInWithPhonePasswordOrThrow({
    required String email,
    required String password,
  }) async {
    try {
      return await rest.signIn(email: email, password: password);
    } on HttpTransportException catch (e) {
      final body = e.message.toLowerCase();
      final badCredentials = e.statusCode == 400 ||
          e.statusCode == 401 ||
          (e.statusCode == 422 &&
              (body.contains('invalid') || body.contains('credentials')));
      if (badCredentials) {
        throw const AccountException(
          'الرقم أو كلمة المرور غير صحيحة. لم يتغيّر شيء.',
        );
      }
      rethrow;
    }
  }

  /// تاريخ انتهاء توكن JWT (بلا تحقق توقيع — القرار للخادم).
  static bool _isExpired(String jwt, {Duration skew = const Duration(seconds: 60)}) {
    final parts = jwt.split('.');
    if (parts.length < 2) return true;
    try {
      final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
      ) as Map<String, Object?>;
      final exp = (payload['exp'] as num?)?.toInt();
      if (exp == null) return true;
      final expiresAt = DateTime.fromMillisecondsSinceEpoch(exp * 1000, isUtc: true);
      return DateTime.now().toUtc().add(skew).isAfter(expiresAt);
    } catch (_) {
      return true;
    }
  }

  /// يفتح المفتاح الرئيسي بالـPIN، ويدعم الأغلفة القديمة (v1 بلا pepper).
  ///
  /// الترتيب: `PIN|pepper` (v2) ثم `PIN` (v1). لا يتغيّر المفتاح الرئيسي،
  /// ولا تُفقد أي بيانات — الغلاف فقط يُرقّى عند أول فتح ناجح.
  Future<Uint8List> openMasterKeyWithPin({
    required WrappedKeySet keys,
    required String pin,
    required String userId,
  }) async {
    for (final candidate in <String>[await unlockPassword(pin), pin]) {
      try {
        return Keyring.openWithPassword(
          keys: keys,
          password: candidate,
          userId: userId,
        );
      } on AeadFailure {
        continue;
      }
    }
    throw const AccountException('الرمز غير صحيح');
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

  // ---------- تسجيل لا يُكرَّر (idempotent) ----------

  /// تسجيل آمن ضد فقدان الردّ.
  ///
  /// 1) يُكتب سجلّ المحاولة **قبل** أي طلب شبكي (بريد + معرّف محاولة).
  /// 2) عند نجاح الردّ: يُسجَّل معرّف المستخدم ثم تُجهَّز المفاتيح والجهاز.
  /// 3) عند انقطاع بلا ردّ: النتيجة **غير معروفة** ⇒ يبقى السجلّ، ويُرفض أي
  ///    «نجاح» مُعلن. المحاولة التالية تتحقق من الحساب بدل إنشائه.
  /// 4) عند ردّ صريح بأن الحساب موجود: استعادة بعد التحقق من الهوية
  ///    (نفس معرّف المستخدم) وفتح حزمته بكلمة المرور نفسها.
  Future<RegistrationResult> registerIdempotent({
    required String email,
    required String password,
    required String deviceName,
    int iterations = Keyring.defaultIterations,
  }) async {
    final database = await db.database;
    // إن كانت هناك محاولة معلّقة لنفس البريد نُكملها بنفس المعرّف، بدل
    // بدء محاولة جديدة تُخفي ما حدث فعلاً على الخادم.
    final pendingBefore = await journal.read(database);
    final sameAttempt = pendingBefore != null &&
        pendingBefore.email == email.toLowerCase().trim();
    await journal.begin(
      database,
      registrationId: sameAttempt ? pendingBefore.registrationId : uuidV4(),
      email: email,
      userId: sameAttempt ? pendingBefore.userId : null,
    );

    final SupabaseSession auth;
    try {
      auth = await rest.signUp(email: email, password: password);
    } on HttpTransportException catch (e) {
      if (e.statusCode == 0) {
        throw const AccountException(
          'لم يصل ردّ من الخادم: قد يكون الحساب أُنشئ. أعد المحاولة — '
          'سيُتحقق من الحساب بدل إنشاء واحد جديد.',
        );
      }
      if (_isAlreadyRegistered(e)) {
        return _resumeRegistration(
          password: password,
          deviceName: deviceName,
          iterations: iterations,
        );
      }
      await journal.clear(database);
      rethrow;
    } catch (_) {
      // أي خطأ نقل آخر (انقطاع مقبس/مهلة) = نتيجة غير معروفة كذلك.
      throw const AccountException(
        'انقطع الاتصال قبل تأكيد التسجيل. أعد المحاولة — '
        'لن يُنشأ حساب ثانٍ.',
      );
    }

    await journal.recordUser(database, auth.userId);
    return _finishRegistration(
      auth: auth,
      password: password,
      deviceName: deviceName,
      iterations: iterations,
      outcome: RegistrationOutcome.created,
    );
  }

  /// استعادة محاولة تسجيل سابقة بدل البدء من الصفر.
  Future<RegistrationResult> _resumeRegistration({
    required String password,
    required String deviceName,
    required int iterations,
  }) async {
    final database = await db.database;
    final pending = await journal.read(database);
    if (pending == null) {
      throw const AccountException(
        'الحساب موجود لكن لا سجلّ محاولة على هذا الجهاز — استخدم «تسجيل الدخول».',
      );
    }

    final SupabaseSession auth;
    try {
      auth = await rest.signIn(email: pending.email, password: password);
    } on HttpTransportException catch (e) {
      if (e.statusCode == 0) {
        throw const AccountException(
          'لا اتصال بالإنترنت — الحساب لم يُمسّ. أعد المحاولة.',
        );
      }
      throw const AccountException(
        'الحساب موجود على الخادم، لكن كلمة المرور لا تفتحه. '
        'استخدم كلمة المرور التي استُخدمت في المحاولة الأولى. لم يُنشأ حساب جديد.',
      );
    }

    // شرط صريح: لا «نجاح» إلا بعد التحقق من هوية الحساب نفسه.
    if (pending.userId != null && pending.userId != auth.userId) {
      throw const AccountException(
        'هوية الحساب لا تطابق المحاولة السابقة — أوقفنا العملية ولم نُنشئ شيئاً.',
      );
    }
    await journal.recordUser(database, auth.userId);

    return _finishRegistration(
      auth: auth,
      password: password,
      deviceName: deviceName,
      iterations: iterations,
      outcome: RegistrationOutcome.recoveredAfterRetry,
    );
  }

  /// يُكمل التجهيز بعد تأكيد الهوية: يعيد استخدام حزمة موجودة إن وُجدت،
  /// وإلا ينشئ واحدة ويرفعها. لا يمسح السجلّ إلا بعد نجاح كل شيء.
  Future<RegistrationResult> _finishRegistration({
    required SupabaseSession auth,
    required String password,
    required String deviceName,
    required int iterations,
    required RegistrationOutcome outcome,
  }) async {
    final database = await db.database;

    final existing = await rest.fetchKeyring(auth);
    final WrappedKeySet keys;
    final Uint8List masterKey;
    final String? recoveryKeyText;
    final bool reused;

    if (existing != null) {
      keys = WrappedKeySet.fromJson(existing);
      try {
        masterKey = Keyring.openWithPassword(
          keys: keys,
          password: password,
          userId: auth.userId,
        );
      } on AeadFailure {
        throw const AccountException(
          'حزمة المفاتيح الموجودة لا تُفتح بكلمة المرور هذه. '
          'استخدم الكلمة نفسها من المحاولة الأولى.',
        );
      }
      recoveryKeyText = null;
      reused = true;
    } else {
      final recovery = Keyring.generateRecoveryKey();
      final created = Keyring.createAccountKeys(
        password: password,
        recoveryKeyText: recovery.$1,
        userId: auth.userId,
        iterations: iterations,
      );
      keys = created.keys;
      masterKey = created.masterKey;
      recoveryKeyText = recovery.$1;
      reused = false;
      await rest.upsertKeyring(session: auth, keyring: keys.toJson());
    }

    final session = await _bindDevice(
      auth: auth,
      masterKey: masterKey,
      deviceName: deviceName,
      keyVersion: keys.keyVersion,
      archived: await _loadArchived(),
    );

    await journal.clear(database);
    return RegistrationResult(
      session: session,
      outcome: outcome,
      recoveryKeyText: recoveryKeyText,
      reusedExistingKeys: reused,
    );
  }

  static bool _isAlreadyRegistered(HttpTransportException e) {
    final text = e.message.toLowerCase();
    return e.statusCode == 422 ||
        text.contains('already') ||
        text.contains('exists');
  }

  /// إصدار مفتاح استرجاع جديد لنفس MK (يُستخدم إن ضاع المفتاح القديم).
  Future<String> issueNewRecoveryKey({
    required AccountSession session,
    required String password,
  }) async {
    final auth = await rest.signIn(email: session.email, password: password);
    if (auth.userId != session.userId) {
      throw const AccountException('هوية الحساب لا تطابق الجلسة — لم يتغيّر شيء.');
    }
    final keys = await _fetchKeys(auth);
    final masterKey = Keyring.openWithPassword(
      keys: keys,
      password: password,
      userId: auth.userId,
    );
    final recovery = Keyring.generateRecoveryKey();
    final rewrapped = Keyring.rewrapRecovery(
      keys: keys,
      masterKey: masterKey,
      recoveryKeyText: recovery.$1,
      userId: auth.userId,
    );
    await rest.upsertKeyring(session: auth, keyring: rewrapped.toJson());
    return recovery.$1;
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
    if (userId == null || userId.isEmpty || secretB64 == null || secretB64.isEmpty) {
      return null;
    }

    final deviceId = await DeviceIdentity.ensure(database);
    final secret = base64Decode(secretB64);
    final email = await log.getState(database, kEmail) ?? '';
    final version = int.tryParse(await log.getState(database, kKeyVersion) ?? '') ?? 1;

    var token = await _openToken(await log.getState(database, kAccessToken) ?? '');
    final refreshToken =
        await _openToken(await log.getState(database, kRefreshToken) ?? '');

    Uint8List? masterKey;
    var confirmedOnline = false;

    // 1) توكن صالح: نجلب غلاف المفتاح من الخادم (المسار الطبيعي).
    if (token.isNotEmpty && !_isExpired(token)) {
      masterKey = await _tryFetchMasterKey(
        userId: userId,
        accessToken: token,
        secret: secret,
        deviceId: deviceId,
      );
      confirmedOnline = masterKey != null;
    }

    // 2) توكن منتهٍ/فشل الجلب: نجديد ثم نعيد المحاولة — يتطلب شبكة.
    if (masterKey == null && refreshToken.isNotEmpty) {
      try {
        final renewed = await rest.refresh(SupabaseSession(
          accessToken: token,
          refreshToken: refreshToken,
          userId: userId,
          email: email,
        ));
        final fetched = await _tryFetchMasterKey(
          userId: userId,
          accessToken: renewed.accessToken,
          secret: secret,
          deviceId: deviceId,
        );
        if (fetched != null) {
          masterKey = fetched;
          confirmedOnline = true;
          token = renewed.accessToken;
          await log.putState(
              database, kAccessToken, await _sealToken(renewed.accessToken));
          await log.putState(
              database, kRefreshToken, await _sealToken(renewed.refreshToken));
        }
      } catch (_) {
        // بلا شبكة أو جلسة ملغاة: نكمل بالنسخة المحلية إن وُجدت.
      }
    }

    // 3) بلا إنترنت: المفتاح المحفوظ محلياً من آخر دخول ناجح على هذا الجهاز.
    masterKey ??= await _openCachedMasterKey(database);
    if (masterKey == null) return null;
    // لم نتأكد من الشبكة: لا نُمرّر توكنًا قديمًا/منتهيًا كأنه صالح. الجلسة
    // تبقى محلية (توكن فارغ) والمزامنة تعرض «بلا إنترنت» وتُعيد المحاولة.
    if (!confirmedOnline) token = '';
    await _cacheMasterKey(database, masterKey);

    return AccountSession(
      userId: userId,
      email: email,
      accessToken: token,
      deviceId: deviceId,
      deviceName: '',
      keyVersion: version,
      masterKey: masterKey,
      archivedKeys: await _loadArchived(),
    );
  }

  Future<Uint8List?> _tryFetchMasterKey({
    required String userId,
    required String accessToken,
    required Uint8List secret,
    required String deviceId,
  }) async {
    try {
      final blob = await rest.fetchDeviceKeyBlob(
        session: SupabaseSession(
          accessToken: accessToken,
          refreshToken: '',
          userId: userId,
          email: '',
        ),
        deviceId: deviceId,
      );
      if (blob == null) return null;
      return Keyring.openForDevice(
        blob: blob,
        deviceSecret: secret,
        userId: userId,
        deviceId: deviceId,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _cacheMasterKey(DatabaseExecutor database, Uint8List key) async {
    final sealed = await _sealToken(base64Encode(key));
    await log.putState(database, kMasterKeyCache, sealed);
  }

  Future<Uint8List?> _openCachedMasterKey(DatabaseExecutor database) async {
    final stored = await log.getState(database, kMasterKeyCache);
    if (stored == null || stored.isEmpty) return null;
    final opened = await _openToken(stored);
    if (opened.isEmpty) return null;
    try {
      final bytes = base64Decode(opened);
      return bytes.length == 32 ? bytes : null;
    } catch (_) {
      return null;
    }
  }

  // ---------- تغيير كلمة المرور ----------

  /// تغيير كلمة مرور الحساب السحابي مع إعادة لفّ **نفس** المفتاح الرئيسي.
  ///
  /// الأمان هنا ليس ترفاً:
  ///  * كلمة المرور الحالية تُتحقَّق فعلياً بتسجيل دخول حقيقي (لا ثقة بالواجهة).
  ///  * المفتاح الرئيسي لا يتغيّر أبداً ⇒ كل عملية مشفّرة سابقاً تبقى مقروءة.
  ///  * غلاف مفتاح الاسترجاع لا يُمَس ⇒ المفتاح القديم يبقى صالحاً.
  ///  * قبل الرفع تُحفظ حزمة المفاتيح القديمة محلياً؛ ولو فشل تغيير الكلمة على
  ///    الخادم بعد الرفع، تُستعاد الحزمة القديمة تلقائياً (تراجع فعلي).
  Future<AccountSession> changePassword({
    required AccountSession session,
    required String currentPassword,
    required String newPassword,
    String deviceName = '',
  }) async {
    if (newPassword == currentPassword) {
      throw const AccountException('كلمة المرور الجديدة مطابقة للحالية');
    }
    if (newPassword.length < 8) {
      throw const AccountException('كلمة المرور الجديدة أقصر من 8 محارف');
    }

    // 1) تحقق حقيقي من الكلمة الحالية + رمز جلسة طازج.
    final auth = await rest.signIn(
      email: session.email,
      password: currentPassword,
    );
    if (auth.userId != session.userId) {
      throw const AccountException('تعذر التحقق من الحساب');
    }

    final keys = await _fetchKeys(auth);
    final opened = Keyring.openWithPassword(
      keys: keys,
      password: currentPassword,
      userId: auth.userId,
    );
    if (!_sameKey(opened, session.masterKey)) {
      throw const AccountException('المفتاح المحلي لا يطابق حزمة الحساب');
    }

    final rewrapped = Keyring.rewrapPassword(
      keys: keys,
      masterKey: session.masterKey,
      password: newPassword,
      userId: auth.userId,
      iterations: keys.iterations,
    );

    final database = await db.database;
    final original = jsonEncode(keys.toJson());
    await log.putState(database, kKeyringBackup, original);

    // 2) ارفع الحزمة الجديدة، ثم غيّر الكلمة على الخادم.
    await rest.upsertKeyring(session: auth, keyring: rewrapped.toJson());
    try {
      await rest.updatePassword(session: auth, password: newPassword);
    } catch (e) {
      // تراجع: أعد الحزمة القديمة كما كانت حتى تبقى الكلمة القديمة صالحة.
      try {
        await rest.upsertKeyring(session: auth, keyring: keys.toJson());
        await log.putState(database, kKeyringBackup, '');
      } catch (_) {
        // بلا شبكة: تبقى النسخة الاحتياطية محلية للاستعادة لاحقاً.
      }
      throw AccountException(
        'لم تتغيّر كلمة المرور (${e.runtimeType}). أُعيدت حزمة المفاتيح كما كانت، '
        'وكلمتك القديمة ما زالت تعمل.',
      );
    }

    await log.putState(database, kKeyringBackup, '');
    await log.putState(database, kKeyVersion, '${rewrapped.keyVersion}');
    await log.putState(database, kAccessToken, await _sealToken(auth.accessToken));
    await log.putState(database, kRefreshToken, await _sealToken(auth.refreshToken));
    await _cacheMasterKey(database, session.masterKey);

    return AccountSession(
      userId: session.userId,
      email: session.email,
      accessToken: auth.accessToken,
      deviceId: session.deviceId,
      deviceName: deviceName.isEmpty ? session.deviceName : deviceName,
      keyVersion: rewrapped.keyVersion,
      masterKey: session.masterKey,
      archivedKeys: session.archivedKeys,
    );
  }

  static bool _sameKey(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  // ---------- قطع الاتصال بالسحابة ----------

  /// يفصل هذا الجهاز عن السحابة **بلا حذف أي بيانات**.
  ///
  /// يُمسح: رموز الجلسة، سرّ الجهاز، معرّف المستخدم السحابي، وسجلّ الأجهزة.
  /// يبقى: كل سجل مالي، وكل عملية معلّقة، والملفات المشفّرة محلياً.
  /// بعدها تصبح المزامنة متوقفة حتى يعيد المستخدم الربط بكلمة المرور.
  /// جلسة الخادم الحالية من الحالة المحلية (بلا فكّ لوغاريتمات إضافية).
  Future<SupabaseSession?> _currentServerSession(DatabaseExecutor database) async {
    final userId = await log.getState(database, kUserId) ?? '';
    final token = await _openToken(await log.getState(database, kAccessToken) ?? '');
    if (userId.isEmpty || token.isEmpty) return null;
    return SupabaseSession(
      accessToken: token,
      refreshToken:
          await _openToken(await log.getState(database, kRefreshToken) ?? ''),
      userId: userId,
      email: await log.getState(database, kEmail) ?? '',
    );
  }

  /// خروج حقيقي: **يُلغي الجلسة على الخادم** ثم يمسح الحالة المحلية.
  ///
  /// [remote] خطأ الشبكة لا يمنع الخروج المحلي (المستخدم يريد الخروج الآن)؛
  /// لا يُمسّ أي مفتاح ولا أي صف مالي.
  Future<void> signOut({bool remote = true}) async {
    final database = await db.database;
    if (remote) {
      final session = await _currentServerSession(database);
      if (session != null) {
        try {
          await rest.logout(session: session);
        } catch (_) {
          // بلا شبكة أو جلسة منتهية: يبقى الخروج المحلي صحيحاً.
        }
      }
    }
    for (final key in <String>[
      kAccessToken,
      kRefreshToken,
      kUserId,
      kEmail,
      kKeyVersion,
      kDeviceSecret,
      kArchivedKeys,
      kWrapperVersion,
      kPhone,
    ]) {
      await log.putState(database, key, '');
    }
  }

  /// يسحب كل الجلسات **الأخرى** على الخادم ويُبقي الجلسة الحالية.
  /// يُستخدم لتنظيف الجلسات القديمة بلا تسجيل خروج ولا أي تغيير في المفاتيح.
  Future<int> logoutOtherSessions() async {
    final database = await db.database;
    final session = await _currentServerSession(database);
    if (session == null) {
      throw const AccountException('لا توجد جلسة سحابية على هذا الجهاز');
    }
    await rest.logout(session: session, scope: 'others');
    return 0;
  }

  /// هل توجد جلسة سحابية دائمة على هذا الجهاز؟
  Future<bool> hasLinkedAccount() async {
    final database = await db.database;
    final userId = await log.getState(database, kUserId) ?? '';
    final secret = await log.getState(database, kDeviceSecret) ?? '';
    return userId.isNotEmpty && secret.isNotEmpty;
  }

  // ---------- رقم الهاتف = هوية الحساب (هاتف + كلمة مرور) ----------

  /// تسجيل حساب جديد برقم الهاتف وكلمة مرور — بلا مفتاح استرجاع للدخول.
  ///
  /// - الهوية: `CloudIdentity.phoneAccountEmail(phone)` (مشتقة من الرقم).
  /// - اعتماد الخادم: كلمة المرور (GoTrue).
  /// - المفتاح الرئيسي: يُولّد هنا ويُغلَّف بكلمة المرور + بمفتاح استرجاع
  ///   احتياطي + بمفتاح الجهاز. الخادم لا يرى المفتاح الرئيسي أبداً.
  ///
  /// إن كان الرقم مرتبطاً بحساب قائم (422 من الخادم) لا يُنشأ حساب ثانٍ.
  Future<({AccountSession session, String recoveryKey})> registerWithPhonePassword({
    required String phone,
    required String password,
    required String deviceName,
    int iterations = Keyring.defaultIterations,
  }) async {
    if (CloudIdentity.phoneDigits(phone).isEmpty) {
      throw const AccountException('رقم الهاتف غير صالح');
    }
    if (password.length < 8) {
      throw const AccountException('كلمة المرور يجب أن تكون 8 أحرف على الأقل');
    }
    final email = CloudIdentity.phoneAccountEmail(phone);

    SupabaseSession auth;
    try {
      auth = await rest.signUp(email: email, password: password);
    } on HttpTransportException catch (e) {
      final body = e.message.toLowerCase();
      final duplicate = (e.statusCode == 422 || e.statusCode == 400) &&
          (body.contains('already') || body.contains('exists'));
      if (!duplicate) {
        if (e.statusCode == 422 || e.statusCode == 400) {
          throw AccountException(
            'تعذّر إنشاء الحساب (${e.statusCode}). تحقّق من كلمة المرور '
            '(8 أحرف على الأقل) وأعد المحاولة. لم يتغيّر شيء.',
          );
        }
        rethrow;
      }
      // الرقم له مستخدم على الخادم: إمّا حساب قائم فعلاً، وإمّا تسجيل سابق
      // انقطع قبل رفع المفاتيح. لا نُنشئ حساباً ثانياً في الحالتين.
      try {
        auth = await rest.signIn(email: email, password: password);
      } on HttpTransportException {
        throw const AccountException(
          'هذا الرقم مرتبط بحساب موجود. سجّل الدخول بكلمة المرور بدل إنشاء حساب جديد.',
        );
      }
      final existing = await rest.fetchKeyring(auth);
      if (existing != null) {
        // حساب مكتمل بمفاتيحه: لا نلمسها إطلاقاً.
        throw const AccountException(
          'هذا الرقم مرتبط بحساب موجود. سجّل الدخول بكلمة المرور بدل إنشاء حساب جديد.',
        );
      }
      // لا مفاتيح بعد ⇒ نكمل التسجيل لنفس المستخدم (بلا أي حساب جديد).
    }

    final recovery = Keyring.generateRecoveryKey();
    final created = Keyring.createAccountKeys(
      password: password,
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

  /// دخول على أي هاتف: رقم + كلمة مرور. لا يحتاج شيئاً من الجهاز القديم.
  ///
  /// يُفتح المفتاح الرئيسي من مغلّفه بكلمة المرور محلياً، فلا يصل الخادم
  /// أي مفتاح ولا كلمة مرور مخزّنة عندنا.
  /// - `preAuth`: جلسة تحقّق مسبق من الشاشة (نفس الرقم/الكلمة). إن كانت TOTP
  ///   مطلوبة فالرمز يُتحقق بهذه الجلسة، وتُستعمل الجلسة **AAL2** العائدة من
  ///   `factors/verify` بدل جلسة AAL1 — فلا يبقى إلا نداء `token` واحد.
  Future<AccountSession> loginWithPhonePassword({
    required String phone,
    required String password,
    required String deviceName,
    String? totpCode,
    String? totpRecoveryKey,
    SupabaseSession? preAuth,
  }) async {
    if (CloudIdentity.phoneDigits(phone).isEmpty) {
      throw const AccountException('رقم الهاتف غير صالح');
    }
    final email = CloudIdentity.phoneAccountEmail(phone);

    SupabaseSession auth;
    if (_sameIdentity(preAuth, email)) {
      auth = preAuth!;
    } else {
      auth = await _signInWithPhonePasswordOrThrow(
        email: email,
        password: password,
      );
    }

    final database = await db.database;

    // 1) بوابة التحقق الثنائي **قبل** أي مفتاح أو بيانات.
    final factors = await verifiedTotpFactors(auth);
    var recoveryUsed = false;
    if (factors.isNotEmpty && !await _totpTrusted(database, factors)) {
      final code = (totpCode ?? '').trim();
      final recovery = (totpRecoveryKey ?? '').trim();
      if (code.isNotEmpty) {
        auth = await _verifyTotpOrThrow(auth, factors.first['id'] as String, code);
      } else if (recovery.isEmpty) {
        throw TotpRequiredException(factors.first['id'] as String);
      } else {
        recoveryUsed = true; // يُتحقق منه بعد فتح المفاتيح أدناه
      }
    }

    final keys = await _fetchKeys(auth);
    final Uint8List masterKey;
    try {
      masterKey = Keyring.openWithPassword(
        keys: keys,
        password: password,
        userId: auth.userId,
      );
    } on AeadFailure {
      throw const AccountException(
        'تعذّر فتح مفاتيحك بكلمة المرور هذه. البيانات لم تُمسّ.',
      );
    }

    // 2) مسار الطوارئ (فقدان تطبيق المصادقة): مفتاح الاستعادة يجب أن يفتح
    //    المفتاح الرئيسي نفسه — وإلا فلا تجاوز إطلاقاً.
    if (recoveryUsed) {
      Uint8List byRecovery;
      try {
        byRecovery = Keyring.openWithRecovery(
          keys: keys,
          recoveryKeyText: (totpRecoveryKey ?? '').trim(),
          userId: auth.userId,
        );
      } on AeadFailure {
        throw const AccountException(
          'مفتاح الاستعادة غير صحيح. لم يتغيّر شيء ولم يُفتح الحساب.',
        );
      }
      if (!_sameBytes(byRecovery, masterKey)) {
        throw const AccountException(
          'مفتاح الاستعادة لا يطابق مفاتيح هذا الحساب. لم يتغيّر شيء.',
        );
      }
    }

    await log.putState(database, kPhone, CloudIdentity.phoneDigits(phone));

    final session = await _bindDevice(
      auth: auth,
      masterKey: masterKey,
      deviceName: deviceName,
      keyVersion: keys.keyVersion,
      archived: await _loadArchived(),
    );
    if (factors.isNotEmpty) {
      await _markTotpTrusted(database, factors);
    }
    return session;
  }

  // ---------- التحقق الثنائي TOTP (اختياري) ----------

  /// عدّاد الرموز السابقة المقبول (GoTrue يسمح بانحراف ±1 عادةً) — لا يخصّنا.
  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  SupabaseSession _raw(AccountSession session) => SupabaseSession(
        accessToken: session.accessToken,
        refreshToken: '',
        userId: session.userId,
        email: session.email,
      );

  static String _totpSignature(List<Map<String, Object?>> factors) {
    final ids = factors
        .map((f) => '${f['id'] ?? ''}')
        .where((s) => s.isNotEmpty)
        .toList()
      ..sort();
    return ids.join(',');
  }

  Future<bool> _totpTrusted(
    DatabaseExecutor database,
    List<Map<String, Object?>> factors,
  ) async {
    if (factors.isEmpty) return true;
    final saved = await log.getState(database, kTotpTrusted);
    return saved != null && saved == _totpSignature(factors);
  }

  Future<void> _markTotpTrusted(
    DatabaseExecutor database,
    List<Map<String, Object?>> factors,
  ) async {
    if (factors.isEmpty) return;
    await log.putState(database, kTotpTrusted, _totpSignature(factors));
  }

  /// عوامل TOTP المؤكدة على الحساب — من الخادم، لا من تخمين محلي.
  Future<List<Map<String, Object?>>> verifiedTotpFactors(
      SupabaseSession session) async {
    final user = await rest.fetchUser(session: session);
    final raw = (user['factors'] as List?) ?? const <Object?>[];
    return raw
        .whereType<Map>()
        .map((m) => m.cast<String, Object?>())
        .where((f) => f['factor_type'] == 'totp' && f['status'] == 'verified')
        .toList(growable: false);
  }

  /// هل جهازنا موثوق للعوامل الحالية؟ (بعد تحقق ناجح سابق — لا سؤال عند الفتح)
  Future<bool> totpTrustedOnThisDevice(List<Map<String, Object?>> factors) async {
    final database = await db.database;
    return _totpTrusted(database, factors);
  }

  Future<SupabaseSession> _verifyTotpOrThrow(
    SupabaseSession session,
    String factorId,
    String code,
  ) async {
    final trimmed = code.trim();
    if (trimmed.length < 6) {
      throw const AccountException('الرمز يجب أن يكون 6 أرقام. لم يتغيّر شيء.');
    }
    try {
      return await rest.verifyTotp(
        session: session,
        factorId: factorId,
        code: trimmed,
      );
    } on HttpTransportException catch (e) {
      if (e.statusCode == 400 ||
          e.statusCode == 401 ||
          e.statusCode == 422 ||
          e.statusCode == 403) {
        throw const AccountException(
          'الرمز غير صحيح أو انتهت صلاحيته. لم يتغيّر شيء.',
        );
      }
      rethrow;
    }
  }

  /// يبدأ تفعيل TOTP ويعيد المفتاح السري ورابط `otpauth://` لتوليد QR محلياً.
  Future<TotpEnrollment> enrollTotp(
    AccountSession session, {
    String friendlyName = 'Hesabati',
  }) async {
    final result = await rest.enrollTotp(
      session: _raw(session),
      friendlyName: friendlyName,
    );
    final totp = (result['totp'] as Map?)?.cast<String, Object?>() ??
        const <String, Object?>{};
    final factorId = '${result['id'] ?? ''}';
    final secret = '${totp['secret'] ?? ''}';
    var uri = '${totp['uri'] ?? ''}';
    if (factorId.isEmpty || secret.isEmpty) {
      throw const AccountException(
        'تعذّر بدء تفعيل التحقق الثنائي. لم يتغيّر شيء.',
      );
    }
    if (uri.isEmpty) {
      uri = 'otpauth://totp/Hesabati:${session.email}'
          '?secret=$secret&issuer=Hesabati&algorithm=SHA1&digits=6&period=30';
    }
    return TotpEnrollment(factorId: factorId, secret: secret, uri: uri);
  }

  /// يؤكّد أول رمز: يرفع الجلسة إلى AAL2 ويعتبر هذا الجهاز موثوقاً.
  Future<AccountSession> confirmTotp(
    AccountSession session, {
    required String factorId,
    required String code,
  }) async {
    final upgraded = await _verifyTotpOrThrow(_raw(session), factorId, code);
    final database = await db.database;
    await log.putState(database, kAccessToken, await _sealToken(upgraded.accessToken));
    await log.putState(database, kRefreshToken, await _sealToken(upgraded.refreshToken));
    await _markTotpTrusted(database, await verifiedTotpFactors(upgraded));
    return AccountSession(
      userId: session.userId,
      email: session.email,
      accessToken: upgraded.accessToken,
      deviceId: session.deviceId,
      deviceName: session.deviceName,
      keyVersion: session.keyVersion,
      masterKey: session.masterKey,
      archivedKeys: session.archivedKeys,
    );
  }

  /// يعطّل TOTP بعد التحقق من رمز صحيح (الإزالة تتطلب AAL2 على الخادم).
  Future<AccountSession> disableTotp(
    AccountSession session, {
    required String code,
  }) async {
    final raw = _raw(session);
    final factors = await verifiedTotpFactors(raw);
    if (factors.isEmpty) {
      throw const AccountException('لا يوجد تحقق ثنائي مفعّل على هذا الحساب.');
    }
    final upgraded = await _verifyTotpOrThrow(raw, factors.first['id'] as String, code);
    for (final factor in factors) {
      final id = '${factor['id'] ?? ''}';
      if (id.isNotEmpty) {
        await rest.unenrollFactor(session: upgraded, factorId: id);
      }
    }
    final database = await db.database;
    await log.putState(database, kAccessToken, await _sealToken(upgraded.accessToken));
    await log.putState(database, kRefreshToken, await _sealToken(upgraded.refreshToken));
    await log.putState(database, kTotpTrusted, '');
    return AccountSession(
      userId: session.userId,
      email: session.email,
      accessToken: upgraded.accessToken,
      deviceId: session.deviceId,
      deviceName: session.deviceName,
      keyVersion: session.keyVersion,
      masterKey: session.masterKey,
      archivedKeys: session.archivedKeys,
    );
  }

  // ---------- الهوية بالبريد الإلكتروني (الواجهة المبسّطة) ----------

  /// إنشاء حساب بالبريد: signUp على GoTrue، ثم مفتاح رئيسي يُلفّ بكلمة المرور
  /// + مفتاح استرداد (يُعرض مرة واحدة) + سرّ الجهاز. لا شيء يُخزَّن مكشوفاً.
  ///
  /// إن كان المشروع يطلب تأكيد البريد يُعاد `session == null` مع
  /// `needsEmailConfirmation == true` — لا يُنشأ مفتاح قبل تأكيد الملكية.
  Future<({AccountSession? session, bool needsEmailConfirmation, String? recoveryKey})>
      registerWithEmailPassword({
    required String email,
    required String password,
    required String fullName,
    required String deviceName,
    int iterations = Keyring.defaultIterations,
    String? emailRedirectTo,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    if (!cleanEmail.contains('@') || cleanEmail.length < 5) {
      throw const AccountException('بريد إلكتروني غير صالح');
    }
    if (password.length < 8) {
      throw const AccountException('الكود السري 8 أحرف على الأقل');
    }

    SupabaseSession auth;
    try {
      auth = await rest.signUp(
        email: cleanEmail,
        password: password,
        fullName: fullName,
        // عند تفعيل «تأكيد البريد» يعود الرابط إلى التطبيق لا إلى صفحة ويب.
        emailRedirectTo: emailRedirectTo,
      );
    } on HttpTransportException catch (e) {
      // نعرض رمز GoTrue الحقيقي بدل رسالة عامة.
      throw AccountException('فشل إنشاء الحساب — ${friendlyAuthError(e)}');
    }

    if (auth.accessToken.isEmpty) {
      // المشروع يطلب تأكيد البريد: لا مفتاح ولا بيانات قبل التأكيد.
      return (session: null, needsEmailConfirmation: true, recoveryKey: null);
    }

    final recovery = Keyring.generateRecoveryKey();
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
      archived: await _loadArchived(),
    );
    return (
      session: session,
      needsEmailConfirmation: false,
      recoveryKey: recovery.$1,
    );
  }

  /// دخول بالبريد + الكود السري عبر `grant_type=password` فقط.
  ///
  /// - **لا** Magic Link ولا OTP في الدخول: البريد يُستخدم للتأكيد/الاسترجاع فقط.
  /// - إن كان الحساب قد أُنشئ مع «تأكيد البريد» فلم تُنشأ مفاتيح عند التسجيل؛
  ///   تُنشأ هنا عند **أول** دخول ناجح بعد التأكيد، ويُعاد مفتاح الاسترداد مرة واحدة.
  /// - فشل أي خطوة يُعرض برمز GoTrue الحقيقي، ولا يُلمس أي شيء آخر.
  /// - `preAuth`: جلسة تحقّق مسبق حصل عليها المستدعي بنفس البريد/الكلمة.
  ///   إعادة استخدامها تُلغي الجلسة الثانية اليتيمة التي كان كل دخول يولّدها
  ///   (نداء `token` واحد لكل دخول بدل اثنين). لا تُستخدم إن كانت لهوية أخرى.
  Future<AccountSession> loginWithEmailPassword({
    required String email,
    required String password,
    required String deviceName,
    int iterations = Keyring.defaultIterations,
    SupabaseSession? preAuth,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    final SupabaseSession auth;
    if (_sameIdentity(preAuth, cleanEmail)) {
      auth = preAuth!;
    } else {
      auth = await _signInWithEmailOrThrow(cleanEmail, password);
    }

    Map<String, Object?>? keysJson;
    try {
      keysJson = await rest.fetchKeyring(auth);
    } on HttpTransportException catch (e) {
      throw AccountException(
        'تعذّر جلب مفاتيح حسابك — ${friendlyAuthError(e)}',
      );
    }

    final database = await db.database;
    await log.putState(database, kEmail, auth.email);

    if (keysJson == null) {
      // حساب جديد أُكِّد بريده للتوّ: لا مفاتيح ⇒ لا بيانات سابقة تُفقد.
      final recovery = Keyring.generateRecoveryKey();
      final created = Keyring.createAccountKeys(
        password: password,
        recoveryKeyText: recovery.$1,
        userId: auth.userId,
        iterations: iterations,
      );
      try {
        await rest.upsertKeyring(
          session: auth,
          keyring: created.keys.toJson(),
        );
      } on HttpTransportException catch (e) {
        throw AccountException(
          'تعذّر تهيئة مفاتيح حسابك — ${friendlyAuthError(e)}',
        );
      }
      final bound = await _bindDeviceOrExplain(
        auth: auth,
        masterKey: created.masterKey,
        deviceName: deviceName,
        keyVersion: created.keys.keyVersion,
        archived: await _loadArchived(),
      );
      return AccountSession(
        userId: bound.userId,
        email: bound.email,
        accessToken: bound.accessToken,
        deviceId: bound.deviceId,
        deviceName: bound.deviceName,
        keyVersion: bound.keyVersion,
        masterKey: bound.masterKey,
        archivedKeys: bound.archivedKeys,
        freshRecoveryKey: recovery.$1,
      );
    }

    final keys = WrappedKeySet.fromJson(keysJson);
    final Uint8List masterKey;
    try {
      masterKey = Keyring.openWithPassword(
        keys: keys,
        password: password,
        userId: auth.userId,
      );
    } on AeadFailure {
      throw const AccountException(
        'فتحنا الحساب لكن مفاتيحك ملفوفة بكود سري مختلف. استخدم «نسيت '
        'الكود السري؟» لاختيار كود جديد مع الحفاظ على نفس المفتاح. '
        'البيانات لم تُمسّ.',
      );
    }

    return _bindDeviceOrExplain(
      auth: auth,
      masterKey: masterKey,
      deviceName: deviceName,
      keyVersion: keys.keyVersion,
      archived: await _loadArchived(),
    );
  }

  /// ربط الجهاز مع رسالة خطأ تحمل رمز الخادم الحقيقي.
  Future<AccountSession> _bindDeviceOrExplain({
    required SupabaseSession auth,
    required Uint8List masterKey,
    required String deviceName,
    required int keyVersion,
    required Map<int, Uint8List> archived,
  }) async {
    try {
      return await _bindDevice(
        auth: auth,
        masterKey: masterKey,
        deviceName: deviceName,
        keyVersion: keyVersion,
        archived: archived,
      );
    } on HttpTransportException catch (e) {
      throw AccountException(
        'تعذّر ربط هذا الجهاز بالحساب — ${friendlyAuthError(e)}',
      );
    }
  }

  /// صفحة التسليم على HTTPS: المتصفح يسلّمها للتطبيق (intent filter https)،
  /// وإن عُرضت في المتصفح فهي تنقل فوراً إلى المخطط المخصّص.
  String get _recoveryRedirectUri => RecoveryRedirect.appLinkUri;

  /// يرسل رسالة استرجاع الكود السري (قالب «Reset password») مع رابط يعود
  /// إلى التطبيق عبر Deep Link. لا OTP رقمي ولا Magic Link.
  Future<void> requestPasswordResetLink(String email) async {
    final cleanEmail = email.trim().toLowerCase();
    if (!cleanEmail.contains('@')) {
      throw const AccountException('بريد إلكتروني غير صالح');
    }
    try {
      await rest.sendPasswordRecovery(
        email: cleanEmail,
        redirectTo: _recoveryRedirectUri,
      );
    } on HttpTransportException catch (e) {
      throw AccountException('تعذّر إرسال رسالة الاسترجاع — ${friendlyAuthError(e)}');
    }
  }

  /// يكمّل الاسترجاع بعد أن فتح المستخدم رابط البريد: يعيّن كوداً سرياً جديداً.
  ///
  /// لا يُطلب أي مفتاح استرداد في هذه الشاشة، ولا يُنشأ مفتاح جديد:
  /// 1. نجلب حزمة المفاتيح — **إن لم توجد، نتوقف** (لا إنشاء مفاتيح).
  /// 2. نفتح المفتاح الرئيسي بغلاف **هذا الجهاز** فقط (سرّ الجهاز محفوظ داخل
  ///    قاعدة مشفّرة بمفتاح Android Keystore). فشل الفتح ⇒ توقف كامل:
  ///    لا تغيير في الكود ولا في أي مفتاح ولا في أي بيان.
  /// 3. نلفّ **نفس** المفتاح الرئيسي بالكود الجديد ونرفعه (بنسخة تراجع محلية).
  /// 4. نغيّر الكلمة على الخادم؛ وأي فشل يعيد الحزمة القديمة.
  /// 5. نربط الجهاز ونعيد جلسة كاملة — نفس `user_id` ونفس `masterKey`.
  ///
  /// كل ما يُكتب في قاعدة الحساب هنا هو حقلان في جدول `app_state`
  /// (`kKeyringBackup` المؤقت و`kEmail`) — لا صف واحد من بيانات المحل/البيت/
  /// البنك/المدخرات يُحذف أو يُعدَّل أو يُصفَّر.
  Future<AccountSession> completeRecoveryWithSession({
    required SupabaseSession auth,
    required String newPassword,
    required String deviceName,
    RecoveryUnlock unlock = const RecoveryUnlock.device(),
  }) async {
    if (newPassword.length < 8) {
      throw const AccountException('الكود السري الجديد 8 أحرف على الأقل');
    }

    final database = await db.database;

    // 0) بصمة البيانات قبل أي خطوة — للمقارنة الصارمة في النهاية.
    final before = await _dataFingerprint(database);

    // 1) حزمة المفاتيح: موجودة أم لا. لا نُنشئ مفاتيح في مسار الاسترجاع.
    Map<String, Object?>? keysJson;
    try {
      keysJson = await rest.fetchKeyring(auth);
    } on HttpTransportException catch (e) {
      throw AccountException('تعذّر جلب مفاتيح الحساب — ${friendlyAuthError(e)}. لم يتغيّر شيء.');
    }
    if (keysJson == null) {
      throw const AccountException(
        'هذا الحساب لا يملك مفاتيح تشفير على الخادم بعد. لم يتغيّر شيء. '
        'سجّل الدخول من التطبيق بكودك الحالي لتجهيز المفاتيح.',
      );
    }
    final keys = WrappedKeySet.fromJson(keysJson);

    // 2) الفتح بغلاف هذا الجهاز — قبل أي تعديل.
    final masterKey = await _unlockMasterKey(auth: auth, keys: keys, unlock: unlock);

    // 3) نفس المفتاح الرئيسي، مغلفاً بالكود الجديد.
    final rewrapped = Keyring.rewrapPassword(
      keys: keys,
      masterKey: masterKey,
      password: newPassword,
      userId: auth.userId,
      iterations: keys.iterations,
    );
    await log.putState(database, kKeyringBackup, jsonEncode(keys.toJson()));
    try {
      await rest.upsertKeyring(session: auth, keyring: rewrapped.toJson());
    } on HttpTransportException catch (e) {
      await log.putState(database, kKeyringBackup, '');
      throw AccountException(
        'تعذّر رفع الحزمة الجديدة — ${friendlyAuthError(e)}. لم يتغيّر شيء.',
      );
    }

    // 4) تغيير الكلمة على الخادم، مع تراجع كامل عند الفشل.
    try {
      await rest.updatePassword(session: auth, password: newPassword);
    } catch (e) {
      try {
        await rest.upsertKeyring(session: auth, keyring: keys.toJson());
      } catch (_) {
        // تعذّر التراجع — النسخة الاحتياطية المحلية للحزمة القديمة باقية.
      }
      await log.putState(database, kKeyringBackup, '');
      throw AccountException(
        'لم تتغيّر كلمة المرور. أُعيدت حزمة المفاتيح كما كانت، وبياناتك لم تُمسّ.',
      );
    }
    await log.putState(database, kKeyringBackup, '');
    await log.putState(database, kEmail, auth.email);

    final session = await _bindDeviceOrExplain(
      auth: auth,
      masterKey: masterKey,
      deviceName: deviceName,
      keyVersion: rewrapped.keyVersion,
      archived: await _loadArchived(),
    );

    // 5) تحقّق صريح: البيانات المحلية كما كانت بالضبط.
    final after = await _dataFingerprint(database);
    if (after != before) {
      throw AccountException(
        'تغيّر عدد صفوف بياناتك بعد التغيير ($before ← $after). كودك تغيّر على '
        'الخادم، لكننا أوقفنا أي عمل إضافي. لا تحذف التطبيق — أبلغنا فوراً.',
      );
    }

    return session;
  }

  /// بصمة عدد الصفوف في كل جداول بيانات المستخدم (بلا أي قيم خاصة).
  ///
  /// `_sync_state` مستثناة: هذه الخدمة نفسها تكتب فيها حقلين داخليين
  /// (نسخة تراجع الحزمة + بريد الحساب) — ليست بيانات المستخدم.
  Future<String> _dataFingerprint(DatabaseExecutor database) async {
    const tables = <String>[
      'shop_days',
      'shop_expenses',
      'shop_goods',
      'home_income',
      'home_expenses',
      'home_purchases',
      'home_goods',
      'transfers',
      'openings',
      'audit_log',
      'money_shadow',
      '_ops',
      '_history',
    ];
    final buffer = StringBuffer();
    for (final table in tables) {
      try {
        final rows = await database.rawQuery('SELECT COUNT(*) AS c FROM $table');
        buffer.write('$table=${rows.first['c']};');
      } catch (_) {
        // جدول غير موجود في هذا الإصدار — يُتجاهل.
      }
    }
    return buffer.toString();
  }

  /// يفتح المفتاح الرئيسي بغلاف الجهاز إن كان هذا الجهاز قد استخدمه سابقاً.
  /// يفتح المفتاح الرئيسي بالمادة المطلوبة، ويرمي رمزاً واضحاً عند الفشل.
  ///
  /// لا يُنشئ مفتاحاً ولا يعدّل أي صف: كل الفروع تقرأ فقط.
  Future<Uint8List> _unlockMasterKey({
    required SupabaseSession auth,
    required WrappedKeySet keys,
    required RecoveryUnlock unlock,
  }) async {
    switch (unlock.kind) {
      case RecoveryUnlockKind.device:
        final attempt = await _tryOpenWithThisDevice(auth);
        if (attempt.key != null) return attempt.key!;
        throw RecoveryUnlockException(
          attempt.code,
          _unlockMessage(attempt.code),
        );

      case RecoveryUnlockKind.oldPassword:
        try {
          return Keyring.openWithPassword(
            keys: keys,
            password: unlock.secret,
            userId: auth.userId,
          );
        } on AeadFailure {
          throw const RecoveryUnlockException(
            RecoveryUnlockCode.oldCodeWrong,
            'الكود السري القديم غير صحيح. لم يتغيّر كودك ولم يُمسّ أي بيان. '
            'جرّب كوداً آخر، أو استخدم مفتاح الاسترجاع.',
          );
        }

      case RecoveryUnlockKind.recoveryKey:
        if (Keyring.parseRecoveryKey(unlock.secret) == null) {
          throw const RecoveryUnlockException(
            RecoveryUnlockCode.recoveryKeyInvalid,
            'نص مفتاح الاسترجاع غير صالح (طوله أو صيغته). لم يتغيّر شيء.',
          );
        }
        try {
          return Keyring.openWithRecovery(
            keys: keys,
            recoveryKeyText: unlock.secret,
            userId: auth.userId,
          );
        } on AeadFailure {
          throw const RecoveryUnlockException(
            RecoveryUnlockCode.recoveryKeyWrong,
            'مفتاح الاسترجاع لا يفتح حزمة هذا الحساب. لم يتغيّر شيء.',
          );
        }
    }
  }

  /// رسالة عربية لكل رمز — تقول دائماً إن شيئاً لم يتغيّر.
  String _unlockMessage(String code) {
    switch (code) {
      case RecoveryUnlockCode.deviceSecretAbsent:
        return 'DEV1 — هذا التثبيت لا يحمل سرّ الجهاز الأصلي (حُذف التطبيق أو '
            'أُعيد تثبيته)، لذلك لا يمكن فتح مفتاحك تلقائياً. لم يتغيّر كودك '
            'ولم يُمسّ أي بيان. افتح «خيارات متقدمة» وأدخل الكود القديم أو '
            'مفتاح الاسترجاع.';
      case RecoveryUnlockCode.deviceBlobMissing:
        return 'DEV2 — لا يوجد على الخادم غلاف مفتاح لهذا التثبيت. لم يتغيّر '
            'كودك ولم يُمسّ أي بيان. استخدم «خيارات متقدمة»: الكود القديم أو '
            'مفتاح الاسترجاع.';
      case RecoveryUnlockCode.deviceUnwrapFailed:
        return 'DEV3 — غلاف الجهاز موجود لكنه لا يطابق سرّ هذا التثبيت. لم '
            'يتغيّر كودك ولم يُمسّ أي بيان. استخدم «خيارات متقدمة».';
      case RecoveryUnlockCode.deviceNetwork:
        return 'DEV4 — تعذّر جلب غلاف الجهاز من الخادم (شبكة أو صلاحية). لم '
            'يتغيّر شيء. تحقّق من الاتصال وأعد المحاولة.';
      default:
        return 'تعذّر فتح مفتاح التشفير ($code). لم يتغيّر كودك ولم يُمسّ أي بيان.';
    }
  }

  /// يحاول فتح غلاف هذا الجهاز ويعيد السبب الدقيق بدل ابتلاعه.
  ///
  /// `createSecret = false`: لا يجوز توليد سرّ جهاز جديد داخل مسار الاسترجاع،
  /// لأن السرّ الجديد لا يفتح غلافاً قديماً — كان ذلك يولّد فشلاً غامضاً.
  Future<({Uint8List? key, String code})> _tryOpenWithThisDevice(
    SupabaseSession auth,
  ) async {
    final DatabaseExecutor database;
    final String deviceId;
    final Uint8List secret;
    try {
      database = await db.database;
      deviceId = await DeviceIdentity.ensure(database);
      final stored = await _deviceSecretOrNull(database);
      if (stored == null) {
        return (key: null, code: RecoveryUnlockCode.deviceSecretAbsent);
      }
      secret = stored;
    } catch (_) {
      return (key: null, code: RecoveryUnlockCode.deviceSecretAbsent);
    }

    final String? blob;
    try {
      blob = await rest.fetchDeviceKeyBlob(session: auth, deviceId: deviceId);
    } on HttpTransportException {
      return (key: null, code: RecoveryUnlockCode.deviceNetwork);
    } catch (_) {
      return (key: null, code: RecoveryUnlockCode.deviceNetwork);
    }
    if (blob == null) {
      return (key: null, code: RecoveryUnlockCode.deviceBlobMissing);
    }
    try {
      return (
        key: Keyring.openForDevice(
          blob: blob,
          deviceSecret: secret,
          userId: auth.userId,
          deviceId: deviceId,
        ),
        code: RecoveryUnlockCode.ok,
      );
    } on AeadFailure {
      return (key: null, code: RecoveryUnlockCode.deviceUnwrapFailed);
    } catch (_) {
      return (key: null, code: RecoveryUnlockCode.deviceUnwrapFailed);
    }
  }

  /// السرّ المخزَّن فقط — بلا توليد. `null` إن لم يوجد.
  Future<Uint8List?> _deviceSecretOrNull(DatabaseExecutor database) async {
    final stored = await log.getState(database, kDeviceSecret);
    if (stored == null || stored.isEmpty) return null;
    try {
      return base64Decode(stored);
    } catch (_) {
      return null;
    }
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
    final email = CloudIdentity.loginEmail(phone, recovery.$1);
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

    final email = CloudIdentity.loginEmail(phone, recoveryKeyText);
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
    await log.putState(database, kRefreshToken, await _sealToken(auth.refreshToken));
    await _cacheMasterKey(database, masterKey);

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
