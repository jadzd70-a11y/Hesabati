import 'package:sqflite/sqflite.dart';

import 'op_log.dart';

/// سجلّ محاولة تسجيل قيد التنفيذ — يُكتب **قبل** أي طلب شبكي.
///
/// الغرض: إذا وصل الطلب إلى الخادم وضاع الرد، يستطيع العميل في المحاولة
/// التالية أن يعرف أن هناك حساباً محتملاً وأن يتحقق منه بدل إنشاء حساب ثانٍ.
/// لا يحتوي أي سرّ: معرّف محاولة، وبريد الحساب، ومعرّف المستخدم بعد معرفته.
class RegistrationPending {
  const RegistrationPending({
    required this.registrationId,
    required this.email,
    required this.userId,
  });

  final String registrationId;
  final String email;

  /// معرّف المستخدم على الخادم — يُملأ بعد أول رد ناجح فقط.
  final String? userId;
}

class RegistrationJournal {
  const RegistrationJournal({this.log = const OpLog()});

  final OpLog log;

  static const String kRegistrationId = 'registration_id';
  static const String kRegistrationEmail = 'registration_email';
  static const String kRegistrationUserId = 'registration_user_id';

  Future<void> begin(
    DatabaseExecutor db, {
    required String registrationId,
    required String email,
    String? userId,
  }) async {
    await log.putState(db, kRegistrationId, registrationId);
    await log.putState(db, kRegistrationEmail, email.toLowerCase().trim());
    await log.putState(db, kRegistrationUserId, userId);
  }

  Future<RegistrationPending?> read(DatabaseExecutor db) async {
    final id = await log.getState(db, kRegistrationId);
    final email = await log.getState(db, kRegistrationEmail);
    if (id == null || email == null) return null;
    return RegistrationPending(
      registrationId: id,
      email: email,
      userId: await log.getState(db, kRegistrationUserId),
    );
  }

  /// يُسجَّل معرّف المستخدم فور معرفته — كي تُقارَن به المحاولات التالية.
  Future<void> recordUser(DatabaseExecutor db, String userId) =>
      log.putState(db, kRegistrationUserId, userId);

  Future<void> clear(DatabaseExecutor db) async {
    await log.putState(db, kRegistrationId, null);
    await log.putState(db, kRegistrationEmail, null);
    await log.putState(db, kRegistrationUserId, null);
  }
}
