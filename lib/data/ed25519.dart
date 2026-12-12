import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// تنفيذ Ed25519 (RFC 8032) بلغة Dart خالصة — بدون أي حزمة خارجية جديدة.
///
/// • `verify` هي الوظيفة الوحيدة المستعملة في التطبيق، وتحتاج **مفتاحاً عاماً فقط**.
/// • `sign` تُستعمل من أداة الدعم والاختبارات فقط؛ ولا يوجد أي مفتاح خاص في التطبيق
///   ولا في المستودع.
class Ed25519 {
  Ed25519._();

  static final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
  static final BigInt _l =
      (BigInt.one << 252) + BigInt.parse('27742317777372353535851937790883648493');
  static final BigInt _zero = BigInt.zero;
  static final BigInt _one = BigInt.one;
  static final BigInt _two = BigInt.two;

  static final BigInt _d = _mod(BigInt.from(-121665) * _inv(BigInt.from(121666)));
  static final BigInt _sqrtM1 = _two.modPow((_p - _one) >> 2, _p);

  static final BigInt _by = _mod(BigInt.from(4) * _inv(BigInt.from(5)));
  static final BigInt _bx = _xRecover(_by);
  static final _Point _base = _Point(_bx, _by, _one, _mod(_bx * _by));

  static BigInt _mod(BigInt x) {
    final r = x % _p;
    return r.isNegative ? r + _p : r;
  }

  static BigInt _inv(BigInt a) => a.modPow(_p - _two, _p);

  static BigInt _xRecover(BigInt y) {
    final yy = _mod(y * y);
    final u = _mod(yy - _one);
    final v = _mod(_d * yy + _one);
    final xx = _mod(u * _inv(v));
    var x = xx.modPow((_p + BigInt.from(3)) >> 3, _p);
    if (_mod(x * x - xx) != _zero) {
      x = _mod(x * _sqrtM1);
    }
    if (_mod(x * x - xx) != _zero) {
      throw const FormatException('ed25519: not a valid point');
    }
    if (x.isOdd) x = _p - x;
    return x;
  }

  static _Point _add(_Point a, _Point b) {
    final p = _mod((a.y - a.x) * (b.y - b.x));
    final q = _mod((a.y + a.x) * (b.y + b.x));
    final c = _mod(a.t * _two * _d * b.t);
    final d = _mod(a.z * _two * b.z);
    final e = _mod(q - p);
    final f = _mod(d - c);
    final g = _mod(d + c);
    final h = _mod(q + p);
    return _Point(_mod(e * f), _mod(g * h), _mod(f * g), _mod(e * h));
  }

  static _Point _mul(_Point point, BigInt scalar) {
    var result = _Point(_zero, _one, _one, _zero);
    var addend = point;
    var k = scalar;
    while (k > _zero) {
      if (k.isOdd) result = _add(result, addend);
      addend = _add(addend, addend);
      k = k >> 1;
    }
    return result;
  }

  static Uint8List _encode(_Point point) {
    final zi = _inv(point.z);
    final x = _mod(point.x * zi);
    final y = _mod(point.y * zi);
    final out = Uint8List(32);
    var v = y;
    final mask = BigInt.from(0xff);
    for (var i = 0; i < 32; i++) {
      out[i] = (v & mask).toInt();
      v = v >> 8;
    }
    if (x.isOdd) out[31] |= 0x80;
    return out;
  }

  static _Point _decode(List<int> encoded) {
    if (encoded.length != 32) {
      throw const FormatException('ed25519: bad point length');
    }
    final bytes = Uint8List.fromList(encoded);
    final signBit = (bytes[31] >> 7) & 1;
    bytes[31] &= 0x7f;
    var y = _zero;
    for (var i = 31; i >= 0; i--) {
      y = (y << 8) | BigInt.from(bytes[i]);
    }
    if (y >= _p) {
      throw const FormatException('ed25519: y out of range');
    }
    var x = _xRecover(y);
    if ((x.isOdd ? 1 : 0) != signBit) x = _p - x;
    return _Point(x, y, _one, _mod(x * y));
  }

  static BigInt _leToBig(List<int> bytes) {
    var v = _zero;
    for (var i = bytes.length - 1; i >= 0; i--) {
      v = (v << 8) | BigInt.from(bytes[i]);
    }
    return v;
  }

  static bool _bytesEqual(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  /// التحقق من توقيع — يحتاج المفتاح العام فقط.
  static bool verify({
    required List<int> publicKey,
    required List<int> message,
    required List<int> signature,
  }) {
    if (publicKey.length != 32 || signature.length != 64) return false;
    try {
      final a = _decode(publicKey);
      final r = _decode(signature.sublist(0, 32));
      final s = _leToBig(signature.sublist(32));
      if (s >= _l) return false;
      final h = sha512
          .convert(<int>[...signature.sublist(0, 32), ...publicKey, ...message])
          .bytes;
      final k = _leToBig(h) % _l;
      final left = _encode(_mul(_base, s));
      final right = _encode(_add(r, _mul(a, k)));
      return _bytesEqual(left, right);
    } catch (_) {
      return false;
    }
  }

  /// توليد مفتاح عام من بذرة خاصة — لأداة الدعم والاختبارات فقط.
  static Uint8List publicKeyFromSeed(List<int> seed) {
    if (seed.length != 32) {
      throw const FormatException('ed25519: seed must be 32 bytes');
    }
    final scalar = _clampedScalar(sha512.convert(seed).bytes);
    return _encode(_mul(_base, scalar));
  }

  /// التوقيع — أداة الدعم والاختبارات فقط. لا يُستدعى من أي شاشة في التطبيق.
  static Uint8List sign({required List<int> seed, required List<int> message}) {
    if (seed.length != 32) {
      throw const FormatException('ed25519: seed must be 32 bytes');
    }
    final h = sha512.convert(seed).bytes;
    final scalar = _clampedScalar(h);
    final prefix = h.sublist(32);
    final publicKey = _encode(_mul(_base, scalar));

    final rBytes = sha512.convert(<int>[...prefix, ...message]).bytes;
    final r = _leToBig(rBytes) % _l;
    final rEncoded = _encode(_mul(_base, r));

    final kBytes = sha512.convert(<int>[...rEncoded, ...publicKey, ...message]).bytes;
    final k = _leToBig(kBytes) % _l;
    final s = (r + k * scalar) % _l;

    final out = Uint8List(64);
    out.setRange(0, 32, rEncoded);
    final sLe = Uint8List(32);
    var v = s;
    final mask = BigInt.from(0xff);
    for (var i = 0; i < 32; i++) {
      sLe[i] = (v & mask).toInt();
      v = v >> 8;
    }
    out.setRange(32, 64, sLe);
    return out;
  }

  /// بذرة عشوائية آمنة — تُستعمل عند تدوير المفتاح.
  static Uint8List generateSeed() {
    final rand = Random.secure();
    return Uint8List.fromList(List<int>.generate(32, (_) => rand.nextInt(256)));
  }

  static BigInt _clampedScalar(List<int> h) {
    final a = Uint8List.fromList(h.sublist(0, 32));
    a[0] &= 248;
    a[31] &= 127;
    a[31] |= 64;
    return _leToBig(a);
  }
}

class _Point {
  final BigInt x;
  final BigInt y;
  final BigInt z;
  final BigInt t;
  const _Point(this.x, this.y, this.z, this.t);
}
