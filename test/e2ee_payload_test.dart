import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hesabati/crypto/aead.dart';
import 'package:hesabati/sync/e2ee_payload.dart';

void main() {
  final mk = Uint8List.fromList(List<int>.generate(32, (i) => i + 1));
  final mk2 = Uint8List.fromList(List<int>.generate(32, (i) => i + 101));
  final codec = E2eePayload(masterKey: mk);

  Map<String, Object?> op({String id = 'op-1', String entity = 'transfers', String key = 't-9'}) =>
      <String, Object?>{
        'op_id': id,
        'entity': entity,
        'entity_key': key,
        'op_type': 'upsert',
        'payload': <String, Object?>{'amount': 1234.5, 'note': 'تحويل للمحل'},
      };

  test('الكيان نفسه يعود كما هو بعد التشفير وفك التشفير', () {
    final sealed = codec.sealOp(op(), userId: 'u1');
    final opened = codec.openOp(sealed, userId: 'u1');
    expect(opened['entity'], 'transfers');
    expect((opened['payload'] as Map)['amount'], 1234.5);
    expect((opened['payload'] as Map)['note'], 'تحويل للمحل');
  });

  test('الخادم لا يرى أي قيمة مالية صريحة', () {
    final json = jsonEncode(codec.sealOp(op(), userId: 'u1'));
    expect(json.contains('1234.5'), isFalse);
    expect(json.contains('تحويل'), isFalse);
    expect(json.contains('transfers'), isTrue, reason: 'الميتاداتا وحدها مرئية');
    expect(json.contains('e2ee'), isTrue);
  });

  test('التلاعب بحرف واحد يُرفض', () {
    final sealed = codec.sealOp(op(), userId: 'u1');
    final blob = ((sealed['payload'] as Map)['e2ee'] as String);
    final bytes = base64Decode(blob);
    bytes[20] ^= 0x01;
    final tampered = <String, Object?>{
      ...sealed,
      'payload': <String, Object?>{'e2ee': base64Encode(bytes)},
    };
    expect(() => codec.openOp(tampered, userId: 'u1'), throwsA(isA<AeadFailure>()));
  });

  test('مستخدم آخر لا يستطيع فتح الحمولة', () {
    final sealed = codec.sealOp(op(), userId: 'u1');
    expect(() => codec.openOp(sealed, userId: 'u2'), throwsA(isA<AeadFailure>()));
    final otherKey = E2eePayload(masterKey: mk2);
    expect(() => otherKey.openOp(sealed, userId: 'u1'), throwsA(isA<AeadFailure>()));
  });

  test('نقل الغلاف إلى سجل آخر أو عملية أخرى يُرفض', () {
    final sealed = codec.sealOp(op(), userId: 'u1');
    expect(() => codec.openOp({...sealed, 'entity_key': 't-10'}, userId: 'u1'),
        throwsA(isA<AeadFailure>()));
    expect(() => codec.openOp({...sealed, 'op_id': 'op-2'}, userId: 'u1'),
        throwsA(isA<AeadFailure>()));
    expect(() => codec.openOp({...sealed, 'op_type': 'delete'}, userId: 'u1'),
        throwsA(isA<AeadFailure>()));
  });

  test('التشفير غير حتمي (nonce جديد لكل عملية)', () {
    final a = (codec.sealOp(op(), userId: 'u1')['payload'] as Map)['e2ee'];
    final b = (codec.sealOp(op(), userId: 'u1')['payload'] as Map)['e2ee'];
    expect(a, isNot(equals(b)));
  });
}
