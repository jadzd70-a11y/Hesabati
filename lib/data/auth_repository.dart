import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// حساب محلي معزول — كل مستخدم قاعدة بياناته الخاصة على نفس الجهاز
class HesabatiAccount {
  final int id;
  final String name;
  final String phone;
  const HesabatiAccount({required this.id, required this.name, required this.phone});
}

enum AuthErrorCode { nameRequired, invalidPhone, phoneTaken, pinTooShort, notFound, wrongPin, locked, generic }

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

  AuthRepository(this.dir);

  static const int _iterations = 100000;
  static const int _saltBytes = 16;
  static const int _dkLen = 32;
  static const int _maxAttempts = 5;
  static const Duration _lockDuration = Duration(minutes: 1);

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
    final db = await openDatabase(
      accountsPath,
      version: 1,
      onCreate: (db, version) => _ensureSchema(db),
      onOpen: (db) => _ensureSchema(db),
    );
    _db = db;
    return db;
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

  /// يطابق الرمز إما بالنمط الحالي أو بالنمط القديم (قبل الترقية التلقائية)
  static bool _pinMatches(String pin, String storedHash, List<int> salt) =>
      _constantTimeEquals(storedHash, _hashPin(pin, salt)) ||
      _constantTimeEquals(storedHash, _legacyHashPin(salt));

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

    final lockedUntil = row['locked_until'] as String?;
    if (lockedUntil != null) {
      final until = DateTime.tryParse(lockedUntil);
      if (until != null && until.isAfter(DateTime.now())) {
        return AuthResult.error(AuthErrorCode.locked);
      }
    }

    final salt = _fromHex(row['salt'] as String);
    final expected = row['pin_hash'] as String;
    final matchedNew = _constantTimeEquals(expected, _hashPin(pin, salt));
    final matchedLegacy = !matchedNew && _constantTimeEquals(expected, _legacyHashPin(salt));
    if (!matchedNew && !matchedLegacy) {
      final failCount = ((row['fail_count'] as num?)?.toInt() ?? 0) + 1;
      if (failCount >= _maxAttempts) {
        await db.update(
          'accounts',
          {'fail_count': 0, 'locked_until': DateTime.now().add(_lockDuration).toIso8601String()},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
        return AuthResult.error(AuthErrorCode.locked);
      }
      await db.update('accounts', {'fail_count': failCount}, where: 'id = ?', whereArgs: [row['id']]);
      return AuthResult.error(AuthErrorCode.wrongPin);
    }

    final updates = <String, Object?>{'fail_count': 0, 'locked_until': null};
    if (matchedLegacy) {
      // ترقية تلقائية: استبدل التجزئة القديمة بتجزئة جديدة (ملح جديد + الرمز الفعلي)
      final freshSalt = _randomSalt();
      updates['salt'] = _toHex(freshSalt);
      updates['pin_hash'] = _hashPin(pin, freshSalt);
    }
    await db.update('accounts', updates, where: 'id = ?', whereArgs: [row['id']]);
    final account = HesabatiAccount(id: row['id'] as int, name: row['name'] as String, phone: row['phone'] as String);
    await _setSession(db, account.id);
    return AuthResult.ok(account);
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
    final db = await _database;
    await db.delete('session', where: 'id = 1');
  }

  // ---------- تغيير الرمز ----------

  Future<bool> changePin({required int userId, required String oldPin, required String newPin}) async {
    if (newPin.length < 4) return false;
    final db = await _database;
    final rows = await db.query('accounts', where: 'id = ?', whereArgs: [userId], limit: 1);
    if (rows.isEmpty) return false;
    final row = rows.first;
    final salt = _fromHex(row['salt'] as String);
    if (!_pinMatches(oldPin, row['pin_hash'] as String, salt)) {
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

  /// يُستدعى فقط بعد نجاح التحقق من رمز OTP عبر Supabase — لا يتجاوز التحقق أبداً
  Future<bool> resetPinAfterOtp({required String phone, required String newPin}) async {
    if (newPin.length < 4) return false;
    final digits = normalizePhone(phone);
    final db = await _database;
    final rows = await db.query('accounts', where: 'phone = ?', whereArgs: [digits], limit: 1);
    if (rows.isEmpty) return false;
    final newSalt = _randomSalt();
    await db.update(
      'accounts',
      {'pin_hash': _hashPin(newPin, newSalt), 'salt': _toHex(newSalt), 'fail_count': 0, 'locked_until': null},
      where: 'phone = ?',
      whereArgs: [digits],
    );
    return true;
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

  // ---------- إعداد خدمة OTP (Supabase) ----------

  Future<({String url, String anonKey})> getOtpConfig() async {
    final db = await _database;
    final rows = await db.query('meta', where: 'key IN (?, ?)', whereArgs: ['supabase_url', 'supabase_anon_key']);
    var url = '';
    var anonKey = '';
    for (final row in rows) {
      if (row['key'] == 'supabase_url') url = row['value'] as String? ?? '';
      if (row['key'] == 'supabase_anon_key') anonKey = row['value'] as String? ?? '';
    }
    return (url: url, anonKey: anonKey);
  }

  Future<void> setOtpConfig({required String url, required String anonKey}) async {
    final db = await _database;
    await db.insert('meta', {'key': 'supabase_url', 'value': url.trim()}, conflictAlgorithm: ConflictAlgorithm.replace);
    await db.insert('meta', {'key': 'supabase_anon_key', 'value': anonKey.trim()}, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<bool> isOtpConfigured() async {
    final cfg = await getOtpConfig();
    final urlOk = cfg.url.startsWith('https://') || cfg.url.startsWith('http://');
    return urlOk && cfg.anonKey.trim().length >= 8;
  }

  Future<void> close() async {
    final db = _db;
    _db = null;
    _opening = null;
    if (db != null && db.isOpen) {
      await db.close();
    }
  }
}
