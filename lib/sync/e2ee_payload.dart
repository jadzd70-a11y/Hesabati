import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../crypto/aead.dart';
import '../crypto/kdf.dart';

/// تشفير حمولات المزامنة على الجهاز قبل الرفع — الخادم يرى نصاً مشفّراً فقط.
///
/// المفتاح مشتق من MK (لا من كلمة المرور، ولا من export_key):
///   dataKey = HKDF-SHA256(MK, info="hesabati/e2ee/v1/<user_id>", 32)
/// والوسم (AAD) يربط الحمولة بهويتها الكاملة:
///   الإصدار | المستخدم | الجدول | مفتاح السجل | معرّف العملية | نوعها
/// فأي نقل لغلاف إلى سجل أو مستخدم آخر يفشل التحقق.
const String kE2eeVersion = 'hesabati/e2ee/v1';

class E2eePayload {
  E2eePayload({required Uint8List masterKey})
      : _masterKey = Uint8List.fromList(masterKey) {
    if (masterKey.length != 32) {
      throw ArgumentError('MK يجب أن تكون 32 بايت');
    }
  }

  final Uint8List _masterKey;
  final Random _rng = Random.secure();

  static Uint8List dataKey({required Uint8List masterKey, required String userId}) =>
      hkdf(ikm: masterKey, info: utf8.encode('$kE2eeVersion/$userId'), length: 32);

  static List<int> aad({
    required String userId,
    required String entity,
    required String entityKey,
    required String opId,
    required String opType,
  }) =>
      utf8.encode('$kE2eeVersion/$userId/$entity/$entityKey/$opId/$opType');

  Uint8List _nonce() {
    final n = Uint8List(12);
    for (var i = 0; i < n.length; i++) {
      n[i] = _rng.nextInt(256);
    }
    return n;
  }

  /// يشفّر خريطة ويعيد base64(nonce || ciphertext || tag).
  String seal({
    required String userId,
    required String entity,
    required String entityKey,
    required String opId,
    required String opType,
    required Map<String, Object?> payload,
  }) {
    final nonce = _nonce();
    final sealed = Aead.seal(
      key: dataKey(masterKey: _masterKey, userId: userId),
      nonce: nonce,
      plaintext: utf8.encode(jsonEncode(payload)),
      aad: aad(userId: userId, entity: entity, entityKey: entityKey, opId: opId, opType: opType),
    );
    return base64Encode(<int>[...nonce, ...sealed]);
  }

  /// يفكّ التشفير. يرمي [AeadFailure] عند التلاعب أو تغيير الهوية.
  Map<String, Object?> open({
    required String userId,
    required String entity,
    required String entityKey,
    required String opId,
    required String opType,
    required String blob,
  }) {
    final bytes = base64Decode(blob);
    final nonce = bytes.sublist(0, 12);
    final sealed = bytes.sublist(12);
    final plain = Aead.open(
      key: dataKey(masterKey: _masterKey, userId: userId),
      nonce: nonce,
      sealed: sealed,
      aad: aad(userId: userId, entity: entity, entityKey: entityKey, opId: opId, opType: opType),
    );
    return (jsonDecode(utf8.decode(plain)) as Map).cast<String, Object?>();
  }

  /// يحوّل صف عملية إلى صف مزامنة مشفّر (البيانات المالية لا تغادر الجهاز صريحة).
  Map<String, Object?> sealOp(Map<String, Object?> op, {required String userId}) {
    final payload = op['payload'];
    if (payload is! Map) return op;
    final wrapped = <String, Object?>{
      ...op,
      'payload': <String, Object?>{
        'e2ee': seal(
          userId: userId,
          entity: op['entity'] as String? ?? '',
          entityKey: op['entity_key'] as String? ?? '',
          opId: op['op_id'] as String? ?? '',
          opType: op['op_type'] as String? ?? '',
          payload: payload.cast<String, Object?>(),
        ),
      },
    };
    return wrapped;
  }

  /// يعيد العملية الواردة إلى شكلها الأصلي، أو يرمي إن كانت لا تخص هذا الحساب.
  Map<String, Object?> openOp(Map<String, Object?> op, {required String userId}) {
    final payload = op['payload'];
    if (payload is! Map || payload['e2ee'] is! String) return op;
    final plain = open(
      userId: userId,
      entity: op['entity'] as String? ?? '',
      entityKey: op['entity_key'] as String? ?? '',
      opId: op['op_id'] as String? ?? '',
      opType: op['op_type'] as String? ?? '',
      blob: payload['e2ee'] as String,
    );
    return <String, Object?>{...op, 'payload': plain};
  }
}
