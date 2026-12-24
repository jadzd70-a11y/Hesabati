/// جلسة المعاينة المحلية: حساب محلي + قاعدة محلية، بلا شبكة ولا كلمة مرور.
///
/// تُفتح تلقائياً عند إقلاع نسخة المعاينة:
///  * إن لم يوجد حساب المعاينة يُنشأ محلياً (هاتف ثابت + PIN داخلي غير معروض).
///  * عند إعادة التشغيل يُفتح نفس الحساب ونفس ملف القاعدة ⇒ البيانات تبقى.
///  * لا يمسّ أي حساب رسمي ولا أي خدمة سحابية.
library;

import '../core/preview.dart';
import 'app_database.dart';
import 'auth_repository.dart';

class PreviewLocalSession {
  final HesabatiAccount account;
  final DatabaseService service;

  const PreviewLocalSession({required this.account, required this.service});

  /// هوية المالك المحلية المستخدمة في الصفحتين داخل المعاينة.
  String get ownerUid => previewOwnerUid(account.id.toString());
}

/// يفتح (أو ينشئ) حساب المعاينة المحلي ويفتح قاعدة بياناته.
Future<PreviewLocalSession> openPreviewLocalSession(AuthRepository auth) async {
  final existing = await auth.findByPhone(previewAccountPhone);
  final HesabatiAccount account;
  if (existing != null) {
    account = await auth.openSessionFor(existing.id);
  } else {
    final result = await auth.register(
      name: previewAccountName,
      phone: previewAccountPhone,
      pin: previewAccountPin,
    );
    final created = result.account;
    if (created == null) {
      throw HesabatiException(
        'تعذّر إنشاء حساب المعاينة المحلي: ${result.errorCode?.name}',
      );
    }
    account = created;
  }
  final service = DatabaseService(auth.ledgerPathFor(account.id));
  // فتح القاعدة فعلياً الآن: أي خطأ يظهر قبل الدخول لا في منتصف الاستخدام.
  await service.database;
  return PreviewLocalSession(account: account, service: service);
}
