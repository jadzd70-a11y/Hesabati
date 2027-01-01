/// صلاحيات المالك — تُقرَّر على الخادم، وتُفرَض محلياً في المستودعات والمزامنة.
///
/// المبدأ:
///  1. الخادم هو المرجع: الدالة `public.is_owner()` تُرجع `true` فقط لحساب
///     موجود في `public.owner_identities` (لا يمكن لأي مستخدم إضافة نفسه).
///  2. لا يُعتمد إخفاء الأزرار كحماية: كل قراءة/كتابة في بيانات الصفحتين تمرّ
///     عبر [OwnerAccess.authorized] الذي يقارن هوية المالك الموثّقة من الخادم
///     مع الهوية المرتبطة محلياً.
///  3. المزامنة ترفض تطبيق عمليات الصفحتين إذا لم تكن الهوية مطابقة
///     (`owner_scope_mismatch`) — فلا تتسرّب بيانات مالك إلى حساب آخر حتى لو
///     وصلت العمليات إلى نفس الجهاز.
///  4. لا مفاتيح سرّية ولا صلاحيات إدارية داخل التطبيق: العميل يرسل توكن
///     المستخدم فقط، والـRLS في Postgres هو من يحكم.
library;

import 'package:sqflite/sqflite.dart';

/// من أين جاء قرار المالك — للتشخيص المعروض في شاشة الحساب.
enum OwnerCheckSource {
  /// لم يُتحقق بعد (لا جلسة أو لم تكتمل المحاولة).
  none,

  /// `POST /rest/v1/rpc/is_owner` — المسار الأساسي.
  rpc,

  /// `GET /rest/v1/owner_identities` — مسار احتياطي إن تعذّرت الدالة.
  table,

  /// تحقق ناجح سابق محفوظ محلياً (وضع بلا إنترنت).
  cache,
}

/// حالة المالك في واجهة المستخدم — تُحدَّث بعد كل تحقق من الخادم.
class OwnerStatus {
  const OwnerStatus({
    this.isOwner = false,
    this.userId,
    this.verifiedAt,
    this.error,
    this.source = OwnerCheckSource.none,
  });

  final bool isOwner;
  final String? userId;
  final DateTime? verifiedAt;
  final String? error;
  final OwnerCheckSource source;

  OwnerStatus copyWith({
    bool? isOwner,
    String? userId,
    DateTime? verifiedAt,
    String? error,
    OwnerCheckSource? source,
  }) =>
      OwnerStatus(
        isOwner: isOwner ?? this.isOwner,
        userId: userId ?? this.userId,
        verifiedAt: verifiedAt ?? this.verifiedAt,
        error: error,
        source: source ?? this.source,
      );
}

class OwnerAccess {
  const OwnerAccess._();

  /// مفتاح `_sync_state`: هوية المالك المرتبطة بهذه القاعدة.
  static const String ownerKey = 'owner_verified_user_id';

  /// مفتاح `_sync_state`: وقت آخر تحقق ناجح من الخادم (تشخيصي).
  static const String verifiedAtKey = 'owner_verified_at';

  /// الكيانات التي تخصّ الصفحتين — تُعامَل معاملة المالك في المزامنة.
  /// يجب أن تطابق كل مفاتيح المالك في `SyncEngine.entityKeys`، وإلا مرّت
  /// بيانات المالك إلى جهاز مربوط بحساب آخر رغم أن العمليات معروفة للمحرّك.
  static const Set<String> ownerEntities = <String>{
    'plate_jobs',
    'plate_payments',
    'goods_items',
    'goods_images',
    'goods_stock_moves',
    'goods_categories',
    'plate_logos',
    'plate_materials',
    'plate_brands',
  };

  static bool isOwnerEntity(String entity) => ownerEntities.contains(entity);

  /// الكيانات المالية وغيرها كما هي — للتوثيق والاختبار.
  static const Set<String> financialEntities = <String>{
    'shop_days',
    'shop_expenses',
    'shop_goods',
    'home_income',
    'home_expenses',
    'home_purchases',
    'home_goods',
    'transfers',
    'openings',
    'meta',
    'audit_log',
  };

  /// القرار النقي القابل للاختبار:
  /// يُسمح فقط إذا كان الخادم قد أكّد أن [verifiedUserId] مالك، وكانت الهوية
  /// المرتبطة محلياً هي نفسها، وكانت هوية الجلسة الحالية هي نفسها أيضاً.
  static bool authorized({
    required String? serverVerifiedUserId,
    required String? boundUserId,
    required String? sessionUserId,
  }) {
    if (serverVerifiedUserId == null || serverVerifiedUserId.isEmpty) return false;
    if (boundUserId == null || boundUserId.isEmpty) return false;
    if (sessionUserId == null || sessionUserId.isEmpty) return false;
    return serverVerifiedUserId == boundUserId && boundUserId == sessionUserId;
  }

  /// هل يُسمح بتطبيق عملية مزامنة تخصّ الصفحتين؟
  /// بلا هوية جلسة (مزامنة بلا حساب) أو بهوية مختلفة ⇒ لا.
  static bool allowsSyncApply({required String? boundUserId, required String? sessionUserId}) {
    if (boundUserId == null || boundUserId.isEmpty) return false;
    if (sessionUserId == null || sessionUserId.isEmpty) return false;
    return boundUserId == sessionUserId;
  }

  static Future<String?> boundOwner(DatabaseExecutor db) async {
    try {
      final rows = await db.query(
        '_sync_state',
        columns: const <String>['value'],
        where: 'key = ?',
        whereArgs: <Object?>[ownerKey],
        limit: 1,
      );
      final value = rows.isEmpty ? null : rows.first['value'] as String?;
      return (value == null || value.isEmpty) ? null : value;
    } catch (_) {
      return null;
    }
  }

  static Future<void> bind(DatabaseExecutor db, String userId) async {
    final now = DateTime.now().toIso8601String();
    await db.insert(
      '_sync_state',
      <String, Object?>{'key': ownerKey, 'value': userId, 'updated_at': now},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await db.insert(
      '_sync_state',
      <String, Object?>{'key': verifiedAtKey, 'value': now, 'updated_at': now},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static Future<void> clear(DatabaseExecutor db) async {
    await db.delete('_sync_state', where: 'key IN (?, ?)', whereArgs: <Object?>[ownerKey, verifiedAtKey]);
  }
}

/// خطأ صلاحيات — يُعرض بلغة المستخدم ولا يكشف أي بيانات.
class OwnerDeniedException implements Exception {
  const OwnerDeniedException([this.message]);
  final String? message;

  @override
  String toString() => message ?? 'هذه الصفحة خاصّة بمالك التطبيق فقط';
}
