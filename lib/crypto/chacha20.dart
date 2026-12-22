/// ChaCha20 (RFC 8439 §2.3) — تنفيذ مرجعي مختصر.
///
/// سبب وجوده: لا يمكن جلب أي حزمة تشفير في هذه البيئة (pub.dev غير متاح ولا
/// يمكن إعادة توليد `pubspec.lock`)، والبديل هو خوارزمية قياسية **مُتحقَّق منها
/// بمتجهات RFC الرسمية** بدل تركيبة تشفير مبتكرة. الواجهة معزولة لتبديلها
/// بمكتبة مدقّقة لاحقاً دون لمس بقية النظام.
library;

import 'dart:typed_data';

/// ثابت الحالة الابتدائية "expand 32-byte k".
const List<int> _sigma = <int>[0x61707865, 0x3320646e, 0x79622d32, 0x6b206574];

int _u32(List<int> b, int o) =>
    (b[o] | (b[o + 1] << 8) | (b[o + 2] << 16) | (b[o + 3] << 24)) & 0xFFFFFFFF;

int _rotl(int v, int c) => ((v << c) | (v >> (32 - c))) & 0xFFFFFFFF;

void _quarter(Uint32List x, int a, int b, int c, int d) {
  x[a] = x[a] + x[b];
  x[d] = _rotl(x[d] ^ x[a], 16);
  x[c] = x[c] + x[d];
  x[b] = _rotl(x[b] ^ x[c], 12);
  x[a] = x[a] + x[b];
  x[d] = _rotl(x[d] ^ x[a], 8);
  x[c] = x[c] + x[d];
  x[b] = _rotl(x[b] ^ x[c], 7);
}

/// كتلة keystream واحدة (64 بايت) عند عدّاد معيّن.
Uint8List chacha20Block(List<int> key, int counter, List<int> nonce) {
  if (key.length != 32) {
    throw ArgumentError('مفتاح ChaCha20 يجب أن يكون 32 بايت');
  }
  if (nonce.length != 12) {
    throw ArgumentError('nonce يجب أن يكون 12 بايت');
  }

  final initial = Uint32List(16);
  initial[0] = _sigma[0];
  initial[1] = _sigma[1];
  initial[2] = _sigma[2];
  initial[3] = _sigma[3];
  for (var i = 0; i < 8; i++) {
    initial[4 + i] = _u32(key, i * 4);
  }
  initial[12] = counter & 0xFFFFFFFF;
  for (var i = 0; i < 3; i++) {
    initial[13 + i] = _u32(nonce, i * 4);
  }

  final x = Uint32List.fromList(initial);
  for (var i = 0; i < 10; i++) {
    _quarter(x, 0, 4, 8, 12);
    _quarter(x, 1, 5, 9, 13);
    _quarter(x, 2, 6, 10, 14);
    _quarter(x, 3, 7, 11, 15);
    _quarter(x, 0, 5, 10, 15);
    _quarter(x, 1, 6, 11, 12);
    _quarter(x, 2, 7, 8, 13);
    _quarter(x, 3, 4, 9, 14);
  }

  final out = Uint8List(64);
  final view = ByteData.view(out.buffer);
  for (var i = 0; i < 16; i++) {
    view.setUint32(i * 4, (x[i] + initial[i]) & 0xFFFFFFFF, Endian.little);
  }
  return out;
}

/// تشفير/فك تشفير دفقي (XOR مع keystream).
Uint8List chacha20Xor(
  List<int> key,
  List<int> nonce,
  int counter,
  List<int> data,
) {
  final out = Uint8List(data.length);
  for (var offset = 0; offset < data.length; offset += 64) {
    final block = chacha20Block(key, counter + (offset ~/ 64), nonce);
    final n = data.length - offset < 64 ? data.length - offset : 64;
    for (var i = 0; i < n; i++) {
      out[offset + i] = data[offset + i] ^ block[i];
    }
  }
  return out;
}
