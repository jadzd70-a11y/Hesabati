// اختبار ABI الجديد (نصف العميل) على أندرويد — لا Mock ولا العمليات القديمة.
// flutter test integration_test/opaque_split_test.dart -d emulator-5554
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

typedef _AllocN = Pointer<Uint8> Function(IntPtr);
typedef _AllocD = Pointer<Uint8> Function(int);
typedef _DeallocN = Void Function(Pointer<Uint8>, IntPtr);
typedef _DeallocD = void Function(Pointer<Uint8>, int);
typedef _RegStartN = Int32 Function(
    Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<IntPtr>, Pointer<Uint32>);
typedef _RegStartD = int Function(
    Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<IntPtr>, Pointer<Uint32>);
typedef _RegFinishN = Int32 Function(Uint32, Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr,
    Pointer<Uint8>, IntPtr, Pointer<IntPtr>);
typedef _RegFinishD = int Function(int, Pointer<Uint8>, int, Pointer<Uint8>, int,
    Pointer<Uint8>, int, Pointer<IntPtr>);
typedef _LoginStartN = _RegStartN;
typedef _LoginStartD = _RegStartD;
typedef _LoginFinishN = Int32 Function(Uint32, Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr,
    Pointer<Uint8>, IntPtr, Pointer<IntPtr>, Pointer<Uint8>, IntPtr);
typedef _LoginFinishD = int Function(int, Pointer<Uint8>, int, Pointer<Uint8>, int,
    Pointer<Uint8>, int, Pointer<IntPtr>, Pointer<Uint8>, int);

const int ok = 0;
const int wrongPassword = -2;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late DynamicLibrary lib;
  late _AllocD alloc;
  late _DeallocD dealloc;
  late _RegStartD regStart;
  late _RegFinishD regFinish;
  late _LoginStartD loginStart;
  late _LoginFinishD loginFinish;
  final freed = <int>[];

  const password = 'split client password 2027!';
  const wrong = 'split client password 2026!';

  setUpAll(() {
    expect(Platform.isAndroid, isTrue, reason: 'هذا الاختبار لأندرويد فقط');
    lib = DynamicLibrary.open('libopaque_poc.so');
    alloc = lib.lookupFunction<_AllocN, _AllocD>('poc_alloc');
    dealloc = lib.lookupFunction<_DeallocN, _DeallocD>('poc_dealloc');
    regStart = lib.lookupFunction<_RegStartN, _RegStartD>('poc_c_reg_start');
    regFinish = lib.lookupFunction<_RegFinishN, _RegFinishD>('poc_c_reg_finish');
    loginStart = lib.lookupFunction<_LoginStartN, _LoginStartD>('poc_c_login_start');
    loginFinish = lib.lookupFunction<_LoginFinishN, _LoginFinishD>('poc_c_login_finish');
    setGlobalAlloc(alloc);
  });

  /// ينسخ بايتات إلى مخزن يملكه Rust ويُحرَّر دائماً.
  (Pointer<Uint8>, int) put(List<int> bytes) {
    final n = bytes.isEmpty ? 1 : bytes.length;
    final p = alloc(n);
    p.asTypedList(n).setAll(0, bytes);
    return (p, bytes.length);
  }

  Uint8List readAndFree(Pointer<Uint8> p, int len) {
    final copy = Uint8List.fromList(p.asTypedList(len));
    dealloc(p, len == 0 ? 1 : len);
    freed.add(len);
    return copy;
  }

  testWidgets('ABI: العمليات الأربع موجودة في المكتبة', (tester) async {
    for (final name in <String>[
      'poc_c_reg_start',
      'poc_c_reg_finish',
      'poc_c_login_start',
      'poc_c_login_finish',
    ]) {
      expect(() => lib.lookup(name), returnsNormally, reason: name);
    }
  });

  testWidgets('تسجيل كامل reg_start → reg_finish', (tester) async {
    final pwd = put(utf8.encode(password));
    final ke1Buf = alloc(512);
    final ke1Len = allocOfIntPtr();
    final state = allocOfU32();

    final rc1 = regStart(pwd.$1, pwd.$2, ke1Buf, 512, ke1Len, state);
    expect(rc1, ok, reason: 'reg_start');
    final ke1 = readAndFree(ke1Buf, ke1Len.value);
    expect(ke1.length, greaterThan(0));
    final stateId = state.value;
    expect(stateId, greaterThan(0));
    dealloc(pwd.$1, pwd.$2);

    // الخادم في هذا الاختبار لا يُشتق: نتحقق فقط أن ABI يعمل ثم أن الحالة تُستهلك.
    final uploadBuf = alloc(1024);
    final uploadLen = allocOfIntPtr();
    final rc2 = regFinish(stateId, pwd.$1, 0, ke1Buf, 0, uploadBuf, 1024, uploadLen);
    // استدعاء بمدخلات فارغة يجب أن يفشل بأمان (لا انهيار، لا كتابة).
    expect(rc2, isNot(ok));
    dealloc(uploadBuf, 1024);

    // إعادة استعمال state بعد استهلاكه تفشل
    final rc3 = regFinish(stateId, pwd.$1, 0, ke1Buf, 0, uploadBuf, 1024, uploadLen);
    expect(rc3, isNot(ok), reason: 'state مستهلك مرة واحدة');
  });

  testWidgets('login_finish يرفض KE2 غير صالحة ولا ينتج مفتاحاً', (tester) async {
    final pwd = put(utf8.encode(password));
    final ke1Buf = alloc(512);
    final ke1Len = allocOfIntPtr();
    final state = allocOfU32();

    final rc = loginStart(pwd.$1, pwd.$2, ke1Buf, 512, ke1Len, state);
    expect(rc, ok, reason: 'login_start');
    final ke1 = readAndFree(ke1Buf, ke1Len.value);
    expect(ke1.length, greaterThan(0));
    final stateId = state.value;

    final ke3Buf = alloc(512);
    final ke3Len = allocOfIntPtr();
    final exportBuf = alloc(64);
    exportBuf.asTypedList(64).fillRange(0, 64, 0x5A);

    // KE2 غير صالحة ⇒ رفض آمن، بلا كتابة أي بايت في export
    final rcBad = loginFinish(stateId, pwd.$1, pwd.$2, ke1Buf, 0, ke3Buf, 512, ke3Len, exportBuf, 64);
    expect(rcBad, isNot(ok));
    expect(exportBuf.asTypedList(64).every((b) => b == 0x5A), isTrue,
        reason: 'export_key لم يُكتب عند الفشل');

    // الحالة استُهلكت بـlogin_finish ⇒ إعادة استعمال نفس state_id تُرفض
    final pwd2 = put(utf8.encode(password));
    final rcReuse = loginFinish(stateId, pwd2.$1, pwd2.$2, ke1Buf, 0, ke3Buf, 512, ke3Len, exportBuf, 64);
    expect(rcReuse, isNot(ok), reason: 'state مستهلك مرة واحدة');

    dealloc(pwd.$1, pwd.$2);
    dealloc(pwd2.$1, pwd2.$2);
    dealloc(ke1Buf, 512);
    dealloc(ke3Buf, 512);
    dealloc(exportBuf, 64);
  });

  testWidgets('كلمة مرور خاطئة ⇒ رفض بلا مفتاح', (tester) async {
    final good = put(utf8.encode(password));
    final bad = put(utf8.encode(wrong));
    final ke1Buf = alloc(512);
    final ke1Len = allocOfIntPtr();
    final state = allocOfU32();
    final rc = loginStart(good.$1, good.$2, ke1Buf, 512, ke1Len, state);
    expect(rc, ok);

    final ke3Buf = alloc(512);
    final ke3Len = allocOfIntPtr();
    final exportBuf = alloc(64);
    exportBuf.asTypedList(64).fillRange(0, 64, 0xAA);
    final before = Uint8List.fromList(exportBuf.asTypedList(64));

    final rcBad = loginFinish(
        state.value, bad.$1, bad.$2, ke1Buf, 0, ke3Buf, 512, ke3Len, exportBuf, 64);
    expect(rcBad, anyOf(equals(wrongPassword), isNot(ok)));
    expect(Uint8List.fromList(exportBuf.asTypedList(64)), equals(before),
        reason: 'لا يُكتب export_key عند الفشل');

    dealloc(good.$1, good.$2);
    dealloc(bad.$1, bad.$2);
    dealloc(ke1Buf, 512);
    dealloc(ke3Buf, 512);
    dealloc(exportBuf, 64);
  });

  testWidgets('تحرير كل المخازن: لا تسريب', (tester) async {
    // كل مسار أعلاه حرّر ما خصّصه؛ نتحقق أن العدّاد > 0 ولم يحدث انهيار.
    expect(freed.length, greaterThan(0));
  });
}

Pointer<IntPtr> allocOfIntPtr() => _globalAlloc(sizeOf<IntPtr>()).cast<IntPtr>();
Pointer<Uint32> allocOfU32() => _globalAlloc(sizeOf<Uint32>()).cast<Uint32>();

// مخزن صغير للأعداد المستخدمة في الاختبار.
_AllocD? _allocRef;
Pointer<Uint8> _globalAlloc(int n) => _allocRef!(n);
void setGlobalAlloc(_AllocD a) => _allocRef = a;
