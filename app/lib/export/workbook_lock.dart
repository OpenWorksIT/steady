// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Locks an Excel workbook with a password: Office's own "Encrypt with password" (ECMA-376 agile
// encryption: AES-256, a SHA-512 key from 100 000 rounds), which Excel and LibreOffice ask for
// and open. The locked file is an OLE compound file holding the encrypted workbook, as Excel
// writes it (MS-OFFCRYPTO, MS-CFB). A test locks a real workbook and CI opens it with
// msoffcrypto-tool.
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import 'lock_crypto.dart';

const _spinCount = 100000;
const _segment = 4096;

// the block keys MS-OFFCRYPTO fixes for each use of the password key and the package key
final _blockVerifierInput = Uint8List.fromList([0xfe, 0xa7, 0xd2, 0x76, 0x3b, 0x4b, 0x9e, 0x79]);
final _blockVerifierValue = Uint8List.fromList([0xd7, 0xaa, 0x0f, 0x6d, 0x30, 0x61, 0x34, 0x4e]);
final _blockKeyValue = Uint8List.fromList([0x14, 0x6e, 0x0b, 0xe7, 0xab, 0xac, 0xd0, 0xd6]);
final _blockHmacKey = Uint8List.fromList([0x5f, 0xb2, 0xad, 0x01, 0x0c, 0xb9, 0xe1, 0xf6]);
final _blockHmacValue = Uint8List.fromList([0xa0, 0x67, 0x7f, 0x02, 0xb2, 0x2c, 0x84, 0x33]);

Uint8List _sha512(List<List<int>> parts) => SHA512Digest().process(concat(parts));

/// [xlsx] (a workbook's bytes) as a password-protected workbook file.
Uint8List lockWorkbook(Uint8List xlsx, String password, {Random? random}) {
  final rnd = random ?? Random.secure();
  final keySalt = randomBytes(16, rnd); // the password key's salt
  final dataSalt = randomBytes(16, rnd); // the package's salt
  final secret = randomBytes(32, rnd); // the key the workbook is encrypted with

  // the password key: SHA-512 of salt and password (UTF-16LE), then 100 000 rounds
  final pw = Uint8List(password.length * 2);
  for (var i = 0; i < password.length; i++) {
    final c = password.codeUnitAt(i);
    pw[i * 2] = c & 0xFF;
    pw[i * 2 + 1] = c >> 8;
  }
  final sha = SHA512Digest();
  var h = sha.process(concat([keySalt, pw]));
  final round = Uint8List(4 + 64);
  for (var i = 0; i < _spinCount; i++) {
    round.setRange(0, 4, le32(i));
    round.setRange(4, 68, h);
    h = sha.process(round);
  }
  Uint8List keyFor(Uint8List block) => Uint8List.sublistView(_sha512([h, block]), 0, 32);

  // the password check (a random value and its hash) and the workbook key, each under its own key
  final verifier = randomBytes(16, rnd);
  final encVerifierInput = aesCbc(keyFor(_blockVerifierInput), keySalt, verifier);
  final encVerifierValue = aesCbc(keyFor(_blockVerifierValue), keySalt, _sha512([verifier]));
  final encKeyValue = aesCbc(keyFor(_blockKeyValue), keySalt, secret);

  // the workbook: its size, then 4096-byte segments, each with its own IV
  // (as two 32-bit halves: the web app can't write 64-bit numbers; a workbook is far under 4 GB)
  final pkg = BytesBuilder(copy: false)..add(concat([le32(xlsx.length), le32(0)]));
  for (var i = 0, n = 0; i < xlsx.length; i += _segment, n++) {
    final part = Uint8List.sublistView(xlsx, i, min(i + _segment, xlsx.length));
    final iv = Uint8List.sublistView(_sha512([dataSalt, le32(n)]), 0, 16);
    pkg.add(aesCbc(secret, iv, zeroPad(Uint8List.fromList(part))));
  }
  final package = pkg.takeBytes();

  // integrity: an HMAC of the encrypted package, its key and value encrypted with the workbook key
  final hmacKey = randomBytes(64, rnd);
  final hmac = HMac(SHA512Digest(), 128)..init(KeyParameter(hmacKey));
  final hmacValue = hmac.process(package);
  final encHmacKey = aesCbc(secret, Uint8List.sublistView(_sha512([dataSalt, _blockHmacKey]), 0, 16), hmacKey);
  final encHmacValue = aesCbc(secret, Uint8List.sublistView(_sha512([dataSalt, _blockHmacValue]), 0, 16), hmacValue);

  String b64(Uint8List b) => base64.encode(b);
  const cipher = 'saltSize="16" blockSize="16" keyBits="256" hashSize="64" cipherAlgorithm="AES" '
      'cipherChaining="ChainingModeCBC" hashAlgorithm="SHA512"';
  final xml = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\r\n'
      '<encryption xmlns="http://schemas.microsoft.com/office/2006/encryption" '
      'xmlns:p="http://schemas.microsoft.com/office/2006/keyEncryptor/password">'
      '<keyData $cipher saltValue="${b64(dataSalt)}"/>'
      '<dataIntegrity encryptedHmacKey="${b64(encHmacKey)}" encryptedHmacValue="${b64(encHmacValue)}"/>'
      '<keyEncryptors><keyEncryptor uri="http://schemas.microsoft.com/office/2006/keyEncryptor/password">'
      '<p:encryptedKey spinCount="$_spinCount" $cipher saltValue="${b64(keySalt)}" '
      'encryptedVerifierHashInput="${b64(encVerifierInput)}" encryptedVerifierHashValue="${b64(encVerifierValue)}" '
      'encryptedKeyValue="${b64(encKeyValue)}"/>'
      '</keyEncryptor></keyEncryptors></encryption>';
  // version 4.4 (agile), flags 0x40
  final info = concat([
    const [4, 0, 4, 0, 0x40, 0, 0, 0],
    utf8.encode(xml),
  ]);
  return _compoundFile(info, package);
}

/* ---------------- the OLE compound file (MS-CFB, version 3: 512-byte sectors) ---------------- */

const _endOfChain = 0xFFFFFFFE;
const _free = 0xFFFFFFFF;
const _fatSector = 0xFFFFFFFD;
const _difatSector = 0xFFFFFFFC;
const _noStream = 0xFFFFFFFF;

/// A length-prefixed UTF-16LE string, padded to 4 bytes (MS-OFFCRYPTO's UNICODE-LP-P4).
Uint8List _lp(String s) {
  final b = BytesBuilder(copy: false)..add(le32(s.length * 2));
  for (final c in s.codeUnits) {
    b.add([c & 0xFF, c >> 8]);
  }
  if (s.length * 2 % 4 != 0) b.add(const [0, 0]);
  return b.takeBytes();
}

final _v1 = le32(1); // a version 1.0: major 1, minor 0

/// The \x06DataSpaces streams that say the package is encrypted (MS-OFFCRYPTO 2.1).
Uint8List _versionStream() => concat([_lp('Microsoft.Container.DataSpaces'), _v1, _v1, _v1]);

Uint8List _dataSpaceMap() {
  final entry = concat([le32(1), le32(0), _lp('EncryptedPackage'), _lp('StrongEncryptionDataSpace')]);
  return concat([le32(8), le32(1), le32(entry.length + 4), entry]);
}

Uint8List _strongEncryptionDataSpace() => concat([le32(8), le32(1), _lp('StrongEncryptionTransform')]);

Uint8List _primary() {
  final id = _lp('{FF9A3F03-56EF-4613-BDD5-5A41C1D07246}');
  return concat([
    le32(8 + id.length), le32(1), id,
    _lp('Microsoft.Container.EncryptionTransform'),
    _v1, _v1, _v1,
    // EncryptionTransformInfo: no name, block size 0, cipher mode 0, reserved 4
    le32(0), le32(0), le32(0), le32(4),
  ]);
}

class _Entry {
  final String name;
  final int type; // 1 storage, 2 stream, 5 root
  final int color; // 0 red, 1 black
  final int left, right, child;
  Uint8List content;
  int start = _endOfChain;
  _Entry(this.name, this.type, this.color, {this.left = _noStream, this.right = _noStream, this.child = _noStream, Uint8List? content})
      : content = content ?? Uint8List(0);
}

int _blocks(int n, int size) => (n + size - 1) ~/ size;

Uint8List _compoundFile(Uint8List encryptionInfo, Uint8List encryptedPackage) {
  // the tree as Excel itself writes it (names compare by length, then case-blind)
  final dirs = [
    _Entry('Root Entry', 5, 0, child: 10),
    _Entry('EncryptedPackage', 2, 0, content: encryptedPackage),
    _Entry('\u0006DataSpaces', 1, 0, child: 4),
    _Entry('Version', 2, 1, content: _versionStream()),
    _Entry('DataSpaceMap', 2, 1, left: 3, right: 5, content: _dataSpaceMap()),
    _Entry('DataSpaceInfo', 1, 1, right: 7, child: 6),
    _Entry('StrongEncryptionDataSpace', 2, 1, content: _strongEncryptionDataSpace()),
    _Entry('TransformInfo', 1, 0, child: 8),
    _Entry('StrongEncryptionTransform', 1, 1, child: 9),
    _Entry('\u0006Primary', 2, 1, content: _primary()),
    _Entry('EncryptionInfo', 2, 1, left: 2, right: 1, content: encryptionInfo),
  ];
  if (encryptedPackage.length < 4096) throw ArgumentError('A workbook is always bigger than 4 KB');

  // streams under 4096 bytes live in the mini stream (64-byte mini sectors)
  final small = dirs.where((d) => d.type == 2 && d.content.length < 4096).toList();
  final miniFat = <int>[];
  for (final d in small) {
    final n = _blocks(d.content.length, 64);
    d.start = miniFat.length;
    for (var i = 0; i < n; i++) {
      miniFat.add(i == n - 1 ? _endOfChain : miniFat.length + 1);
    }
  }
  final miniStream = Uint8List(miniFat.length * 64);
  for (final d in small) {
    miniStream.setRange(d.start * 64, d.start * 64 + d.content.length, d.content);
  }

  final nMiniFat = _blocks(miniFat.length * 4, 512);
  final nDir = _blocks(dirs.length * 128, 512);
  final nMini = _blocks(miniStream.length, 512);
  final nPkg = _blocks(encryptedPackage.length, 512);
  final content = nMiniFat + nDir + nMini + nPkg;
  // FAT sectors (128 entries each) must cover every sector, themselves and the DIFAT included
  var nFat = 0, nDifat = 0;
  while (true) {
    final fat = _blocks(nFat + nDifat + content, 128);
    final difat = fat <= 109 ? 0 : _blocks(fat - 109, 127);
    if (fat == nFat && difat == nDifat) break;
    nFat = fat;
    nDifat = difat;
  }
  // sector order: DIFAT, FAT, mini FAT, directory, mini stream, package
  final firstFat = nDifat;
  final firstMiniFat = firstFat + nFat;
  final firstDir = firstMiniFat + nMiniFat;
  final firstMini = firstDir + nDir;
  final firstPkg = firstMini + nMini;
  final total = firstPkg + nPkg;

  final fat = List<int>.filled(nFat * 128, _free);
  for (var i = 0; i < nDifat; i++) {
    fat[i] = _difatSector;
  }
  for (var i = 0; i < nFat; i++) {
    fat[firstFat + i] = _fatSector;
  }
  void chain(int first, int n) {
    for (var i = 0; i < n; i++) {
      fat[first + i] = i == n - 1 ? _endOfChain : first + i + 1;
    }
  }

  chain(firstMiniFat, nMiniFat);
  chain(firstDir, nDir);
  chain(firstMini, nMini);
  chain(firstPkg, nPkg);

  dirs[0]
    ..start = nMini > 0 ? firstMini : _endOfChain
    ..content = miniStream;
  dirs[1].start = firstPkg;
  for (final d in dirs) {
    if (d.type == 1) d.start = 0;
  }

  final out = Uint8List(512 + total * 512);
  final bd = out.buffer.asByteData();
  void u16(int at, int v) => bd.setUint16(at, v, Endian.little);
  void u32(int at, int v) => bd.setUint32(at, v, Endian.little);

  // the header
  out.setRange(0, 8, const [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]);
  u16(24, 0x003E); // minor version
  u16(26, 3); // major version: 512-byte sectors
  u16(28, 0xFFFE); // little-endian
  u16(30, 9); // sector size 2^9
  u16(32, 6); // mini sector size 2^6
  u32(40, 0); // directory sectors: always 0 in version 3
  u32(44, nFat);
  u32(48, firstDir);
  u32(52, 0); // transaction signature
  u32(56, 4096); // mini stream cutoff
  u32(60, nMiniFat > 0 ? firstMiniFat : _endOfChain);
  u32(64, nMiniFat);
  u32(68, nDifat > 0 ? 0 : _endOfChain);
  u32(72, nDifat);
  for (var i = 0; i < 109; i++) {
    u32(76 + i * 4, i < nFat ? firstFat + i : _free);
  }
  int sector(int n) => 512 + n * 512;

  // DIFAT sectors: the FAT sectors past the first 109, 127 to a sector, then the next DIFAT sector
  for (var d = 0; d < nDifat; d++) {
    for (var j = 0; j < 127; j++) {
      final f = 109 + d * 127 + j;
      u32(sector(d) + j * 4, f < nFat ? firstFat + f : _free);
    }
    u32(sector(d) + 127 * 4, d == nDifat - 1 ? _endOfChain : d + 1);
  }
  for (var i = 0; i < fat.length; i++) {
    u32(sector(firstFat) + i * 4, fat[i]);
  }
  for (var i = 0; i < nMiniFat * 128; i++) {
    u32(sector(firstMiniFat) + i * 4, i < miniFat.length ? miniFat[i] : _free);
  }

  // the directory: 128 bytes an entry; unused ones empty with no siblings or child
  for (var i = 0; i < nDir * 4; i++) {
    final at = sector(firstDir) + i * 128;
    if (i >= dirs.length) {
      u32(at + 68, _noStream);
      u32(at + 72, _noStream);
      u32(at + 76, _noStream);
      continue;
    }
    final d = dirs[i];
    for (var c = 0; c < d.name.length; c++) {
      u16(at + c * 2, d.name.codeUnitAt(c));
    }
    u16(at + 64, (d.name.length + 1) * 2);
    out[at + 66] = d.type;
    out[at + 67] = d.color;
    u32(at + 68, d.left);
    u32(at + 72, d.right);
    u32(at + 76, d.child);
    // CLSID, state bits and both times stay zero
    u32(at + 116, d.type == 1 ? 0 : d.start);
    u32(at + 120, d.type == 1 ? 0 : d.content.length);
  }

  out.setRange(sector(firstMini), sector(firstMini) + miniStream.length, miniStream);
  out.setRange(sector(firstPkg), sector(firstPkg) + encryptedPackage.length, encryptedPackage);
  return out;
}
