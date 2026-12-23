/// التحقق من حساب المالك — القرار يأتي من الخادم (`public.is_owner()`).
///
/// لا مقارنة بريد ولا إخفاء أزرار: العميل يسأل الخادم بتوكن المستخدم نفسه،
/// والخادم يقرأ `owner_identities` المرتبطة بـ`auth.uid()`. النتيجة تُربط
/// محلياً في `_sync_state` كي تعمل الصفحتان بلا إنترنت، لكن **الربط لا يُنشأ
/// من العدم**: لا بد من تحقق ناجح مرة واحدة على الأقل.
library;

import '../data/app_database.dart';
import '../data/owner_access.dart';
import 'account_service.dart';
import 'http_transport.dart';

class OwnerService {
  OwnerService({required this.rest, required this.service});

  final SupabaseRestClient rest;
  final DatabaseService service;

  /// يتحقق من الخادم ويربط/يفكّ الربط محلياً.
  ///
  /// * الخادم قال «نعم» ⇒ ربط الهوية + حالة مالك.
  /// * الخادم قال «لا» ⇒ فكّ الربط فوراً (حساب آخر على نفس الجهاز لا يرى شيئاً).
  /// * تعذّر الاتصال ⇒ يبقى الربط السابق صالحاً لهذه الهوية فقط (وضع بلا إنترنت).
  Future<OwnerStatus> verify({required String userId, required String accessToken}) async {
    final db = await service.database;
    if (userId.isEmpty || accessToken.isEmpty) {
      await OwnerAccess.clear(db);
      return const OwnerStatus(isOwner: false);
    }

    try {
      final ok = await rest.rpcIsOwner(accessToken: accessToken);
      if (ok) {
        await OwnerAccess.bind(db, userId);
        return OwnerStatus(isOwner: true, userId: userId, verifiedAt: DateTime.now());
      }
      await OwnerAccess.clear(db);
      return OwnerStatus(isOwner: false, userId: userId, verifiedAt: DateTime.now());
    } catch (e) {
      final bound = await OwnerAccess.boundOwner(db);
      if (bound != null && bound == userId) {
        // بلا إنترنت: نثق بالتحقق الناجح السابق لنفس الهوية فقط.
        return OwnerStatus(
          isOwner: true,
          userId: userId,
          verifiedAt: DateTime.now(),
          error: 'تعذّر التحقق من الخادم الآن — تعمل الصفحتان بالتحقق المحفوظ',
        );
      }
      await OwnerAccess.clear(db);
      return OwnerStatus(
        isOwner: false,
        userId: userId,
        error: 'تعذّر التحقق من صلاحية المالك: $e',
      );
    }
  }

  /// قراءة الحالة المحلية بلا شبكة (للبداية السريعة قبل انتهاء التحقق).
  Future<OwnerStatus> cached({required String? userId}) async {
    final db = await service.database;
    final bound = await OwnerAccess.boundOwner(db);
    if (bound == null || userId == null || bound != userId) {
      return OwnerStatus(isOwner: false, userId: userId);
    }
    return OwnerStatus(isOwner: true, userId: userId, verifiedAt: DateTime.now());
  }

  /// الجلسة الحالية إن وُجدت.
  static bool matchesSession(AccountSession? session, OwnerStatus status) =>
      session != null && status.userId == session.userId && status.isOwner;
}
