// SPDX-License-Identifier: AGPL-3.0-or-later
//
// The pieces both export locks use (pdf_lock.dart, workbook_lock.dart): AES in CBC mode and
// random bytes. AES and the SHA-2 hashes come from PointyCastle (MIT), so this works the same on
// phones and in the web app.
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

/// [n] bytes from [random] (by default the platform's secure generator).
Uint8List randomBytes(int n, Random random) => Uint8List.fromList(List<int>.generate(n, (_) => random.nextInt(256)));

/// AES (a 16-byte key: AES-128; 32: AES-256) in CBC mode, without padding: [data] must be a
/// whole number of 16-byte blocks.
Uint8List aesCbc(Uint8List key, Uint8List iv, Uint8List data) {
  if (data.length % 16 != 0) throw ArgumentError('AES-CBC without padding needs whole 16-byte blocks');
  final aes = AESEngine()..init(true, KeyParameter(key));
  final out = Uint8List(data.length);
  final block = Uint8List(16);
  final prev = Uint8List.fromList(iv);
  for (var i = 0; i < data.length; i += 16) {
    for (var j = 0; j < 16; j++) {
      block[j] = data[i + j] ^ prev[j];
    }
    aes.processBlock(block, 0, out, i);
    prev.setRange(0, 16, out, i);
  }
  return out;
}

/// One AES block with [key], no chaining (ECB).
Uint8List aesBlock(Uint8List key, Uint8List block) {
  final aes = AESEngine()..init(true, KeyParameter(key));
  final out = Uint8List(16);
  aes.processBlock(block, 0, out, 0);
  return out;
}

/// PKCS #7 padding to whole 16-byte blocks (always adds at least one byte).
Uint8List pkcs7(Uint8List data) {
  final pad = 16 - data.length % 16;
  return Uint8List(data.length + pad)
    ..setRange(0, data.length, data)
    ..fillRange(data.length, data.length + pad, pad);
}

/// Zeros to whole 16-byte blocks (none when it already is).
Uint8List zeroPad(Uint8List data) {
  final n = (data.length + 15) ~/ 16 * 16;
  if (n == data.length) return data;
  return Uint8List(n)..setRange(0, data.length, data);
}

Uint8List concat(List<List<int>> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return b.takeBytes();
}

/// A little-endian 32-bit number.
Uint8List le32(int v) => Uint8List(4)..buffer.asByteData().setUint32(0, v & 0xFFFFFFFF, Endian.little);
