import 'dart:io';

import 'package:hesabati/data/ownership_proof.dart';

/// أداة دعم فني — **لا تُضمَّن في التطبيق** ولا تُستدعى من أي شاشة.
///
/// الاستخدام:
///   dart run tool/issue_claim_code.dart <accountId> <phone> [validHours]
///
/// الكود الناتج:
///   • مربوط بحساب واحد ورقم هاتف واحد.
///   • صالح لوقت محدد فقط (افتراضياً 24 ساعة).
///   • يُستهلك مرة واحدة (nonce مسجَّل في قاعدة الحسابات).
///
/// تحذير أمني: مفتاح التوقيع مضمَّن في التطبيق لأنه لازم للتحقق دون شبكة، لذا ليست
/// له قيمة سرية. القيمة الأمنية الحقيقية هي **القناة**: لا يُسلَّم الكود إلا بعد
/// التحقق من هوية المالك خارج التطبيق. يجب تدوير المفتاح مع كل إصدار.
void main(List<String> args) {
  if (args.length < 2) {
    stderr.writeln('الاستخدام: dart run tool/issue_claim_code.dart <accountId> <phone> [validHours]');
    exit(64);
  }
  final accountId = int.tryParse(args[0]);
  if (accountId == null || accountId <= 0) {
    stderr.writeln('accountId غير صالح: ${args[0]}');
    exit(64);
  }
  final phone = args[1];
  final hours = args.length > 2 ? (int.tryParse(args[2]) ?? 24) : 24;
  if (hours <= 0) {
    stderr.writeln('مدة الصلاحية غير صالحة');
    exit(64);
  }

  final code = OwnershipProof.issue(
    accountId: accountId,
    phone: phone,
    ttl: Duration(hours: hours),
  );

  stdout.writeln(code);
  stdout.writeln('---');
  stdout.writeln('الحساب: #$accountId');
  stdout.writeln('الهاتف: $phone');
  stdout.writeln('الصلاحية: $hours ساعة · استعمال واحد فقط');
}
