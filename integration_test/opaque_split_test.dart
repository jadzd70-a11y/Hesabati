// دورة OPAQUE كاملة (عميل + خادم) عبر ABI الحقيقي على أندرويد — لا Mock.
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

typedef _CRegStartN = Int32 Function(
    Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<IntPtr>, Pointer<Uint32>);
typedef _CRegStartD = int Function(
    Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<IntPtr>, Pointer<Uint32>);
typedef _CRegFinishN = Int32 Function(
    Uint32, Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<IntPtr>);
typedef _CRegFinishD = int Function(
    int, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<IntPtr>);
typedef _CLoginFinishN = Int32 Function(Uint32, Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr,
    Pointer<Uint8>, IntPtr, Pointer<IntPtr>, Pointer<Uint8>, IntPtr);
typedef _CLoginFinishD = int Function(int, Pointer<Uint8>, int, Pointer<Uint8>, int,
    Pointer<Uint8>, int, Pointer<IntPtr>, Pointer<Uint8>, int);

typedef _SRegStartN = Int32 Function(
    Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr, Pointer<IntPtr>);
typedef _SRegStartD = int Function(
    Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<Uint8>, int, Pointer<IntPtr>);
typedef _SRegFinishN = Int32 Function(Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr);
typedef _SRegFinishD = int Function(Pointer<Uint8>, int, Pointer<Uint8>, int);
typedef _SLoginStartN = Int32 Function(Pointer<Uint8>, IntPtr, Pointer<Uint8>, IntPtr,
    Pointer<Uint8>, IntPtr, Pointer<IntPtr>, Pointer<Uint32>);
typedef _SLoginStartD = int Function(Pointer<Uint8>, int, Pointer<Uint8>, int,
    Pointer<Uint8>, int, Pointer<IntPtr>, Pointer<Uint32>);
typedef _SLoginFinishN = Int32 Function(Uint32, Pointer<Uint8>, IntPtr);
typedef _SLoginFinishD = int Function(int, Pointer<Uint8>, int);

const int ok = 0;
const int wrongPassword = -2;

/// مخزن يملكه Rust — يُحرَّر مرة واحدة فقط، وفي نهاية الاختبار.
class Buf {
  final Pointer<Uint8> p;
  final int cap;
  bool freed = false;
  Buf(this.p, this.cap);
  Uint8List get bytes => p.asTypedList(cap);
  Pointer<IntPtr> get asLen => p.cast<IntPtr>();
  Pointer<Uint32> get asU32 => p.cast<Uint32>();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late DynamicLibrary lib;
  late _AllocD alloc;
  late _DeallocD dealloc;
  late _CRegStartD cRegStart;
  late _CRegFinishD cRegFinish;
  late _CRegStartD cLoginStart;
  late _CLoginFinishD cLoginFinish;
  late _SRegStartD sRegStart;
  late _SRegFinishD sRegFinish;
  late _SLoginStartD sLoginStart;
  late _SLoginFinishD sLoginFinish;

  final live = <Buf>[];

  const password = 'split cycle password 2027!';
  const wrong = 'split cycle password 2026!';
  const userName = 'ffi-test-user';

  Buf reserve({List<int>? data, int cap = 1024}) {
    final p = alloc(cap);
    p.asTypedList(cap).fillRange(0, cap, 0);
    if (data != null && data.isNotEmpty) p.asTypedList(data.length).setAll(0, data);
    final b = Buf(p, cap);
    live.add(b);
    return b;
  }

  Buf text(String s) => reserve(data: utf8.encode(s), cap: utf8.encode(s).length + 1);

  void releaseAll() {
    for (final b in live) {
      if (!b.freed) {
        dealloc(b.p, b.cap);
        b.freed = true;
      }
    }
    live.clear();
  }

  setUpAll(() {
    expect(Platform.isAndroid, isTrue, reason: 'هذا الاختبار لأندرويد فقط');
    lib = DynamicLibrary.open('libopaque_poc.so');
    alloc = lib.lookupFunction<_AllocN, _AllocD>('poc_alloc');
    dealloc = lib.lookupFunction<_DeallocN, _DeallocD>('poc_dealloc');
    cRegStart = lib.lookupFunction<_CRegStartN, _CRegStartD>('poc_c_reg_start');
    cRegFinish = lib.lookupFunction<_CRegFinishN, _CRegFinishD>('poc_c_reg_finish');
    cLoginStart = lib.lookupFunction<_CRegStartN, _CRegStartD>('poc_c_login_start');
    cLoginFinish = lib.lookupFunction<_CLoginFinishN, _CLoginFinishD>('poc_c_login_finish');
    sRegStart = lib.lookupFunction<_SRegStartN, _SRegStartD>('poc_s_reg_start');
    sRegFinish = lib.lookupFunction<_SRegFinishN, _SRegFinishD>('poc_s_reg_finish');
    sLoginStart = lib.lookupFunction<_SLoginStartN, _SLoginStartD>('poc_s_login_start');
    sLoginFinish = lib.lookupFunction<_SLoginFinishN, _SLoginFinishD>('poc_s_login_finish');
  });

  tearDown(releaseAll);

  testWidgets('العمليات الثمانية موجودة في المكتبة', (tester) async {
    for (final n in <String>[
      'poc_c_reg_start', 'poc_c_reg_finish', 'poc_c_login_start', 'poc_c_login_finish',
      'poc_s_reg_start', 'poc_s_reg_finish', 'poc_s_login_start', 'poc_s_login_finish',
    ]) {
      expect(() => lib.lookup(n), returnsNormally, reason: n);
    }
  });

  testWidgets('دورة كاملة: تسجيل ثم دخول ثم export 64 بايت', (tester) async {
    final pwd = text(password);
    final user = text(userName);

    // 1) c_reg_start
    final ke1 = reserve();
    final ke1Len = reserve(cap: 8);
    final cState = reserve(cap: 8);
    expect(cRegStart(pwd.p, pwd.cap - 1, ke1.p, ke1.cap, ke1Len.asLen, cState.asU32), ok,
        reason: 'c_reg_start');
    final ke1Bytes = Uint8List.fromList(ke1.p.asTypedList(ke1Len.asLen.value));
    expect(ke1Bytes.length, greaterThan(0));

    // 2) s_reg_start
    final regResp = reserve();
    final regRespLen = reserve(cap: 8);
    expect(
        sRegStart(user.p, userName.length, ke1.p, ke1Bytes.length, regResp.p, regResp.cap,
            regRespLen.asLen),
        ok,
        reason: 's_reg_start');

    // 3) c_reg_finish
    final upload = reserve();
    final uploadLen = reserve(cap: 8);
    expect(
        cRegFinish(cState.asU32.value, pwd.p, pwd.cap - 1, regResp.p, regRespLen.asLen.value,
            upload.p, upload.cap, uploadLen.asLen),
        ok,
        reason: 'c_reg_finish');

    // 4) s_reg_finish
    expect(
        sRegFinish(user.p, userName.length, upload.p, uploadLen.asLen.value),
        ok,
        reason: 's_reg_finish');

    // 5) c_login_start
    final lke1 = reserve();
    final lke1Len = reserve(cap: 8);
    final lState = reserve(cap: 8);
    expect(cLoginStart(pwd.p, pwd.cap - 1, lke1.p, lke1.cap, lke1Len.asLen, lState.asU32), ok,
        reason: 'c_login_start');

    // 6) s_login_start ⇒ KE2
    final ke2 = reserve();
    final ke2Len = reserve(cap: 8);
    final sState = reserve(cap: 8);
    expect(
        sLoginStart(user.p, userName.length, lke1.p, lke1Len.asLen.value, ke2.p, ke2.cap,
            ke2Len.asLen, sState.asU32),
        ok,
        reason: 's_login_start');

    // 7) c_login_finish ⇒ KE3 + export
    final ke3 = reserve();
    final ke3Len = reserve(cap: 8);
    final export = reserve(cap: 64);
    expect(
        cLoginFinish(lState.asU32.value, pwd.p, pwd.cap - 1, ke2.p, ke2Len.asLen.value, ke3.p,
            ke3.cap, ke3Len.asLen, export.p, 64),
        ok,
        reason: 'c_login_finish');
    expect(ke3Len.asLen.value, greaterThan(0), reason: 'KE3 غير فارغة');
    final exportBytes = Uint8List.fromList(export.p.asTypedList(64));
    expect(exportBytes.every((b) => b == 0), isFalse, reason: 'export_key مكتوب');

    // 8) s_login_finish
    expect(sLoginFinish(sState.asU32.value, ke3.p, ke3Len.asLen.value), ok,
        reason: 's_login_finish');

    // إعادة استعمال state الخادم تُرفض
    expect(sLoginFinish(sState.asU32.value, ke3.p, ke3Len.asLen.value), isNot(ok),
        reason: 'server state مستهلك مرة واحدة');

    // إعادة استعمال state العميل تُرفض
    final again = reserve(cap: 8);
    expect(
        cLoginFinish(lState.asU32.value, pwd.p, pwd.cap - 1, ke2.p, ke2Len.asLen.value, ke3.p,
            ke3.cap, ke3Len.asLen, export.p, 64),
        isNot(ok),
        reason: 'client state مستهلك مرة واحدة');
    expect(again.cap, 8);
  });

  testWidgets('export_key ثابت بين دخولين مستقلين (خاصية OPAQUE)', (tester) async {
    final pwd = text(password);
    final user = text(userName);

    List<int> login() {
      final ke1 = reserve();
      final ke1Len = reserve(cap: 8);
      final st = reserve(cap: 8);
      expect(cLoginStart(pwd.p, pwd.cap - 1, ke1.p, ke1.cap, ke1Len.asLen, st.asU32), ok);
      final ke2 = reserve();
      final ke2Len = reserve(cap: 8);
      final sst = reserve(cap: 8);
      expect(
          sLoginStart(user.p, userName.length, ke1.p, ke1Len.asLen.value, ke2.p, ke2.cap,
              ke2Len.asLen, sst.asU32),
          ok);
      final ke3 = reserve();
      final ke3Len = reserve(cap: 8);
      final exp = reserve(cap: 64);
      expect(
          cLoginFinish(st.asU32.value, pwd.p, pwd.cap - 1, ke2.p, ke2Len.asLen.value, ke3.p,
              ke3.cap, ke3Len.asLen, exp.p, 64),
          ok);
      expect(sLoginFinish(sst.asU32.value, ke3.p, ke3Len.asLen.value), ok);
      return Uint8List.fromList(exp.p.asTypedList(64));
    }

    final a = login();
    final b = login();
    expect(a.length, 64);
    expect(a, equals(b), reason: 'export_key مستقر عبر تسجيل الدخول');
  });

  testWidgets('كلمة مرور خاطئة تُرفض ولا تنتج مفتاحاً', (tester) async {
    final good = text(password);
    final bad = text(wrong);
    final user = text(userName);

    final ke1 = reserve();
    final ke1Len = reserve(cap: 8);
    final st = reserve(cap: 8);
    expect(cLoginStart(bad.p, bad.cap - 1, ke1.p, ke1.cap, ke1Len.asLen, st.asU32), ok);
    final ke2 = reserve();
    final ke2Len = reserve(cap: 8);
    final sst = reserve(cap: 8);
    expect(
        sLoginStart(user.p, userName.length, ke1.p, ke1Len.asLen.value, ke2.p, ke2.cap,
            ke2Len.asLen, sst.asU32),
        ok);

    final ke3 = reserve();
    final ke3Len = reserve(cap: 8);
    final exp = reserve(cap: 64);
    exp.bytes.fillRange(0, 64, 0x7E);
    final rc = cLoginFinish(st.asU32.value, bad.p, bad.cap - 1, ke2.p, ke2Len.asLen.value, ke3.p,
        ke3.cap, ke3Len.asLen, exp.p, 64);
    expect(rc, anyOf(equals(wrongPassword), isNot(ok)));
    expect(exp.bytes.every((b) => b == 0x7E), isTrue, reason: 'لا يُكتب export_key عند الفشل');

    // الخادم أيضاً يرفض أي KE3 تالٍ
    expect(sLoginFinish(sst.asU32.value, ke3.p, 0), isNot(ok));
    expect(good.cap, greaterThan(0));
  });

  testWidgets('مدخلات غير صالحة لا تُسقط العملية', (tester) async {
    final pwd = text(password);
    final empty = reserve(cap: 1);
    final out = reserve();
    final outLen = reserve(cap: 8);
    final st = reserve(cap: 8);

    // OPAQUE لا يفرض سياسة كلمة مرور: السلسلة الفارغة مدخل بروتوكولي صالح.
    // السياسة (10 محارف + حرف + رقم) تُفرض في `PasswordFlow.validatePassword`
    // قبل الوصول إلى البروتوكول — وهذا مكانها الصحيح.
    expect(cLoginStart(empty.p, 0, out.p, out.cap, outLen.asLen, st.asU32), ok,
        reason: 'البروتوكول يقبل المدخل؛ السياسة طبقة أعلى');
    expect(cRegStart(pwd.p, pwd.cap - 1, out.p, 1, outLen.asLen, st.asU32), isNot(ok),
        reason: 'مخزن صغير جداً');
    final sst = reserve(cap: 8);
    expect(sLoginFinish(999999, out.p, 0), isNot(ok), reason: 'state غير معروف');
    expect(sst.cap, 8);
  });
}
