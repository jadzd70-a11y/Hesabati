// ربط Dart بنواة OPAQUE المكتوبة بـRust (نفس crates الذي أثبتناه في PoC).
//
// المبدأ الأمني: MK وKEK لا يغادران الجهاز. هذه الطبقة تُرجع فقط:
//   * سجل OPAQUE (يُرسل للخادم، لا يحتوي كلمة المرور)
//   * مفتاح تصدير (export key) يبقى في الذاكرة لاشتقاق KEK محلياً
//   * غلاف MK (ciphertext) — الخادم يخزّنه ولا يفكّه
//
// لا تبعية جديدة: التوزيع (allocation) يتم عبر الدوال المصدّرة من Rust نفسها.

import 'dart:ffi';
import 'dart:typed_data';

/// أخطاء النواة الأصلية، مع الرمز الرقمي كما يُعيده Rust.
class OpaqueFfiException implements Exception {
  OpaqueFfiException(this.code, this.operation);
  final int code;
  final String operation;
  @override
  String toString() => 'OpaqueFfiException($operation, code=$code)';
}

typedef _AllocNative = Pointer<Uint8> Function(IntPtr);
typedef _AllocDart = Pointer<Uint8> Function(int);
typedef _DeallocNative = Void Function(Pointer<Uint8>, IntPtr);
typedef _DeallocDart = void Function(Pointer<Uint8>, int);

typedef _RegisterNative = Int32 Function(
    Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<IntPtr>);
typedef _RegisterDart = int Function(
    Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<IntPtr>);

typedef _LoginNative = Int32 Function(
    Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<Uint8>);
typedef _LoginDart = int Function(
    Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>);

typedef _WrapNative = Int32 Function(
    Pointer<Uint8>, IntPtr, Pointer<Uint8>, Pointer<Uint8>, IntPtr, Pointer<IntPtr>);
typedef _WrapDart = int Function(
    Pointer<Uint8>, int, Pointer<Uint8>, Pointer<Uint8>, int, Pointer<IntPtr>);

typedef _UnwrapNative = Int32 Function(
    Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<Uint8>);
typedef _UnwrapDart = int Function(
    Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>);

/// أسماء المكتبة حسب المنصة.
const List<String> _libraryNames = <String>[
  'libopaque_poc.so',
  'libopaque_poc.dylib',
  'opaque_poc.dll',
];

/// رموز النواة (مطابقة لـ`poc.h`).
class OpaqueStatus {
  static const int ok = 0;
  static const int error = -1;
  static const int wrongPassword = -2;
  static const int tampered = -3;
  static const int bufferTooSmall = -4;
}

class OpaqueFfi {
  OpaqueFfi._(DynamicLibrary lib)
      : _alloc = lib.lookupFunction<_AllocNative, _AllocDart>('poc_alloc'),
        _dealloc = lib.lookupFunction<_DeallocNative, _DeallocDart>('poc_dealloc'),
        _register = lib.lookupFunction<_RegisterNative, _RegisterDart>('poc_register'),
        _login = lib
            .lookupFunction<_LoginNative, _LoginDart>('poc_login_export_key'),
        _wrap = lib.lookupFunction<_WrapNative, _WrapDart>('poc_wrap_mk'),
        _unwrap = lib.lookupFunction<_UnwrapNative, _UnwrapDart>('poc_unwrap_mk');

  final _AllocDart _alloc;
  final _DeallocDart _dealloc;
  final _RegisterDart _register;
  final _LoginDart _login;
  final _WrapDart _wrap;
  final _UnwrapDart _unwrap;

  static OpaqueFfi? _instance;

  /// يفتح المكتبة الأصلية مرة واحدة. ترمي استثناءً واضحاً إن لم تُحزم.
  static OpaqueFfi get instance {
    final existing = _instance;
    if (existing != null) return existing;
    Object? lastError;
    for (final name in _libraryNames) {
      try {
        final created = OpaqueFfi._(DynamicLibrary.open(name));
        _instance = created;
        return created;
      } catch (e) {
        lastError = e;
      }
    }
    throw StateError('native OPAQUE library not bundled: $lastError');
  }

  /// للاختبار: نسخة مستقلة من مكتبة مفتوحة صراحةً.
  factory OpaqueFfi.fromLibrary(DynamicLibrary lib) => OpaqueFfi._(lib);

  Pointer<Uint8> _copy(Uint8List data) {
    final ptr = _alloc(data.length);
    ptr.asTypedList(data.length).setAll(0, data);
    return ptr;
  }

  /// تسجيل: يُعيد سجل الخادم (192 بايت) الذي يُخزَّن في `credential_verifiers`.
  Uint8List register(String password) {
    final pwd = _copy(Uint8List.fromList(password.codeUnits));
    final record = _alloc(512);
    final lenPtr = _alloc(8).cast<IntPtr>();
    try {
      final rc = _register(pwd, password.codeUnits.length, record, 512, lenPtr);
      if (rc != OpaqueStatus.ok) throw OpaqueFfiException(rc, 'register');
      final len = lenPtr.value;
      return Uint8List.fromList(record.asTypedList(len));
    } finally {
      _dealloc(pwd, password.codeUnits.length);
      _dealloc(record, 512);
      _dealloc(lenPtr.cast<Uint8>(), 8);
    }
  }

  /// دخول: يُعيد مفتاح التصدير (64 بايت). كلمة مرور خاطئة ⇒ استثناء، بلا مفاتيح.
  Uint8List loginExportKey(String password, Uint8List record) {
    final pwd = _copy(Uint8List.fromList(password.codeUnits));
    final rec = _copy(record);
    final out = _alloc(64);
    try {
      final rc =
          _login(pwd, password.codeUnits.length, rec, record.length, out);
      if (rc != OpaqueStatus.ok) throw OpaqueFfiException(rc, 'login');
      return Uint8List.fromList(out.asTypedList(64));
    } finally {
      _dealloc(pwd, password.codeUnits.length);
      _dealloc(rec, record.length);
      _dealloc(out, 64);
    }
  }

  /// يلفّ MK (32 بايت) ⇒ 76 بايت (salt|nonce|ct|tag) تُخزَّن في `keyring_wraps`.
  Uint8List wrapMk(Uint8List exportKey, Uint8List masterKey) {
    if (masterKey.length != 32) {
      throw ArgumentError('masterKey must be 32 bytes');
    }
    final key = _copy(exportKey);
    final mk = _copy(masterKey);
    final blob = _alloc(128);
    final lenPtr = _alloc(8).cast<IntPtr>();
    try {
      final rc = _wrap(key, exportKey.length, mk, blob, 128, lenPtr);
      if (rc != OpaqueStatus.ok) throw OpaqueFfiException(rc, 'wrap');
      return Uint8List.fromList(blob.asTypedList(lenPtr.value));
    } finally {
      _dealloc(key, exportKey.length);
      _dealloc(mk, 32);
      _dealloc(blob, 128);
      _dealloc(lenPtr.cast<Uint8>(), 8);
    }
  }

  /// يفكّ الغلاف. يعيد `true` فقط إذا طابق MK المتوقّع (أي نجح وسم AEAD).
  bool unwrapMk(Uint8List exportKey, Uint8List blob, Uint8List expectedMk) {
    final key = _copy(exportKey);
    final data = _copy(blob);
    final expected = _copy(expectedMk);
    try {
      final rc = _unwrap(key, exportKey.length, data, blob.length, expected);
      if (rc == OpaqueStatus.ok) return true;
      if (rc == OpaqueStatus.tampered) return false;
      throw OpaqueFfiException(rc, 'unwrap');
    } finally {
      _dealloc(key, exportKey.length);
      _dealloc(data, blob.length);
      _dealloc(expected, 32);
    }
  }
}
