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
  /// الترتيب (كل خطوة تُسجَّل للتشخيص):
  ///  1. `rpc/is_owner` ⇒ «نعم» ⇒ ربط + مالك.
  ///  2. إن فشلت الدالة (404/500/كاش قديم) أو قالت «لا» ⇒ `owner_identities`
  ///     تحت RLS ⇒ صف لهذه الهوية ⇒ ربط + مالك (وتُعرض ملاحظة عن سبب التجاوز).
  ///  3. «لا» قاطعة من الجدول ⇒ فكّ الربط (حساب آخر على نفس الجهاز لا يرى شيئاً).
  ///  4. فشل شبكة/مصادقة في الطريقين ⇒ يبقى الربط السابق صالحاً لهذه الهوية فقط.
  Future<OwnerStatus> verify({required String userId, required String accessToken}) async {
    final db = await service.database;
    if (userId.isEmpty) {
      await OwnerAccess.clear(db);
      return const OwnerStatus(
        isOwner: false,
        error: 'لا توجد جلسة سحابية على هذا الجهاز',
      );
    }
    if (accessToken.isEmpty) {
      // لا رمز وصول الآن (انقطاع/انتهاء): لا نحكم على الخادم، ونعتمد الربط المحفوظ.
      final bound = await OwnerAccess.boundOwner(db);
      if (bound == userId) {
        return OwnerStatus(
          isOwner: true,
          userId: userId,
          verifiedAt: DateTime.now(),
          source: OwnerCheckSource.cache,
          error: 'رمز الجلسة غير متاح الآن — تعمل الصفحتان بالتحقق المحفوظ',
        );
      }
      return OwnerStatus(
        isOwner: false,
        userId: userId,
        error: 'رمز الجلسة غير متاح — تعذّر التحقق من الخادم',
      );
    }

    String? rpcError;
    var rpcUnavailable = false;
    try {
      final ok = await rest.rpcIsOwner(accessToken: accessToken);
      if (ok) {
        await OwnerAccess.bind(db, userId);
        return OwnerStatus(
          isOwner: true,
          userId: userId,
          verifiedAt: DateTime.now(),
          source: OwnerCheckSource.rpc,
        );
      }
      rpcError = 'دالة is_owner أعادت false';
    } catch (e) {
      rpcUnavailable = true;
      rpcError = '$e';
    }

    // مسار احتياطي من نفس الخادم: صفوف owner_identities تحت RLS.
    String? tableError;
    try {
      final row = await rest.fetchOwnerIdentity(accessToken: accessToken);
      if (row != null && row == userId) {
        await OwnerAccess.bind(db, userId);
        return OwnerStatus(
          isOwner: true,
          userId: userId,
          verifiedAt: DateTime.now(),
          source: OwnerCheckSource.table,
          error: rpcUnavailable
              ? 'تم التحقق عبر جدول المالكين (تعذّرت الدالة: $rpcError)'
              : null,
        );
      }
      // الخادم لم يُرجع صفاً لهذه الهوية ⇒ قرار «ليس مالكاً» قاطع ⇒ فكّ الربط.
      await OwnerAccess.clear(db);
      return OwnerStatus(
        isOwner: false,
        userId: userId,
        verifiedAt: DateTime.now(),
        source: OwnerCheckSource.table,
        error: rpcUnavailable
            ? 'تعذّرت الدالة ($rpcError) والجدول لا يحتوي هذا الحساب'
            : null,
      );
    } catch (e) {
      tableError = '$e';
    }

    final bound = await OwnerAccess.boundOwner(db);
    if (bound != null && bound == userId) {
      // بلا شبكة: نثق بالتحقق الناجح السابق لنفس الهوية فقط.
      return OwnerStatus(
        isOwner: true,
        userId: userId,
        verifiedAt: DateTime.now(),
        source: OwnerCheckSource.cache,
        error: 'تعذّر التحقق من الخادم الآن — تعمل الصفحتان بالتحقق المحفوظ',
      );
    }
    return OwnerStatus(
      isOwner: false,
      userId: userId,
      // السبب الحقيقي: فشل الدالة (rpcError) وفشل قراءة الجدول (tableError).
      error: 'تعذّر التحقق من صلاحية المالك: $rpcError — $tableError',
    );
  }

  /// قراءة الحالة المحلية بلا شبكة (للبداية السريعة قبل انتهاء التحقق).
  Future<OwnerStatus> cached({required String? userId}) async {
    final db = await service.database;
    final bound = await OwnerAccess.boundOwner(db);
    if (bound == null || userId == null || bound != userId) {
      return OwnerStatus(isOwner: false, userId: userId);
    }
    return OwnerStatus(
      isOwner: true,
      userId: userId,
      verifiedAt: DateTime.now(),
      source: OwnerCheckSource.cache,
    );
  }

  /// الجلسة الحالية إن وُجدت.
  static bool matchesSession(AccountSession? session, OwnerStatus status) =>
      session != null && status.userId == session.userId && status.isOwner;
}
