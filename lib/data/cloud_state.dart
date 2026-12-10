import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// حالة الحساب السحابي — ثلاث حالات صريحة لا رابعة.
///
/// `localOnly`         : لا حساب سحابي إطلاقاً. التطبيق محلي 100%.
/// `cloudSetupPending` : الحساب السحابي أُنشئ على الخادم، لكن **غلاف MK لم يُحفظ**.
///                       لا يمكن استرجاع الحساب على جهاز آخر في هذه الحالة.
/// `cloudReady`        : الغلاف محفوظ ومُتحقَّق من إمكانية جلبه.
enum CloudState { localOnly, cloudSetupPending, cloudReady }

/// حالة كاملة تُعرض في الإعدادات — لا استنتاج ولا ادّعاء.
class CloudSnapshot {
  final CloudState state;
  final String? user;
  final DateTime? lastSyncAt;
  final int pendingOps;
  final String? lastError;

  const CloudSnapshot({
    required this.state,
    this.user,
    this.lastSyncAt,
    this.pendingOps = 0,
    this.lastError,
  });

  bool get isReady => state == CloudState.cloudReady;
  bool get needsAttention => state == CloudState.cloudSetupPending;

  CloudSnapshot copyWith({
    CloudState? state,
    String? user,
    DateTime? lastSyncAt,
    int? pendingOps,
    String? lastError,
    bool clearError = false,
  }) =>
      CloudSnapshot(
        state: state ?? this.state,
        user: user ?? this.user,
        lastSyncAt: lastSyncAt ?? this.lastSyncAt,
        pendingOps: pendingOps ?? this.pendingOps,
        lastError: clearError ? null : (lastError ?? this.lastError),
      );
}

/// تخزين آمن صغير: رمز الجلسة والحالة ووقت آخر مزامنة.
///
/// لا يُحفظ هنا إطلاقاً: كلمة مرور OPAQUE، ولا MK، ولا export_key.
abstract class CloudStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// التخزين الحقيقي على الجهاز (Keychain/Keystore عبر النظام).
class SecureCloudStore implements CloudStore {
  SecureCloudStore([FlutterSecureStorage? storage])
      : _s = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _s;

  @override
  Future<String?> read(String key) => _s.read(key: key);

  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _s.delete(key: key);
}

/// أسماء المفاتيح — مركزية لتسهيل التدقيق.
class CloudKeys {
  static const state = 'hesabati.cloud.state';
  static const user = 'hesabati.cloud.user';
  static const session = 'hesabati.cloud.session';
  static const lastSync = 'hesabati.cloud.last_sync';
  /// حزمة المفاتيح **المغلقة بكلمة المرور** (JSON) — تُستخدم لإعادة رفع الغلاف.
  /// ليست MK ولا export_key؛ لكنها تُحفظ في التخزين الآمن على كل حال.
  static const localKeys = 'hesabati.cloud.local_keys';
  static const pendingOps = 'hesabati.cloud.pending';
}

/// قراءة/كتابة الحالة فوق التخزين الآمن.
class CloudStateCodec {
  const CloudStateCodec(this.store);

  final CloudStore store;

  static CloudState parse(String? raw) {
    switch (raw) {
      case 'cloud_ready':
        return CloudState.cloudReady;
      case 'cloud_setup_pending':
        return CloudState.cloudSetupPending;
      default:
        return CloudState.localOnly;
    }
  }

  static String encode(CloudState s) => switch (s) {
        CloudState.cloudReady => 'cloud_ready',
        CloudState.cloudSetupPending => 'cloud_setup_pending',
        CloudState.localOnly => 'local_only',
      };

  Future<CloudState> readState() async => parse(await store.read(CloudKeys.state));

  Future<void> setState(CloudState s) => store.write(CloudKeys.state, encode(s));

  Future<String?> readUser() => store.read(CloudKeys.user);

  Future<void> setUser(String user) => store.write(CloudKeys.user, user);

  Future<DateTime?> readLastSync() async {
    final raw = await store.read(CloudKeys.lastSync);
    if (raw == null) return null;
    return DateTime.tryParse(raw);
  }

  Future<void> setLastSync(DateTime at) =>
      store.write(CloudKeys.lastSync, at.toUtc().toIso8601String());

  Future<String?> readSession() => store.read(CloudKeys.session);

  Future<void> setSession(String token) => store.write(CloudKeys.session, token);

  Future<void> clearSession() => store.delete(CloudKeys.session);

  Future<void> setLocalKeys(String json) => store.write(CloudKeys.localKeys, json);

  Future<String?> readLocalKeys() => store.read(CloudKeys.localKeys);

  Future<void> deleteUser() => store.delete(CloudKeys.user);

  /// تصدير حالة قابلة للعرض فقط — بلا أي سرّ.
  String toJson(CloudSnapshot s) => jsonEncode({
        'state': encode(s.state),
        'user': s.user,
        'last_sync': s.lastSyncAt?.toUtc().toIso8601String(),
        'pending': s.pendingOps,
      });
}

/// سطر حالة المزامنة كما تعرضه البطاقة — دالة نقية، ومُختبرة.
///
/// القاعدة الصارمة: كلمة «متزامن» لا تُعرض إطلاقاً خارج `cloudReady`،
/// ولا تُعرض إذا لم تُقرأ قائمة الانتظار فعلياً.
class CloudStatusLine {
  const CloudStatusLine._();

  static const String unknown =
      'الحالة: غير معروفة (لم تُقرأ قائمة الانتظار)';
  static const String synced = 'الحالة: متزامن';

  static String pending(int count) => 'الحالة: $count عملية بانتظار الإرسال';

  /// يعيد `null` عندما لا يجوز عرض أي ادّعاء عن المزامنة.
  static String? of({required CloudState state, required int? pendingOps}) {
    if (state != CloudState.cloudReady) return null;
    if (pendingOps == null) return unknown;
    if (pendingOps == 0) return synced;
    return pending(pendingOps);
  }
}
