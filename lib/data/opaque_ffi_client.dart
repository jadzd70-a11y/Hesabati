import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import '../crypto/opaque_ffi.dart' show OpaqueFfiException, OpaqueStatus;
import 'opaque_account_service.dart';

// محوّل `OpaqueClient` فوق ABI الحقيقي (Rust/opaque-ke عبر dart:ffi).
//
// نفس البروتوكول الذي أثبتناه على المحاكي 8/8 — لا نسخة موازية ولا اختصار.
// كل الحالات (state) تعيش داخل Rust وتُستهلك مرة واحدة؛ هنا نُمرّر معرّفها كسلسلة.
// كلمة المرور تُمرَّر كـUTF-8 (لا codeUnits) حتى تعمل كلمات المرور العربية.

typedef _AllocN = Pointer<Uint8> Function(IntPtr);
typedef _AllocD = Pointer<Uint8> Function(int);
typedef _DeallocN = Void Function(Pointer<Uint8>, IntPtr);
typedef _DeallocD = void Function(Pointer<Uint8>, int);

typedef _StartN = Int32 Function(
    Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<IntPtr>, Pointer<Uint32>);
typedef _StartD = int Function(
    Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<IntPtr>, Pointer<Uint32>);

typedef _RegFinishN = Int32 Function(Uint32, Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr,
    Pointer<Uint8>, IntPtr, Pointer<IntPtr>);
typedef _RegFinishD = int Function(int, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>,
    int, Pointer<IntPtr>);

typedef _LoginFinishN = Int32 Function(
    Uint32,
    Pointer<Uint8>,
    IntPtr,
    Pointer<Uint8>,
    IntPtr,
    Pointer<Uint8>,
    IntPtr,
    Pointer<IntPtr>,
    Pointer<Uint8>,
    IntPtr);
typedef _LoginFinishD = int Function(int, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>,
    int, Pointer<IntPtr>, Pointer<Uint8>, int);

const List<String> _libNames = <String>[
  'libopaque_poc.so',
  'libopaque_poc.dylib',
  'opaque_poc.dll',
];

/// محوّل كامل: كل مخزن يُحرَّر مرة واحدة في `finally`، ولا يُستعمل مؤشر بعد تحريره.
class OpaqueFfiClient implements OpaqueClient {
  OpaqueFfiClient({DynamicLibrary? library}) : _lib = library ?? _openDefault() {
    _alloc = _lib.lookupFunction<_AllocN, _AllocD>('poc_alloc');
    _dealloc = _lib.lookupFunction<_DeallocN, _DeallocD>('poc_dealloc');
    _cRegStart = _lib.lookupFunction<_StartN, _StartD>('poc_c_reg_start');
    _cRegFinish = _lib.lookupFunction<_RegFinishN, _RegFinishD>('poc_c_reg_finish');
    _cLoginStart = _lib.lookupFunction<_StartN, _StartD>('poc_c_login_start');
    _cLoginFinish = _lib.lookupFunction<_LoginFinishN, _LoginFinishD>('poc_c_login_finish');
  }

  static const int _msgCap = 2048;
  static const int _exportLen = 64;

  final DynamicLibrary _lib;
  late final _AllocD _alloc;
  late final _DeallocD _dealloc;
  late final _StartD _cRegStart;
  late final _RegFinishD _cRegFinish;
  late final _StartD _cLoginStart;
  late final _LoginFinishD _cLoginFinish;

  static DynamicLibrary _openDefault() {
    Object? last;
    for (final name in _libNames) {
      try {
        return DynamicLibrary.open(name);
      } catch (e) {
        last = e;
      }
    }
    throw StateError('native OPAQUE library not bundled: $last');
  }

  static void _check(int rc, String op) {
    if (rc != OpaqueStatus.ok) throw OpaqueFfiException(rc, op);
  }

  static int _stateId(String state, String prefix) {
    if (!state.startsWith('$prefix:')) return 0;
    return int.tryParse(state.substring(prefix.length + 1)) ?? 0;
  }

  @override
  Future<({String state, List<int> ke1})> registerStart(String password) async =>
      _start(_cRegStart, password, 'reg', 'c_reg_start');

  @override
  Future<({String state, List<int> ke1})> loginStart(String password) async =>
      _start(_cLoginStart, password, 'login', 'c_login_start');

  ({String state, List<int> ke1}) _start(
      _StartD fn, String password, String stateKey, String op) {
    final pwdBytes = Uint8List.fromList(utf8.encode(password));
    final pwd = _Owned(_alloc, _dealloc, pwdBytes.isEmpty ? 1 : pwdBytes.length);
    final out = _Owned(_alloc, _dealloc, _msgCap);
    final len = _Owned(_alloc, _dealloc, 8);
    final st = _Owned(_alloc, _dealloc, 4);
    try {
      pwd.write(pwdBytes);
      final rc = fn(pwd.ptr, pwdBytes.length, out.ptr, _msgCap, len.ptr.cast<IntPtr>(), st.ptr.cast<Uint32>());
      _check(rc, op);
      return (state: '$stateKey:${st.ptr.cast<Uint32>().value}', ke1: out.copy(len.ptr.cast<IntPtr>().value));
    } finally {
      pwd.freeOnce(); out.freeOnce(); len.freeOnce(); st.freeOnce();
    }
  }

  @override
  Future<({List<int> upload, Uint8List exportKey})> registerFinish({
    required String state,
    required String password,
    required List<int> ke2,
  }) async {
    final id = _stateId(state, 'reg');
    final pwdBytes = Uint8List.fromList(utf8.encode(password));
    final ke2Bytes = Uint8List.fromList(ke2);
    final pwd = _Owned(_alloc, _dealloc, pwdBytes.isEmpty ? 1 : pwdBytes.length);
    final srv = _Owned(_alloc, _dealloc, ke2Bytes.isEmpty ? 1 : ke2Bytes.length);
    final out = _Owned(_alloc, _dealloc, _msgCap);
    final len = _Owned(_alloc, _dealloc, 8);
    try {
      pwd.write(pwdBytes); srv.write(ke2Bytes);
      final rc = _cRegFinish(id, pwd.ptr, pwdBytes.length, srv.ptr, ke2Bytes.length, out.ptr, _msgCap, len.ptr.cast<IntPtr>());
      _check(rc, 'c_reg_finish');
      return (upload: out.copy(len.ptr.cast<IntPtr>().value), exportKey: Uint8List(0));
    } finally {
      pwd.freeOnce(); srv.freeOnce(); out.freeOnce(); len.freeOnce();
    }
  }

  @override
  Future<({List<int> ke3, Uint8List exportKey})> loginFinish({
    required String state,
    required String password,
    required List<int> ke2,
  }) async {
    final id = _stateId(state, 'login');
    final pwdBytes = Uint8List.fromList(utf8.encode(password));
    final ke2Bytes = Uint8List.fromList(ke2);
    final pwd = _Owned(_alloc, _dealloc, pwdBytes.isEmpty ? 1 : pwdBytes.length);
    final srv = _Owned(_alloc, _dealloc, ke2Bytes.isEmpty ? 1 : ke2Bytes.length);
    final ke3 = _Owned(_alloc, _dealloc, _msgCap);
    final len = _Owned(_alloc, _dealloc, 8);
    final export = _Owned(_alloc, _dealloc, _exportLen);
    try {
      pwd.write(pwdBytes); srv.write(ke2Bytes);
      final rc = _cLoginFinish(id, pwd.ptr, pwdBytes.length, srv.ptr, ke2Bytes.length, ke3.ptr,
          _msgCap, len.ptr.cast<IntPtr>(), export.ptr, _exportLen);
      if (rc == OpaqueStatus.wrongPassword) throw const OpaqueAuthError('wrong_password');
      _check(rc, 'c_login_finish');
      return (ke3: ke3.copy(len.ptr.cast<IntPtr>().value), exportKey: export.copy(_exportLen));
    } finally {
      pwd.freeOnce(); srv.freeOnce(); ke3.freeOnce(); len.freeOnce(); export.freeOnce();
    }
  }
}

/// مخزن مملوك من Rust: يُحرَّر مرة واحدة بالضبط، ولا يُقرأ بعد التحرير.
class _Owned {
  _Owned(_AllocD alloc, _DeallocD dealloc, int len)
      : _dealloc = dealloc,
        _len = len <= 0 ? 1 : len,
        ptr = alloc(len <= 0 ? 1 : len);

  final Pointer<Uint8> ptr;
  final int _len;
  final _DeallocD _dealloc;
  bool _freed = false;

  void write(Uint8List data) {
    if (data.isEmpty) return;
    ptr.asTypedList(data.length).setAll(0, data);
  }

  Uint8List copy(int len) => Uint8List.fromList(ptr.asTypedList(len));

  void freeOnce() {
    if (_freed) return;
    _freed = true;
    _dealloc(ptr, _len);
  }
}
