import 'dart:convert';
import 'dart:typed_data';

import '../crypto/kdf.dart';
import '../crypto/keyring.dart';

/// تغليف MK بمفتاح مشتق من `export_key` (نتيجة مصافحة OPAQUE).
///
/// الفصل مقصود: كلمة المرور تُصادِق فقط، و`export_key` — الذي لا يعرفه الخادم —
/// هو ما يشتق مفتاح تغليف MK. السياق مربوط بالإصدار وهوية الحساب، فأي غلاف
/// يُفتح فقط للحساب نفسه وبالنواة نفسها.
const String kMkWrapVersion = 'hesabati/mk-wrap/v1';

class MkWrap {
  const MkWrap._();

  static List<int> _info(String userId) => utf8.encode('$kMkWrapVersion/$userId');

  /// HKDF-SHA256: export_key (64B) ⇒ مفتاح تغليف 32B.
  static Uint8List deriveKey({required Uint8List exportKey, required String userId}) =>
      hkdf(ikm: exportKey, info: _info(userId), length: 32);

  static String wrap({
    required Uint8List masterKey,
    required Uint8List keyWrapKey,
    required String userId,
  }) =>
      Keyring.wrap(
        keyToWrap: masterKey,
        wrappingKey: keyWrapKey,
        context: '$kMkWrapVersion/$userId',
      );

  static Uint8List unwrap({
    required String blob,
    required Uint8List keyWrapKey,
    required String userId,
  }) =>
      Keyring.unwrap(
        blob: blob,
        wrappingKey: keyWrapKey,
        context: '$kMkWrapVersion/$userId',
      );

  /// يكمل الدورة: مشتق + غلاف.
  static String wrapFromExport({
    required Uint8List masterKey,
    required Uint8List exportKey,
    required String userId,
  }) =>
      wrap(
        masterKey: masterKey,
        keyWrapKey: deriveKey(exportKey: exportKey, userId: userId),
        userId: userId,
      );

  /// يفتح الغلاف بمفتاح مشتق من `export_key` الخاص بالجهاز الحالي.
  static Uint8List unwrapFromExport({
    required String blob,
    required Uint8List exportKey,
    required String userId,
  }) =>
      unwrap(
        blob: blob,
        keyWrapKey: deriveKey(exportKey: exportKey, userId: userId),
        userId: userId,
      );
}

/// صف الغلاف كما يُخزَّن (محلياً أو في `keyring_wraps`) — بلا أي سرّ.
class MkWrapRecord {
  final String userId;
  final String kind; // password | passkey | recovery
  final String? credentialId;
  final String wrappedMk;

  const MkWrapRecord({
    required this.userId,
    required this.kind,
    required this.wrappedMk,
    this.credentialId,
  });

  Map<String, Object?> toRow() => <String, Object?>{
        'user_id': userId,
        'kind': kind,
        'credential_id': credentialId,
        'wrapped_mk': wrappedMk,
        'kdf_params': <String, Object?>{
          'alg': 'opaque-export-hkdf-sha256',
          'v': 1,
          'info': kMkWrapVersion,
        },
      };

  static MkWrapRecord fromRow(Map<String, Object?> row) => MkWrapRecord(
        userId: '${row['user_id']}',
        kind: '${row['kind']}',
        credentialId: row['credential_id']?.toString(),
        wrappedMk: '${row['wrapped_mk']}',
      );
}
