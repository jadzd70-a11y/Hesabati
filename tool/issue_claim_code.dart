import 'dart:convert';
import 'dart:io';

import 'package:hesabati/data/ownership_proof.dart';

/// أداة دعم فني — **لا تُضمَّن في التطبيق** ولا تُستدعى من أي شاشة.
///
/// المفتاح الخاص لا يوجد في التطبيق ولا في المستودع ولا في CI.
/// يُقرأ من متغيّر بيئة أو من ملف خارج المستودع:
///
///   export HESABATI_CLAIM_PRIVATE_KEY=<base64 أو hex لبذرة 32 بايت>
///   dart run tool/issue_claim_code.dart <accountId> <phone> [validHours]
///
///   أو: dart run tool/issue_claim_code.dart <accountId> <phone> [hours] --key-file /secure/path/key.txt
///
/// الكود الناتج: Ed25519 موقَّع، مربوط بحساب واحد ورقم هاتف واحد، صالح لوقت محدد،
/// ويُستهلك مرة واحدة داخل قاعدة الحسابات.
void main(List<String> args) {
  final positional = <String>[];
  String? keyFile;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--key-file' && i + 1 < args.length) {
      keyFile = args[++i];
    } else {
      positional.add(args[i]);
    }
  }

  if (positional.length < 2) {
    stderr.writeln('الاستخدام: dart run tool/issue_claim_code.dart <accountId> <phone> [validHours] [--key-file path]');
    exit(64);
  }

  final accountId = int.tryParse(positional[0]);
  if (accountId == null || accountId <= 0) {
    stderr.writeln('accountId غير صالح: ${positional[0]}');
    exit(64);
  }
  final phone = positional[1];
  final hours = positional.length > 2 ? (int.tryParse(positional[2]) ?? 24) : 24;
  if (hours <= 0) {
    stderr.writeln('مدة الصلاحية غير صالحة');
    exit(64);
  }

  final seed = _readSeed(keyFile);
  if (seed == null) {
    stderr.writeln('لم يُعثر على المفتاح الخاص. ضع HESABATI_CLAIM_PRIVATE_KEY أو استخدم --key-file.');
    exit(65);
  }

  final code = OwnershipProof.issue(
    accountId: accountId,
    phone: phone,
    privateSeed: seed,
    ttl: Duration(hours: hours),
  );

  stdout.writeln(code);
  stdout.writeln('---');
  stdout.writeln('الحساب: #$accountId');
  stdout.writeln('الهاتف: ${OwnershipProof.normalizePhone(phone)}');
  stdout.writeln('الصلاحية: $hours ساعة · استعمال واحد · موقَّع Ed25519');
}

List<int>? _readSeed(String? keyFile) {
  String? raw;
  if (keyFile != null) {
    final file = File(keyFile);
    if (!file.existsSync()) return null;
    raw = file.readAsStringSync();
  } else {
    raw = Platform.environment['HESABATI_CLAIM_PRIVATE_KEY'];
  }
  if (raw == null) return null;
  final value = raw.trim();
  if (value.isEmpty) return null;
  try {
    if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(value)) {
      return List<int>.generate(32, (i) => int.parse(value.substring(i * 2, i * 2 + 2), radix: 16));
    }
    final bytes = base64Url.decode(value.padRight(value.length + ((4 - value.length % 4) % 4), '='));
    if (bytes.length != 32) return null;
    return bytes;
  } catch (_) {
    return null;
  }
}
