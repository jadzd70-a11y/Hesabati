import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' as sqlcipher;

import 'app_database.dart';
import 'encrypted_open.dart';
import 'ownership_proof.dart';
import 'local_diagnostics.dart';
import 'security_policy.dart';

/// حساب محلي معزول — كل مستخدم قاعدة بياناته الخاصة على نفس الجهاز
class HesabatiAccount {
  final int id;
  final String name;
  final String phone;
  const HesabatiAccount({required this.id, required this.name, required this.phone});
}

enum AuthErrorCode {
  nameRequired,
  invalidPhone,
  phoneTaken,
  pinTooShort,
  notFound,
  wrongPin,
  locked,
  generic,
  /// حساب قديم لا يمكن التحقق من رمزه محلياً — يتطلب إثبات ملكية خارجياً.
  legacyAccountLocked,
}

/// حالة أمان الحساب كما تُعرض في واجهة الاستعادة.
enum AccountSecurityState { unknown, healthy, legacyNeedsProof, locked }

/// نتيجة محاولة استلام حساب قديم بإثبات الملكية.
enum ClaimStatus { ok, notFound, notLegacy, expired, invalidProof, proofUsed, pinTooShort, generic }

class ClaimResult {
  final ClaimStatus status;
  const ClaimResult(this.status);
  bool get ok => status == ClaimStatus.ok;
}

/// استثناء داخلي فقط لضمان استهلاك كود إثبات الملكية مرة واحدة داخل نفس المعاملة.
class _ProofAlreadyUsed implements Exception {
  const _ProofAlreadyUsed();
}

class AuthResult {
  final bool ok;
  final HesabatiAccount? account;
  final AuthErrorCode? errorCode;
  const AuthResult._(this.ok, this.account, this.errorCode);
  factory AuthResult.ok(HesabatiAccount account) => AuthResult._(true, account, null);
  factory AuthResult.error(AuthErrorCode code) => AuthResult._(false, null, code);
}

/// المصادقة المحلية — PBKDF2-HMAC-SHA256، جلسة مذكورة، قفل بعد 5 محاولات
class AuthRepository {
  final String dir;
  Database? _db;
  Future<Database>? _opening;

  /// ساعة قابلة للحقن — تسمح باختبار سياسة القفل زمنياً دون انتظار حقيقي.
  final DateTime Function() _now;

  /// الحساب المفتوح **في هذه الجلسة التشغيلية فقط** (ذاكرة العملية، لا قاعدة البيانات).
  /// وجود صف `session` في القاعدة ليس دليلاً كافياً لفتح الدفتر.
  HesabatiAccount? _activeAccount;

  /// المفتاح العام للتحقق من أكواد استلام الحسابات (Ed25519).
  /// قابل للتجاوز في الاختبارات فقط؛ التطبيق يستعمل المفتاح المضمَّن.
  final List<int> _claimPublicKey;

  /// مفتاح تشفير قواعد الجهاز (من Keystore). `null` ⇒ صريحة (اختبارات/سطح مكتب).
  final String? dbPassword;

  AuthRepository(
    this.dir, {
    DateTime Function()? clock,
    List<int>? claimPublicKey,
    this.dbPassword,
  })  : _now = clock ?? DateTime.now,
        _claimPublicKey = claimPublicKey ?? OwnershipProof.defaultPublicKey();

  static const int _iterations = 100000;
  static const int _saltBytes = 16;
  static const int _dkLen = 32;

  String get accountsPath => p.join(dir, 'hesabati_accounts.db');
  String get legacyPath => p.join(dir, 'hesabati.db');
  String ledgerPathFor(int userId) => p.join(dir, 'hesabati_user_$userId.db');

  Future<Database> get _database async {
    final existing = _db;
    if (existing != null) return existing;
    return _opening ??= _open();
  }

  Future<Database> _open() async {
    await Directory(dir).create(recursive: true);
    // قاعدة الحسابات تحمل الاسم والهاتف وبصمة الـPIN وربط السحابة ⇒ تُشفَّر
    // بنفس سياسة دفتر الحسابات، وبنسخة استرداد إن فشل الترحيل.
    final outcome = await EncryptedOpen.open(
      path: accountsPath,
      password: dbPassword,
      openPlainLive: () => openDatabase(
        accountsPath,
        version: 1,
        onCreate: (db, version) => _ensureSchema(db),
        onOpen: (db) => _ensureSchema(db),
      ),
      openCipherLive: (password) => sqlcipher.openDatabase(
        accountsPath,
        password: password,
        version: 1,
        onCreate: (db, version) => _ensureSchema(db),
        onOpen: (db) => _ensureSchema(db),
      ),
      rawOpen: (path, password) => password == null
          ? openDatabase(path)
          : sqlcipher.openDatabase(path, password: password),
    );
    _db = outcome.db;
    return outcome.db;
  }

  Future<void> _ensureSchema(Database db) async {
    await db.execute('''CREATE TABLE IF NOT EXISTS accounts (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      name TEXT NOT NULL,
      phone TEXT NOT NULL UNIQUE,
      pin_hash TEXT NOT NULL,
      salt TEXT NOT NULL,
      fail_count INTEGER NOT NULL DEFAULT 0,
      locked_until TEXT,
      created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS session (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      user_id INTEGER NOT NULL,
      created_at TEXT NOT NULL
    )''');
    await db.execute('''CREATE TABLE IF NOT EXISTS meta (
      key TEXT PRIMARY KEY,
      value TEXT
    )''');

    // ربط الحساب المحلي بالحساب السحابي — أعمدة إضافية فقط (ترقية آمنة).
    for (final ddl in <String>[
      'ALTER TABLE accounts ADD COLUMN cloud_user_id TEXT',
      'ALTER TABLE accounts ADD COLUMN cloud_login_email TEXT',
      'ALTER TABLE accounts ADD COLUMN wrapper_version INTEGER NOT NULL DEFAULT 1',
      'ALTER TABLE accounts ADD COLUMN email TEXT',
    ]) {
      try {
        await db.execute(ddl);
      } on DatabaseException {
        // العمود موجود من ترقية سابقة.
      }
    }
  }


  // ---------- ربط الحساب المحلي بالسحابي ----------

  /// يحفظ معرّف الحساب السحابي المرتبط بهذا الحساب المحلي.
  /// لا يُخزَّن أي مفتاح أو كلمة مرور هنا.
  Future<void> bindCloudLink({
    required int accountId,
    required String cloudUserId,
    required String cloudLoginEmail,
    int wrapperVersion = 1,
  }) async {
    final db = await _database;
    await db.update(
      'accounts',
      <String, Object?>{
        'cloud_user_id': cloudUserId,
        'cloud_login_email': cloudLoginEmail,
        'wrapper_version': wrapperVersion,
      },
      where: 'id = ?',
      whereArgs: <Object?>[accountId],
    );
  }

  /// قراءة الربط السحابي لحساب محلي (أو `null` إن لم يُربط بعد).
  Future<Map<String, Object?>?> cloudLink(int accountId) async {
    final db = await _database;
    final rows = await db.query(
      'accounts',
      columns: <String>['cloud_user_id', 'cloud_login_email', 'wrapper_version'],
      where: 'id = ?',
      whereArgs: <Object?>[accountId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first;
  }

  /// حساب محلي بهوية بريد إلكتروني (الحساب السحابي الجديد).
  ///
  /// تُخزَّن الهوية في `email`، و`phone` يبقى قيمة تقنية فريدة لا تُعرض
  /// (`mail:<email>`) حتى لا تتصادم مع حسابات الهاتف.
  Future<AuthResult> registerWithEmail({
    required String name,
    required String email,
    required String pin,
  }) async {
    final cleanName = name.trim();
    final cleanEmail = email.trim().toLowerCase();
    if (cleanName.isEmpty) return AuthResult.error(AuthErrorCode.nameRequired);
    if (!cleanEmail.contains('@') || cleanEmail.length < 5) {
      return AuthResult.error(AuthErrorCode.invalidPhone);
    }
    if (pin.trim().length < 4) return AuthResult.error(AuthErrorCode.pinTooShort);

    final db = await _database;
    final existing = await db.query(
      'accounts',
      columns: <String>['id'],
      where: 'lower(email) = ?',
      whereArgs: <Object?>[cleanEmail],
      limit: 1,
    );
    if (existing.isNotEmpty) return AuthResult.error(AuthErrorCode.phoneTaken);

    final salt = _randomSalt();
    final hash = _hashPin(pin.trim(), salt);
    final id = await db.insert('accounts', <String, Object?>{
      'name': cleanName,
      'phone': 'mail:$cleanEmail',
      'email': cleanEmail,
      'pin_hash': hash,
      'salt': salt,
      'fail_count': 0,
      'created_at': DateTime.now().toIso8601String(),
    });
    final account =
        HesabatiAccount(id: id, name: cleanName, phone: 'mail:$cleanEmail');
    _activeAccount = account;
    await _setSession(db, id);
    return AuthResult.ok(account);
  }

  /// البحث بهوية البريد (محلياً — بلا شبكة).
  Future<HesabatiAccount?> findByEmail(String email) async {
    final db = await _database;
    final rows = await db.query(
      'accounts',
      where: 'lower(email) = ?',
      whereArgs: <Object?>[email.trim().toLowerCase()],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return HesabatiAccount(
      id: (rows.first['id'] as num).toInt(),
      name: rows.first['name'] as String,
      phone: rows.first['phone'] as String,
    );
  }

  /// يفتح جلسة محلية لحساب جرى التحقق منه عبر السحابة (بلا طلب PIN).
  Future<HesabatiAccount> openSessionFor(int accountId) async {
    final db = await _database;
    final rows =
        await db.query('accounts', where: 'id = ?', whereArgs: <Object?>[accountId], limit: 1);
    if (rows.isEmpty) throw const HesabatiException('الحساب غير موجود');
    await _setSession(db, accountId);
    final row = rows.first;
    final account = HesabatiAccount(
      id: accountId,
      name: row['name'] as String,
      phone: row['phone'] as String,
    );
    _activeAccount = account;
    return account;
  }

  /// البحث عن حساب محلي برقم الهاتف (بلا أي اتصال بالشبكة).
  Future<HesabatiAccount?> findByPhone(String phone) async {
    final db = await _database;
    final digits = normalizePhone(phone);
    final rows = await db.query(
      'accounts',
      where: 'phone = ?',
      whereArgs: <Object?>[digits],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final row = rows.first;
    return HesabatiAccount(
      id: (row['id'] as num).toInt(),
      name: row['name'] as String,
      phone: row['phone'] as String,
    );
  }

  // ---------- كلمة المرور: PBKDF2-HMAC-SHA256 ----------

  static List<int> _pbkdf2Raw(List<int> key, List<int> salt, int iterations, int dkLen) {
    final hmac = Hmac(sha256, key);
    final blocks = (dkLen / 32).ceil();
    final out = <int>[];
    for (var block = 1; block <= blocks; block++) {
      final blockBytes = <int>[
        (block >> 24) & 0xff,
        (block >> 16) & 0xff,
        (block >> 8) & 0xff,
        block & 0xff,
      ];
      var u = hmac.convert([...salt, ...blockBytes]).bytes;
      final t = List<int>.from(u);
      for (var i = 1; i < iterations; i++) {
        u = hmac.convert(u).bytes;
        for (var j = 0; j < t.length; j++) {
          t[j] ^= u[j];
        }
      }
      out.addAll(t);
    }
    return out.sublist(0, dkLen);
  }

  /// PBKDF2-HMAC-SHA256 قياسي — المفتاح هو الرمز (utf8) والملح هو الملح المخزّن
  static List<int> _pbkdf2(String pin, List<int> salt, int iterations, int dkLen) =>
      _pbkdf2Raw(utf8.encode(pin), salt, iterations, dkLen);

  /// النمط القديم المعطوب (لم يكن يخلط الرمز أبداً — المفتاح كان الملح).
  /// يُستخدم فقط للتحقق لمرة واحدة ثم تُعاد التجزئة بالنمط الصحيح (ترقية تلقائية).
  /// ملاحظة: التجزئة القديمة لا تحمل أي إشارة للرمز الصحيح، فأي رمز يطابقها — وهذا ثمن عدم قفّل الحسابات الحالية خارجاً.
  static List<int> _pbkdf2Legacy(List<int> salt, int iterations, int dkLen) =>
      _pbkdf2Raw(salt, salt, iterations, dkLen);

  static String _hashPin(String pin, List<int> salt) =>
      _toHex(_pbkdf2(pin, salt, _iterations, _dkLen));

  static String _legacyHashPin(List<int> salt) =>
      _toHex(_pbkdf2Legacy(salt, _iterations, _dkLen));

  /// هل هذه التجزئة تجزئة قديمة غير آمنة (لا تحمل أي معلومة عن الرمز)؟
  /// هذا الفحص هو ما يسمح بمعالجة الحسابات القديمة وحدها دون المساس بالحسابات السليمة.
  static bool isLegacyStoredHash(String storedHash, String saltHex) {
    try {
      final salt = _fromHex(saltHex);
      return _constantTimeEquals(storedHash, _legacyHashPin(salt));
    } catch (_) {
      return false;
    }
  }

  /// لأدوات التشخيص والاختبارات فقط: يحسب التجزئة القديمة لملح معيّن.
  /// وجودها ضروري لاختبار أن الحسابات القديمة تُرفض ولا تُكتب.
  static String legacyHashForSaltHex(String saltHex) => _legacyHashPin(_fromHex(saltHex));

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  static List<int> _randomSalt() {
    final rand = Random.secure();
    return List<int>.generate(_saltBytes, (_) => rand.nextInt(256));
  }

  static String _toHex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  static List<int> _fromHex(String value) {
    final out = <int>[];
    for (var i = 0; i + 1 < value.length; i += 2) {
      out.add(int.parse(value.substring(i, i + 2), radix: 16));
    }
    return out;
  }

  // ---------- التطبيع والتحقق ----------

  static String normalizePhone(String input) => input.replaceAll(RegExp(r'\D'), '');

  static bool isValidPhone(String digits) =>
      RegExp(r'^\d{9,15}$').hasMatch(digits);

  // ---------- التسجيل ----------

  Future<AuthResult> register({
    required String name,
    required String phone,
    required String pin,
    bool autoLogin = true,
  }) async {
    final cleanName = name.trim();
    if (cleanName.isEmpty) return AuthResult.error(AuthErrorCode.nameRequired);
    final digits = normalizePhone(phone);
    if (!isValidPhone(digits)) return AuthResult.error(AuthErrorCode.invalidPhone);
    if (pin.length < 4) return AuthResult.error(AuthErrorCode.pinTooShort);

    try {
      final db = await _database;
      final existing = await db.query('accounts', columns: ['id'], where: 'phone = ?', whereArgs: [digits], limit: 1);
      if (existing.isNotEmpty) return AuthResult.error(AuthErrorCode.phoneTaken);

      final salt = _randomSalt();
      final hash = _hashPin(pin, salt);
      final now = DateTime.now().toIso8601String();
      final id = await db.insert('accounts', {
        'name': cleanName,
        'phone': digits,
        'pin_hash': hash,
        'salt': _toHex(salt),
        'fail_count': 0,
        'locked_until': null,
        'created_at': now,
      });
      if (id <= 0) {
        return AuthResult.error(AuthErrorCode.generic);
      }

      // التحقق الفعلي من أن الحساب حُفظ في قاعدة البيانات قبل إعلان النجاح
      final savedRows = await db.query(
        'accounts',
        columns: ['id', 'name', 'phone'],
        where: 'id = ? AND phone = ?',
        whereArgs: [id, digits],
        limit: 1,
      );
      if (savedRows.isEmpty) {
        return AuthResult.error(AuthErrorCode.generic);
      }

      // أول حساب على هذا الهاتف يرث القاعدة القديمة hesabati.db بالنسخ (لا النقل)
      final count = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM accounts')) ?? 0;
      if (count == 1) {
        final legacy = File(legacyPath);
        final target = File(ledgerPathFor(id));
        if (await legacy.exists() && !await target.exists()) {
          try {
            await legacy.copy(target.path);
          } catch (_) {
            // فشل النسخ لا يمنع التسجيل — المستخدم يبدأ بقاعدة نظيفة
          }
        }
      }

      final account = HesabatiAccount(
        id: (savedRows.first['id'] as num).toInt(),
        name: savedRows.first['name'] as String,
        phone: savedRows.first['phone'] as String,
      );
      if (autoLogin) {
        await _setSession(db, account.id);
        _activeAccount = account;
      }
      return AuthResult.ok(account);
    } catch (_) {
      return AuthResult.error(AuthErrorCode.generic);
    }
  }

  // ---------- الدخول ----------

  Future<AuthResult> login({required String phone, required String pin}) async {
    final digits = normalizePhone(phone);
    if (!isValidPhone(digits)) return AuthResult.error(AuthErrorCode.invalidPhone);

    final db = await _database;
    final rows = await db.query('accounts', where: 'phone = ?', whereArgs: [digits], limit: 1);
    if (rows.isEmpty) return AuthResult.error(AuthErrorCode.notFound);
    final row = rows.first;
    final userId = (row['id'] as num).toInt();

    if (_isLocked(row)) return AuthResult.error(AuthErrorCode.locked);

    final saltHex = row['salt'] as String;
    final expected = row['pin_hash'] as String;

    // حساب قديم: تجزئته لا تحمل أي معلومة عن الرمز (المفتاح كان الملح نفسه)،
    // لذلك «أي رمز» يطابقها. نرفض الدخول حرفياً بلا أي كتابة ولا جلسة،
    // ونتيح إثبات الملكية عبر مسار منفصل ومقيَّد.
    if (isLegacyStoredHash(expected, saltHex)) {
      return AuthResult.error(AuthErrorCode.legacyAccountLocked);
    }

    final salt = _fromHex(saltHex);
    if (!_constantTimeEquals(expected, _hashPin(pin, salt))) {
      final failCount = ((row['fail_count'] as num?)?.toInt() ?? 0) + 1;
      final lockFor = SecurityPolicy.lockDurationFor(failCount);
      if (lockFor > Duration.zero) {
        await db.update(
          'accounts',
          {'fail_count': failCount, 'locked_until': _now().add(lockFor).toIso8601String()},
          where: 'id = ?',
          whereArgs: [userId],
        );
        return AuthResult.error(AuthErrorCode.locked);
      }
      await db.update('accounts', {'fail_count': failCount}, where: 'id = ?', whereArgs: [userId]);
      return AuthResult.error(AuthErrorCode.wrongPin);
    }

    await db.update(
      'accounts',
      {'fail_count': 0, 'locked_until': null},
      where: 'id = ?',
      whereArgs: [userId],
    );
    final account = HesabatiAccount(id: userId, name: row['name'] as String, phone: row['phone'] as String);
    await _setSession(db, account.id);
    _activeAccount = account;
    return AuthResult.ok(account);
  }

  DateTime? _lockUntil(Map<String, Object?> row) {
    final lockedUntil = row['locked_until'] as String?;
    if (lockedUntil == null) return null;
    final until = DateTime.tryParse(lockedUntil);
    if (until == null || !until.isAfter(_now())) return null;
    return until;
  }

  bool _isLocked(Map<String, Object?> row) => _lockUntil(row) != null;

  /// هل يوجد حساب مفتوح في هذه العملية؟ هذا — لا صف `session` — هو ما يسمح بفتح الدفتر.
  bool get isUnlockedThisRun => _activeAccount != null;

  /// الحساب المفتوح في هذه العملية (يفقد قيمته عند إعادة تشغيل التطبيق).
  HesabatiAccount? get unlockedAccount => _activeAccount;

  /// فتح **حساب سحابي مرتبط بهذا الجهاز** بعد إعادة التشغيل، بلا إنترنت.
  ///
  /// الشرط الأمني: الحساب يجب أن يكون مربوطاً سحابياً (`cloud_user_id`) وأن
  /// تكون له جلسة محفوظة على هذا الجهاز — أي أن أول تسجيل دخول ناجح حدث هنا.
  /// جهاز جديد لا يملك هذا الصف، فلا يتجاوز التحقق أبداً.
  /// الحسابات المحلية القديمة (بلا بريد) تبقى تتطلب رمزها كما كانت.
  Future<HesabatiAccount?> openOfflineCloudAccount() async {
    if (_activeAccount != null) return _activeAccount;
    final id = await sessionUserId();
    if (id == null) return null;
    final db = await _database;
    final rows = await db.query(
      'accounts',
      columns: <String>['id', 'name', 'phone', 'cloud_user_id'],
      where: 'id = ?',
      whereArgs: <Object?>[id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final cloud = (rows.first['cloud_user_id'] as String?)?.trim() ?? '';
    if (cloud.isEmpty) return null;
    final account = HesabatiAccount(
      id: rows.first['id'] as int,
      name: rows.first['name'] as String,
      phone: rows.first['phone'] as String,
    );
    _activeAccount = account;
    return account;
  }


  Future<void> _setSession(Database db, int userId) async {
    await db.insert(
      'session',
      {'id': 1, 'user_id': userId, 'created_at': DateTime.now().toIso8601String()},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<int?> sessionUserId() async {
    final db = await _database;
    final rows = await db.query('session', columns: ['user_id'], where: 'id = 1', limit: 1);
    if (rows.isEmpty) return null;
    return (rows.first['user_id'] as num).toInt();
  }

  Future<HesabatiAccount?> currentAccount() async {
    final id = await sessionUserId();
    if (id == null) return null;
    final db = await _database;
    final rows = await db.query('accounts', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    final row = rows.first;
    return HesabatiAccount(id: row['id'] as int, name: row['name'] as String, phone: row['phone'] as String);
  }

  Future<void> logout() async {
    _activeAccount = null;
    final db = await _database;
    await db.delete('session', where: 'id = 1');
  }

  // ---------- تغيير الرمز ----------

  Future<bool> changePin({required int userId, required String oldPin, required String newPin}) async {
    if (newPin.length < SecurityPolicy.minPinLength) return false;

    // S4: التحقق من الهوية داخل الطبقة نفسها — لا نثق بمعرّف الحساب القادم من الواجهة،
    // ولا بوجود صف جلسة وحده. يجب أن يكون الحساب مفتوحاً في هذه العملية ومطابقاً للجلسة.
    if (_activeAccount?.id != userId) return false;
    if (await sessionUserId() != userId) return false;

    final db = await _database;
    final rows = await db.query('accounts', where: 'id = ?', whereArgs: [userId], limit: 1);
    if (rows.isEmpty) return false;
    final row = rows.first;
    final saltHex = row['salt'] as String;
    // S1: لا تُغيَّر تجزئة حساب قديم دون إثبات ملكية — وإلا صار هذا باباً خلفياً.
    if (isLegacyStoredHash(row['pin_hash'] as String, saltHex)) return false;

    final salt = _fromHex(saltHex);
    if (!_constantTimeEquals(row['pin_hash'] as String, _hashPin(oldPin, salt))) {
      return false;
    }
    final newSalt = _randomSalt();
    await db.update(
      'accounts',
      {'pin_hash': _hashPin(newPin, newSalt), 'salt': _toHex(newSalt), 'fail_count': 0, 'locked_until': null},
      where: 'id = ?',
      whereArgs: [userId],
    );
    return true;
  }

  // ---------- استلام حساب قديم بإثبات ملكية ----------

  /// تقرير تشخيصي محلي (**قراءة فقط**) — متاح من شاشة تأكيد الملكية
  /// دون فتح الحساب ودون أي كتابة في قاعدة البيانات.
  Future<String> localDiagnosticReport() async {
    final db = await _database;
    var legacy = false;
    try {
      final rows = await db.query('accounts', limit: 1);
      if (rows.isNotEmpty) {
        legacy = isLegacyStoredHash(
          rows.first['pin_hash'] as String,
          rows.first['salt'] as String,
        );
      }
    } catch (_) {}
    return LocalDiagnostics.report(db, isLegacyHash: legacy, appDir: dir);
  }

  /// الحالة الأمنية لحساب — تُستخدم لعرض رسالة واضحة بدل رفض غامض.
  Future<AccountSecurityState> securityStateFor(String phone) async {
    final digits = normalizePhone(phone);
    if (!isValidPhone(digits)) return AccountSecurityState.unknown;
    final db = await _database;
    final rows = await db.query('accounts', where: 'phone = ?', whereArgs: [digits], limit: 1);
    if (rows.isEmpty) return AccountSecurityState.unknown;
    final row = rows.first;
    if (_isLocked(row)) return AccountSecurityState.locked;
    if (isLegacyStoredHash(row['pin_hash'] as String, row['salt'] as String)) {
      return AccountSecurityState.legacyNeedsProof;
    }
    return AccountSecurityState.healthy;
  }

  /// مرجع مختصر يعرضه المستخدم للدعم للحصول على كود إثبات الملكية.
  /// لا يكشف الرمز ولا التجزئة ولا الملح.
  Future<String?> accountRefForPhone(String phone) async {
    final digits = normalizePhone(phone);
    if (!isValidPhone(digits)) return null;
    final db = await _database;
    final rows = await db.query('accounts', columns: ['id', 'phone'], where: 'phone = ?', whereArgs: [digits], limit: 1);
    if (rows.isEmpty) return null;
    final id = (rows.first['id'] as num).toInt();
    return '#$id · ${maskPhone(digits)}';
  }

  static String maskPhone(String digits) {
    if (digits.length < 4) return '•' * digits.length;
    final head = digits.substring(0, 2);
    final tail = digits.substring(digits.length - 2);
    return '$head${'•' * (digits.length - 4)}$tail';
  }

  /// استلام حساب قديم: يتحقق من كود إثبات ملكية موقَّع ومقيَّد بالحساب والوقت،
  /// ويُستهلك مرة واحدة، ثم يكتب تجزئة جديدة للرمز الذي أدخله المالك بنفسه.
  /// لا يُنشئ جلسة تلقائياً، ولا يمسّ الدفتر المالي.
  Future<ClaimResult> claimLegacyAccount({
    required String phone,
    required String proofCode,
    required String newPin,
  }) async {
    final digits = normalizePhone(phone);
    if (!isValidPhone(digits)) return const ClaimResult(ClaimStatus.notFound);
    if (newPin.length < SecurityPolicy.minPinLength) {
      return const ClaimResult(ClaimStatus.pinTooShort);
    }

    final db = await _database;
    final rows = await db.query('accounts', where: 'phone = ?', whereArgs: [digits], limit: 1);
    if (rows.isEmpty) return const ClaimResult(ClaimStatus.notFound);
    final row = rows.first;
    final userId = (row['id'] as num).toInt();

    if (!isLegacyStoredHash(row['pin_hash'] as String, row['salt'] as String)) {
      return const ClaimResult(ClaimStatus.notLegacy);
    }

    final check = OwnershipProof.verify(
      code: proofCode,
      accountId: userId,
      phone: digits,
      publicKey: _claimPublicKey,
      now: _now(),
    );
    if (!check.ok) {
      return ClaimResult(check.reason == 'expired' ? ClaimStatus.expired : ClaimStatus.invalidProof);
    }
    final nonce = check.nonce!;
    final freshSalt = _randomSalt();
    final stamp = _now().toIso8601String();

    try {
      await db.transaction((txn) async {
        final used = await txn.query('meta', columns: ['key'], where: 'key = ?', whereArgs: ['proof_used_$nonce'], limit: 1);
        if (used.isNotEmpty) throw const _ProofAlreadyUsed();
        await txn.insert(
          'meta',
          {'key': 'proof_used_$nonce', 'value': stamp},
          conflictAlgorithm: ConflictAlgorithm.abort,
        );
        await txn.update(
          'accounts',
          {
            'pin_hash': _hashPin(newPin, freshSalt),
            'salt': _toHex(freshSalt),
            'fail_count': 0,
            'locked_until': null,
          },
          where: 'id = ?',
          whereArgs: [userId],
        );
        await txn.insert(
          'meta',
          {'key': 'legacy_claimed_at', 'value': stamp},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      });
    } on _ProofAlreadyUsed {
      return const ClaimResult(ClaimStatus.proofUsed);
    } catch (_) {
      return const ClaimResult(ClaimStatus.generic);
    }
    return const ClaimResult(ClaimStatus.ok);
  }

  // ---------- اللغة ----------

  Future<String> getLang() async {
    final db = await _database;
    final rows = await db.query('meta', columns: ['value'], where: 'key = ?', whereArgs: ['lang'], limit: 1);
    if (rows.isEmpty) return 'ar';
    final value = rows.first['value'] as String?;
    return value == 'fr' ? 'fr' : 'ar';
  }

  Future<void> setLang(String lang) async {
    final value = lang == 'fr' ? 'fr' : 'ar';
    final db = await _database;
    await db.insert('meta', {'key': 'lang', 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ---------- المظهر (فاتح/داكن/النظام) ----------

  Future<String> getThemeMode() async {
    final db = await _database;
    final rows = await db.query('meta', columns: ['value'], where: 'key = ?', whereArgs: ['theme_mode'], limit: 1);
    if (rows.isEmpty) return 'light';
    final value = rows.first['value'] as String?;
    return (value == 'dark' || value == 'system') ? value! : 'light';
  }

  Future<void> setThemeMode(String mode) async {
    final value = (mode == 'dark' || mode == 'system') ? mode : 'light';
    final db = await _database;
    await db.insert('meta', {'key': 'theme_mode', 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // مسار OTP والاسترجاع الذاتي أُزيل نهائياً (SecurityPolicy.pinRecoveryEnabled == false).
  // لا توجد أي طريقة لتغيير pin_hash بلا إثبات ملكية أو بلا معرفة الرمز الحالي.

  Future<void> close() async {
    final db = _db;
    _db = null;
    _opening = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }
}
