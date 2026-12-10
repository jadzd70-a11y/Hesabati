import 'dart:typed_data';

import '../crypto/keyring.dart';
import 'key_wrap.dart';
import 'password_flow.dart';
import 'remote_auth.dart';

/// النواة العميلية لـ OPAQUE — تُنفَّذ في الإنتاج عبر Rust/dart:ffi،
/// وفي الاختبار عبر بديل مطابق للعقد. كلها بايتات، لا نصوص سرّية.
abstract class OpaqueClient {
  /// يبدأ التسجيل ويعيد (state, KE1).
  Future<({String state, List<int> ke1})> registerStart(String password);

  /// يُكمل التسجيل ويكشف الحساب: يعيد (upload, exportKey).
  Future<({List<int> upload, Uint8List exportKey})> registerFinish({
    required String state,
    required String password,
    required List<int> ke2,
  });

  /// يبدأ الدخول ويعيد (state, KE1).
  Future<({String state, List<int> ke1})> loginStart(String password);

  /// يُكمل الدخول ويعيد (KE3, exportKey).
  Future<({List<int> ke3, Uint8List exportKey})> loginFinish({
    required String state,
    required String password,
    required List<int> ke2,
  });
}

class OpaqueAuthError implements Exception {
  final String code;
  const OpaqueAuthError(this.code);
  @override
  String toString() => 'OpaqueAuthError($code)';
}

/// إنشاء حساب ودخول حقيقيان: OPAQUE يحمل كلمة المرور، وكلمة المرور نفسها
/// تلفّ MK محلياً. الخادم يرى بايتات البروتوكول فقط.
class OpaqueAccountService {
  final RemoteAuth remote;
  final OpaqueClient opaque;

  const OpaqueAccountService({required this.remote, required this.opaque});

  /// 1) تسجيل: FFI → registerStart → registerFinish → أغلفة MK.
  Future<({WrappedKeySet keys, String recoveryKeyText, Uint8List exportKey})> createAccount({
    required String user,
    required String password,
  }) async {
    final start = await opaque.registerStart(password);
    final ke2 = await remote.registerStart(user: user, ke1: start.ke1);
    if (ke2 == null) throw const OpaqueAuthError('server_rejected_registration');

    final fin = await opaque.registerFinish(state: start.state, password: password, ke2: ke2);
    final stored = await remote.registerFinish(
      user: user,
      upload: fin.upload,
      record: '',
    );
    if (!stored) throw const OpaqueAuthError('verifier_not_stored');

    // كلمة السر نفسها تُلفّ MK. لوحة المفاتيح لم تُرسل: البروتوكول فقط.
    final enrolled = PasswordFlow.enroll(password: password, userId: user);
    return (
      keys: enrolled.keys,
      recoveryKeyText: enrolled.recoveryKeyText,
      exportKey: fin.exportKey,
    );
  }

  /// الخطوة 1 من التسجيل السحابي: يُنشئ الحساب ويعيد الحزمة المحلية + جلسة،
  /// **بلا رفع أي شيء**. الفصل مقصود: لو فشل الرفع لاحقاً تبقى الحزمة المحلية.
  Future<
      ({
        WrappedKeySet keys,
        String recoveryKeyText,
        String token,
        Uint8List exportKey,
      })> registerAccount({
    required String user,
    required String password,
  }) async {
    final start = await opaque.registerStart(password);
    final ke2 = await remote.registerStart(user: user, ke1: start.ke1);
    if (ke2 == null) throw const OpaqueAuthError('server_rejected_registration');

    final fin = await opaque.registerFinish(state: start.state, password: password, ke2: ke2);
    final stored = await remote.registerFinishWithSession(user: user, upload: fin.upload);
    if (!stored.ok) throw const OpaqueAuthError('verifier_not_stored');

    final enrolled = PasswordFlow.enroll(password: password, userId: user);
    final login = await loginForWrap(user: user, password: password);
    return (
      keys: enrolled.keys,
      recoveryKeyText: enrolled.recoveryKeyText,
      token: login.token,
      exportKey: login.exportKey,
    );
  }

  /// الخطوة 2: يحفظ غلاف MK على الخادم بجلسة صالحة. آمن للتكرار (upsert).
  Future<bool> uploadWrap({
    required String user,
    required String token,
    required Uint8List exportKey,
    required Uint8List masterKey,
  }) async {
    final blob = MkWrap.wrapFromExport(
      masterKey: masterKey,
      exportKey: exportKey,
      userId: user,
    );
    final ok = await remote.putWrap(token: token, blob: blob);
    if (!ok) return false;
    // تحقق فعلي من إمكانية الجلب.
    return await remote.getWrap(token: token) == blob;
  }

  /// تسجيل يرفع غلاف MK مشفَّراً بمفتاح مشتق من `export_key`.
  ///
  /// مفتاح التغليف لا يعرفه الخادم: يُشتق على الجهاز من نتيجة المصافحة.
  /// الغلاف يُرفع بجلسة صادرة عن التسجيل نفسه — بلا كلمة مرور على السلك.
  Future<({WrappedKeySet keys, String recoveryKeyText, String token})> createAccountWithWrap({
    required String user,
    required String password,
  }) async {
    final start = await opaque.registerStart(password);
    final ke2 = await remote.registerStart(user: user, ke1: start.ke1);
    if (ke2 == null) throw const OpaqueAuthError('server_rejected_registration');

    final fin = await opaque.registerFinish(state: start.state, password: password, ke2: ke2);
    final stored = await remote.registerFinishWithSession(user: user, upload: fin.upload);
    if (!stored.ok) throw const OpaqueAuthError('verifier_not_stored');

    final enrolled = PasswordFlow.enroll(password: password, userId: user);

    // مصافحة كاملة لإنتاج export_key (لا يُرسل ولا يُخزَّن على الخادم).
    final login = await loginForWrap(user: user, password: password);
    final blob = MkWrap.wrapFromExport(
      masterKey: enrolled.masterKey,
      exportKey: login.exportKey,
      userId: user,
    );
    final uploaded = await remote.putWrap(token: login.token, blob: blob);
    if (!uploaded) throw const OpaqueAuthError('wrap_not_stored');

    return (
      keys: enrolled.keys,
      recoveryKeyText: enrolled.recoveryKeyText,
      token: login.token,
    );
  }

  /// استعادة MK على جهاز جديد — بلا أي كلمة مرور مخزَّنة على الخادم:
  /// دخول OPAQUE ⇒ export_key ⇒ فتح غلاف MK المرفوع.
  Future<Uint8List> restoreWithWrap({
    required String user,
    required String password,
  }) async {
    final login = await loginForWrap(user: user, password: password);
    final blob = await remote.getWrap(token: login.token);
    if (blob == null) throw const OpaqueAuthError('wrap_missing');
    return MkWrap.unwrapFromExport(blob: blob, exportKey: login.exportKey, userId: user);
  }

  /// مصافحة دخول كاملة تعيد رمز الجلسة و`export_key` (يبقى محلياً).
  Future<({String token, Uint8List exportKey})> loginForWrap({
    required String user,
    required String password,
  }) async {
    final start = await opaque.loginStart(password);
    final began = await remote.loginStart(user: user, ke1: start.ke1);
    if (began == null) throw const OpaqueAuthError('credentials_rejected');

    final fin = await opaque.loginFinish(
      state: start.state,
      password: password,
      ke2: began.ke2,
    );
    final done = await remote.loginFinishWithSession(flow: began.flow, ke3: fin.ke3);
    if (!done.ok) throw const OpaqueAuthError('credentials_rejected');
    if (done.token == null) throw const OpaqueAuthError('session_not_issued');
    return (token: done.token!, exportKey: fin.exportKey);
  }

  /// 2) دخول: loginStart → FFI → loginFinish. لا فتح حساب قبل موافقة الخادم.
  Future<Uint8List> signIn({
    required String user,
    required String password,
    required WrappedKeySet keys,
  }) async =>
      (await signInWithExport(user: user, password: password, keys: keys)).mk;

  /// نفس الدخول، لكنه يعيد أيضاً `export_key` — لاشتقاق مفتاح تغليف MK
  /// (`MkWrap.deriveKey`) بعد المصادقة فقط. الخادم لا يراه أبداً.
  Future<({Uint8List mk, Uint8List exportKey})> signInWithExport({
    required String user,
    required String password,
    required WrappedKeySet keys,
  }) async {
    final start = await opaque.loginStart(password);
    final began = await remote.loginStart(user: user, ke1: start.ke1);
    if (began == null) throw const OpaqueAuthError('credentials_rejected');

    final fin = await opaque.loginFinish(
      state: start.state,
      password: password,
      ke2: began.ke2,
    );
    final accepted = await remote.loginFinish(flow: began.flow, ke3: fin.ke3);
    if (!accepted) throw const OpaqueAuthError('credentials_rejected');

    // لا نفتح MK قبل موافقة الخادم — والفتح يثبت أن export key يُشتق من نفس
    // كلمة المرور التي تحمي MK.
    final mk = PasswordFlow.tryOpen(keys: keys, password: password, userId: user);
    if (mk == null) throw const OpaqueAuthError('mk_unwrap_failed');
    return (mk: mk, exportKey: fin.exportKey);
  }
}
