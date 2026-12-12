import 'dart:convert';
import 'dart:typed_data';

import '../crypto/keyring.dart';
import 'cloud_state.dart';
import 'key_wrap.dart';
import 'opaque_account_service.dart';
import 'password_flow.dart';

/// خطأ سحابي قابل للعرض — برمز ثابت تترجمه الواجهة، وبلا أي مادة سرّية.
class CloudError implements Exception {
  final String code;
  const CloudError(this.code);
  @override
  String toString() => 'CloudError($code)';
}

/// مدير الحساب السحابي (OPAQUE) — محلي افتراضي، وسحابي اختياري.
///
/// قواعد صارمة:
///  * لا تسجيل سحابي مكرر: `cloud_ready` لا يُسجَّل مرة أخرى إطلاقاً.
///  * `cloud_setup_pending` يعني: الحساب موجود على الخادم **بلا غلاف MK** ⇒
///    يُسمح فقط بإعادة رفع الغلاف عبر دخول (login)، لا تسجيل (register).
///  * لا يُعلن `cloud_ready` إلا بعد جلب الغلاف فعلياً ومطابقته.
///  * لا يُحذف أي شيء محلي عند أي فشل.
class CloudAccountManager {
  CloudAccountManager({required this.service, required this.codec});

  final OpaqueAccountService service;
  final CloudStateCodec codec;

  Future<CloudSnapshot> snapshot({int pendingOps = 0, String? error}) async {
    final state = await codec.readState();
    return CloudSnapshot(
      state: state,
      user: await codec.readUser(),
      lastSyncAt: await codec.readLastSync(),
      pendingOps: pendingOps,
      lastError: error,
    );
  }

  /// تفعيل الحساب السحابي (المستخدم يطلبه صراحةً من الإعدادات).
  ///
  /// عند أي فشل في رفع الغلاف: الحالة تصبح `cloud_setup_pending`، وتُرفع
  /// استثناءات صريحة — لا نجاح صامت، ولا حذف لأي شيء محلي.
  Future<CloudSnapshot> enable({
    required String user,
    required String password,
  }) async {
    final state = await codec.readState();
    if (state == CloudState.cloudReady) {
      return snapshot(); // لا إعادة تسجيل أبداً
    }
    if (state == CloudState.cloudSetupPending) {
      // الحساب السحابي قائم؛ المطلوب إعادة رفع الغلاف فقط.
      throw const CloudError('setup_pending_use_retry');
    }

    late final ({WrappedKeySet keys, String recoveryKeyText, String token, Uint8List exportKey}) reg;
    try {
      reg = await service.registerAccount(user: user, password: password);
    } on OpaqueAuthError catch (e) {
      // فشل التسجيل نفسه: لا حساب سحابي أُنشئ، والحالة تبقى محلية.
      throw CloudError(e.code);
    }

    // من هنا: الحساب السحابي موجود. نحفظ الحزمة المحلية أولاً كي لا تُفقد.
    await codec.setUser(user);
    await codec.setSession(reg.token);
    await codec.setLocalKeys(jsonEncode(reg.keys.toJson()));

    try {
      final uploaded = await service.uploadWrap(
        user: user,
        token: reg.token,
        exportKey: reg.exportKey,
        masterKey: _masterKeyOf(reg.keys, password, user),
      );
      if (!uploaded) throw const CloudError('wrap_not_uploaded');
    } on CloudError catch (e) {
      await codec.setState(CloudState.cloudSetupPending);
      await codec.clearSession();
      throw e;
    }

    await codec.setState(CloudState.cloudReady);
    await codec.setLastSync(DateTime.now());
    return snapshot();
  }

  /// يفتح MK من الحزمة المحلية المشفّرة بكلمة المرور (لا يُعاد توليده).
  Uint8List _masterKeyOf(WrappedKeySet keys, String password, String user) {
    final mk = PasswordFlow.tryOpen(keys: keys, password: password, userId: user);
    if (mk == null) throw const CloudError('local_key_unavailable');
    return mk;
  }

  /// إعادة المحاولة بعد فشل رفع الغلاف — **بلا تسجيل جديد**.
  ///
  /// MK يُفتح من الحزمة المحلية المشفّرة بكلمة المرور (لا يُعاد توليده)،
  /// ثم يُلفّ بمفتاح مشتق من `export_key` من مصافحة دخول جديدة ويُرفع.
  Future<CloudSnapshot> retry({
    required String user,
    required String password,
    WrappedKeySet? keys,
  }) async {
    final set = keys ?? await _storedKeys();
    if (set == null) throw const CloudError('local_keys_missing');
    final mk = PasswordFlow.tryOpen(keys: set, password: password, userId: user);
    if (mk == null) throw const CloudError('local_key_unavailable');

    final login = await service.loginForWrap(user: user, password: password);
    final blob = MkWrap.wrapFromExport(
      masterKey: mk,
      exportKey: login.exportKey,
      userId: user,
    );
    final uploaded = await service.remote.putWrap(token: login.token, blob: blob);
    if (!uploaded) throw const CloudError('wrap_not_uploaded');

    final back = await service.remote.getWrap(token: login.token);
    if (back != blob) throw const CloudError('wrap_not_verified');

    await codec.setUser(user);
    await codec.setSession(login.token);
    await codec.setState(CloudState.cloudReady);
    await codec.setLastSync(DateTime.now());
    return snapshot();
  }

  /// استرجاع MK على تثبيت ثانٍ مستقل.
  ///
  /// لا يعمل إن لم يكن الغلاف محفوظاً — نرفض بوضوح بدل ادّعاء إمكانية
  /// إعادة توليد MK من كلمة المرور.
  Future<Uint8List> restore({
    required String user,
    required String password,
  }) async {
    final state = await codec.readState();
    if (state == CloudState.cloudSetupPending) {
      throw const CloudError('wrap_not_uploaded');
    }
    try {
      final mk = await service.restoreWithWrap(user: user, password: password);
      await codec.setUser(user);
      await codec.setState(CloudState.cloudReady);
      return mk;
    } on OpaqueAuthError catch (e) {
      if (e.code == 'wrap_missing') throw const CloudError('wrap_not_uploaded');
      throw CloudError(e.code);
    }
  }

  Future<WrappedKeySet?> _storedKeys() async {
    final raw = await codec.readLocalKeys();
    if (raw == null) return null;
    try {
      return WrappedKeySet.fromJson(jsonDecode(raw) as Map<String, Object?>);
    } catch (_) {
      return null;
    }
  }

  /// تُستدعى بعد كل جولة مزامنة ناجحة فقط.
  Future<void> markSynced(DateTime at) => codec.setLastSync(at);

  /// خروج سحابي: يمسح الجلسة والحالة السحابية فقط.
  /// **لا يمسّ** MK ولا البيانات المحلية ولا PIN.
  Future<void> signOut() async {
    await codec.clearSession();
    await codec.deleteUser();
    await codec.setState(CloudState.localOnly);
  }
}
