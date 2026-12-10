import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

// بيئة اختبار معزولة: خادم OPAQUE حقيقي يعمل داخل عملية الاختبار نفسها،
// فوق نصف الخادم من نفس مكتبة Rust (poc_s_*). لا Supabase ولا بيانات إنتاج.
// التطبيق يتصل به عبر 127.0.0.1 (داخل المحاكي) — نفس بروتوكول الإنتاج.

typedef _AllocN = Pointer<Uint8> Function(IntPtr);
typedef _AllocD = Pointer<Uint8> Function(int);
typedef _DeallocN = Void Function(Pointer<Uint8>, IntPtr);
typedef _DeallocD = void Function(Pointer<Uint8>, int);

typedef _SRegStartN = Int32 Function(
    Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<IntPtr>);
typedef _SRegStartD = int Function(
    Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<IntPtr>);

typedef _SRegFinishN = Int32 Function(Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr);
typedef _SRegFinishD = int Function(Pointer<Uint8>, int, Pointer<Uint8>, int);

typedef _SLoginStartN = Int32 Function(Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr,
    Pointer<Uint8>, IntPtr, Pointer<IntPtr>, Pointer<Uint32>);
typedef _SLoginStartD = int Function(
    Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<IntPtr>, Pointer<Uint32>);

typedef _SLoginFinishN = Int32 Function(Uint32, Pointer<Uint8>, IntPtr);
typedef _SLoginFinishD = int Function(int, Pointer<Uint8>, int);

class _Block {
  _Block(_AllocD alloc, _DeallocD dealloc, int len)
      : _dealloc = dealloc,
        _len = len <= 0 ? 1 : len,
        ptr = alloc(len <= 0 ? 1 : len);
  final Pointer<Uint8> ptr;
  final int _len;
  final _DeallocD _dealloc;
  bool _freed = false;
  void write(List<int> data) {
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

class LocalOpaqueServer {
  LocalOpaqueServer._(this._lib, this._server);

  final DynamicLibrary _lib;
  final HttpServer _server;

  late final _AllocD _alloc = _lib.lookupFunction<_AllocN, _AllocD>('poc_alloc');
  late final _DeallocD _dealloc = _lib.lookupFunction<_DeallocN, _DeallocD>('poc_dealloc');

  /// عدد الطلبات التي وصلت فعلاً — لإثبات أن رفض السياسة لا يصل للشبكة.
  int requests = 0;

  /// عند true: يرفض الخادم KE3 الصحيح (لاختبار «MK لا تُفتح قبل موافقة الخادم»).
  bool rejectLoginFinish = false;

  int get port => _server.port;
  String get projectUrl => 'http://127.0.0.1:$port';

  static const int _cap = 4096;

  final Map<String, int> _flows = <String, int>{};

  /// أغلفة MK كما يخزّنها الخادم: نص مشفّر فقط، لا مفاتيح.
  final Map<String, String> storedWraps = <String, String>{};

  /// «سحابة» العمليات: ما يستقبله الخادم فعلاً من الأجهزة (نص مشفّر).
  final Map<String, List<Map<String, Object?>>> opsStore =
      <String, List<Map<String, Object?>>>{};
  int _nextFlow = 1;

  static Future<LocalOpaqueServer> start(DynamicLibrary lib) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final s = LocalOpaqueServer._(lib, server);
    unawaited(s._serve());
    return s;
  }

  Future<void> stop() => _server.close(force: true);

  Future<void> _serve() async {
    await for (final req in _server) {
      try {
        await _handle(req);
      } catch (_) {
        _json(req.response, 500, <String, Object?>{'error': 'internal'});
      }
    }
  }

  void _json(HttpResponse res, int status, Map<String, Object?> body) {
    res.statusCode = status;
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(body));
    res.close();
  }

  Future<void> _handle(HttpRequest req) async {
    final raw = await utf8.decoder.bind(req).join();
    final body = raw.isEmpty ? <String, Object?>{} : jsonDecode(raw) as Map<String, Object?>;
    final path = req.uri.path.replaceFirst('/functions/v1/hesabati-opaque', '');
    requests++;

    switch (path) {
      case '/register/start':
        final user = utf8.encode(body['user'] as String? ?? '');
        final ke1 = (body['ke1'] as List?)?.cast<int>() ?? const <int>[];
        final (rc, msg) = _regStart(user, ke1);
        if (rc != 0) return _json(req.response, 400, <String, Object?>{'error': 'bad'});
        return _json(req.response, 200, <String, Object?>{'msg': msg});
      case '/register/finish':
        final user = utf8.encode(body['user'] as String? ?? '');
        final upload = (body['upload'] as List?)?.cast<int>() ?? const <int>[];
        final rc = _regFinish(user, upload);
        return _json(req.response, rc == 0 ? 200 : 400,
            <String, Object?>{'ok': rc == 0, if (rc != 0) 'error': 'rejected'});
      case '/login/start':
        final user = utf8.encode(body['user'] as String? ?? '');
        final ke1 = (body['ke1'] as List?)?.cast<int>() ?? const <int>[];
        final (rc, msg, stateId) = _loginStart(user, ke1);
        if (rc != 0) return _json(req.response, 404, <String, Object?>{'error': 'no_record'});
        final flow = 'f${_nextFlow++}';
        _flows[flow] = stateId;
        return _json(req.response, 200, <String, Object?>{'flow': flow, 'msg': msg});
      case '/login/finish':
        final flow = body['flow'] as String? ?? '';
        final ke3 = (body['ke3'] as List?)?.cast<int>() ?? const <int>[];
        final stateId = _flows.remove(flow);
        // التدفق يُستهلك مرة واحدة، والرفض لا يمنح شيئاً.
        if (stateId == null) {
          return _json(req.response, 409, <String, Object?>{'error': 'flow_used'});
        }
        if (rejectLoginFinish) {
          return _json(req.response, 401, <String, Object?>{'ok': false, 'error': 'rejected'});
        }
        final rc = _loginFinish(stateId, ke3);
        if (rc != 0) return _json(req.response, 401, <String, Object?>{'ok': false});
        return _json(req.response, 200, <String, Object?>{'ok': true});
      case '/wrap/put':
        final user = body['user'] as String? ?? '';
        final wrap = body['wrap'] as String? ?? '';
        if (user.isEmpty || wrap.isEmpty) {
          return _json(req.response, 400, <String, Object?>{'error': 'bad'});
        }
        storedWraps[user] = wrap;
        return _json(req.response, 200, <String, Object?>{'ok': true});
      case '/wrap/get':
        final wrap = storedWraps[body['user'] as String? ?? ''];
        if (wrap == null) return _json(req.response, 404, <String, Object?>{'error': 'none'});
        return _json(req.response, 200, <String, Object?>{'wrap': wrap});
      case '/sync/push':
        final user = body['user'] as String? ?? '';
        final ops = (body['ops'] as List? ?? const <Object?>[]);
        final bucket = opsStore.putIfAbsent(user, () => <Map<String, Object?>>[]);
        final known = bucket.map((o) => o['op_id']).toSet();
        final accepted = <String>[];
        for (final raw in ops) {
          final op = (raw as Map).cast<String, Object?>();
          final id = op['op_id'] as String? ?? '';
          if (id.isEmpty) continue;
          if (!known.contains(id)) {
            bucket.add(op);
            known.add(id);
          }
          accepted.add(id);
        }
        return _json(req.response, 200, <String, Object?>{'accepted': accepted});
      case '/sync/pull':
        final user = body['user'] as String? ?? '';
        final since = body['since'] as String?;
        final bucket = opsStore[user] ?? const <Map<String, Object?>>[];
        final rows = since == null
            ? bucket
            : bucket.where((o) => ((o['hlc'] as String?) ?? '').compareTo(since) > 0).toList();
        return _json(req.response, 200, <String, Object?>{'ops': rows});
      default:
        return _json(req.response, 404, <String, Object?>{'error': 'not_found'});
    }
  }

  (int, List<int>) _regStart(List<int> user, List<int> ke1) {
    final u = _Block(_alloc, _dealloc, user.length);
    final m = _Block(_alloc, _dealloc, ke1.length);
    final out = _Block(_alloc, _dealloc, _cap);
    final len = _Block(_alloc, _dealloc, 8);
    try {
      u.write(user);
      m.write(ke1);
      final rc = _lib.lookupFunction<_SRegStartN, _SRegStartD>('poc_s_reg_start')(
          u.ptr, user.length, m.ptr, ke1.length, out.ptr, _cap, len.ptr.cast<IntPtr>());
      return (rc, rc == 0 ? out.copy(len.ptr.cast<IntPtr>().value) : const <int>[]);
    } finally {
      u.freeOnce();
      m.freeOnce();
      out.freeOnce();
      len.freeOnce();
    }
  }

  int _regFinish(List<int> user, List<int> upload) {
    final u = _Block(_alloc, _dealloc, user.length);
    final up = _Block(_alloc, _dealloc, upload.length);
    try {
      u.write(user);
      up.write(upload);
      return _lib.lookupFunction<_SRegFinishN, _SRegFinishD>('poc_s_reg_finish')(
          u.ptr, user.length, up.ptr, upload.length);
    } finally {
      u.freeOnce();
      up.freeOnce();
    }
  }

  (int, List<int>, int) _loginStart(List<int> user, List<int> ke1) {
    final u = _Block(_alloc, _dealloc, user.length);
    final m = _Block(_alloc, _dealloc, ke1.length);
    final out = _Block(_alloc, _dealloc, _cap);
    final len = _Block(_alloc, _dealloc, 8);
    final st = _Block(_alloc, _dealloc, 4);
    try {
      u.write(user);
      m.write(ke1);
      final rc = _lib.lookupFunction<_SLoginStartN, _SLoginStartD>('poc_s_login_start')(
          u.ptr, user.length, m.ptr, ke1.length, out.ptr, _cap, len.ptr.cast<IntPtr>(),
          st.ptr.cast<Uint32>());
      return (
        rc,
        rc == 0 ? out.copy(len.ptr.cast<IntPtr>().value) : const <int>[],
        st.ptr.cast<Uint32>().value,
      );
    } finally {
      u.freeOnce();
      m.freeOnce();
      out.freeOnce();
      len.freeOnce();
      st.freeOnce();
    }
  }

  int _loginFinish(int stateId, List<int> ke3) {
    final m = _Block(_alloc, _dealloc, ke3.length);
    try {
      m.write(ke3);
      return _lib.lookupFunction<_SLoginFinishN, _SLoginFinishD>('poc_s_login_finish')(
          stateId, m.ptr, ke3.length);
    } finally {
      m.freeOnce();
    }
  }
}
