// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Locks an export PDF with a password (the patient's ID number): the PDF standard's own AES-256
// encryption (ISO 32000-2, security handler revision 6), which every current PDF reader asks for
// and opens. Everything in the file is encrypted, its title (with the patient's name) included.
// Printing and copying stay allowed: the lock is against the file being read by someone it
// wasn't meant for, not against the clinician who opens it.
//
// The pdf package (Apache-2.0) has a hook for encryption but no public way to build its
// dictionary, hence the imports of its own types below (pinned by pubspec.lock; a test locks a
// real report and CI opens it with qpdf).
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
// ignore: implementation_imports
import 'package:pdf/src/pdf/format/bool.dart';
// ignore: implementation_imports
import 'package:pdf/src/pdf/format/dict.dart';
// ignore: implementation_imports
import 'package:pdf/src/pdf/format/num.dart';
// ignore: implementation_imports
import 'package:pdf/src/pdf/format/object_base.dart';
// ignore: implementation_imports
import 'package:pdf/src/pdf/format/string.dart';
import 'package:pointycastle/export.dart';

import 'lock_crypto.dart';

/// Put on a document before it's saved: `PdfPasswordLock(doc.document, password)`.
class PdfPasswordLock extends PdfEncryption {
  PdfPasswordLock(PdfDocument document, String password, {Random? random})
      : _random = random ?? Random.secure(),
        super(document) {
    _key = randomBytes(32, _random);
    final user = _passwordBytes(password);
    // the owner password is random and forgotten at once: nobody can take the lock off or
    // change what's allowed without opening the file with the user password
    final owner = randomBytes(32, _random);
    final uValidation = randomBytes(8, _random), uKey = randomBytes(8, _random);
    final u = concat([hash2B(user, uValidation, Uint8List(0)), uValidation, uKey]);
    final ue = aesCbc(hash2B(user, uKey, Uint8List(0)), Uint8List(16), _key);
    final oValidation = randomBytes(8, _random), oKey = randomBytes(8, _random);
    final o = concat([hash2B(owner, oValidation, u), oValidation, oKey]);
    final oe = aesCbc(hash2B(owner, oKey, u), Uint8List(16), _key);
    // every permission (bits 3 to 32 set); printing and copying allowed
    const p = -4;
    final perms = Uint8List(16)
      ..setRange(0, 4, le32(p))
      ..setRange(4, 8, const [0xFF, 0xFF, 0xFF, 0xFF])
      ..[8] = 0x54 // 'T': the metadata is encrypted too
      ..setRange(9, 12, ascii.encode('adb'))
      ..setRange(12, 16, randomBytes(4, _random));
    params['/Filter'] = const PdfName('/Standard');
    params['/V'] = const PdfNum(5);
    params['/R'] = const PdfNum(6);
    params['/Length'] = const PdfNum(256);
    params['/P'] = const PdfNum(p);
    params['/EncryptMetadata'] = const PdfBool(true);
    params['/CF'] = PdfDict({
      '/StdCF': PdfDict({
        '/AuthEvent': const PdfName('/DocOpen'),
        '/CFM': const PdfName('/AESV3'),
        '/Length': const PdfNum(32),
      }),
    });
    params['/StmF'] = const PdfName('/StdCF');
    params['/StrF'] = const PdfName('/StdCF');
    params['/U'] = _plain(u);
    params['/UE'] = _plain(ue);
    params['/O'] = _plain(o);
    params['/OE'] = _plain(oe);
    params['/Perms'] = _plain(aesBlock(_key, perms));
  }

  final Random _random;
  late final Uint8List _key;

  /// Each string and stream: a fresh random 16-byte IV, then AES-256-CBC with PKCS #7 padding.
  @override
  Uint8List encrypt(Uint8List input, PdfObjectBase object) {
    final iv = randomBytes(16, _random);
    return concat([iv, aesCbc(_key, iv, pkcs7(input))]);
  }

  // the encryption dictionary's own strings are never encrypted
  static PdfString _plain(Uint8List b) => PdfString(b, format: PdfStringFormat.binary, encrypted: false);

  /// The password as UTF-8, at most 127 bytes. (An ID number needs none of the standard's
  /// SASLprep: it's digits, or letters and digits.)
  static Uint8List _passwordBytes(String password) {
    final b = utf8.encode(password);
    return Uint8List.fromList(b.length > 127 ? b.sublist(0, 127) : b);
  }
}

/// The revision 6 password hash (ISO 32000-2, algorithm 2.B): SHA-256 of the password, salt and
/// [udata], then at least 64 rounds of AES-128 and SHA-256/384/512 chosen by the data itself.
Uint8List hash2B(Uint8List password, Uint8List salt, Uint8List udata) {
  var k = SHA256Digest().process(concat([password, salt, udata]));
  var round = 0;
  while (true) {
    final unit = concat([password, k, udata]);
    final k1 = BytesBuilder(copy: false);
    for (var i = 0; i < 64; i++) {
      k1.add(unit);
    }
    final e = aesCbc(Uint8List.sublistView(k, 0, 16), Uint8List.sublistView(k, 16, 32), k1.takeBytes());
    // the first 16 bytes as a big number, mod 3, is the sum of the bytes mod 3 (256 = 1 mod 3)
    var sum = 0;
    for (var i = 0; i < 16; i++) {
      sum += e[i];
    }
    final Digest next = switch (sum % 3) { 0 => SHA256Digest(), 1 => SHA384Digest(), _ => SHA512Digest() };
    k = next.process(e);
    round++;
    if (round >= 64 && e[e.length - 1] <= round - 32) break;
  }
  return Uint8List.sublistView(k, 0, 32);
}
