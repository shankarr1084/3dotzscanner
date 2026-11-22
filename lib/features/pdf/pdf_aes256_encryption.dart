// PdfEncryption is public API, but the object types it needs (PdfDict,
// PdfNum, PdfString, PdfObjectBase...) are only reachable through the
// package's src/ paths. pubspec.lock pins the version, so an upgrade that
// moves them fails to compile rather than misbehaving.
// ignore_for_file: implementation_imports

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/src/pdf/format/bool.dart';
import 'package:pdf/src/pdf/format/dict.dart';
import 'package:pdf/src/pdf/format/num.dart';
import 'package:pdf/src/pdf/format/object_base.dart';
import 'package:pdf/src/pdf/format/string.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/modes/cbc.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/digests/sha384.dart';
import 'package:pointycastle/digests/sha512.dart';
import 'package:pointycastle/api.dart';

/// PDF Standard Security Handler, AES-256 (V5 / R6, ISO 32000-2 §7.6.4).
///
/// - A random 256-bit file key encrypts every string and stream with
///   AES-256-CBC, a fresh random IV each time, PKCS#7 padding (AESV3).
/// - The file key is wrapped under the user password (/U, /UE) via the
///   spec's hardened hash (Algorithm 2.B) and under a random owner password
///   (/O, /OE) that is never stored or shown, so nobody holds owner rights.
/// - All permissions are granted (/P): the password protects
///   confidentiality; permission flags are only advisory in PDF anyway.
///
/// Passwords must be printable ASCII (see [isValidPassword]): the spec
/// requires SASLprep normalisation for non-ASCII passwords, which Dart does
/// not provide, and skipping it breaks interoperability for such passwords.
class PdfAes256Encryption extends PdfEncryption {
  PdfAes256Encryption(
    super.pdfDocument, {
    required String userPassword,
    Random? random,
  }) : _random = random ?? Random.secure() {
    if (!isValidPassword(userPassword)) {
      throw ArgumentError.value('***', 'userPassword', 'invalid password');
    }
    _fileKey = _bytes(32);
    final user = Uint8List.fromList(ascii.encode(userPassword));
    final owner = _bytes(32); // random, discarded

    final uValidationSalt = _bytes(8), uKeySalt = _bytes(8);
    final u = Uint8List.fromList([
      ...hash(user, uValidationSalt, Uint8List(0)),
      ...uValidationSalt,
      ...uKeySalt,
    ]);
    final ue = _aesCbcNoPad(
      hash(user, uKeySalt, Uint8List(0)),
      Uint8List(16),
      _fileKey,
    );

    final oValidationSalt = _bytes(8), oKeySalt = _bytes(8);
    final o = Uint8List.fromList([
      ...hash(owner, oValidationSalt, u),
      ...oValidationSalt,
      ...oKeySalt,
    ]);
    final oe = _aesCbcNoPad(hash(owner, oKeySalt, u), Uint8List(16), _fileKey);

    final perms = Uint8List(16)
      ..buffer.asByteData().setInt32(0, permissions, Endian.little)
      ..setRange(4, 8, const [0xFF, 0xFF, 0xFF, 0xFF])
      ..setRange(8, 12, ascii.encode('Tadb')) // T = metadata encrypted
      ..setRange(12, 16, _bytes(4));
    // ECB of a single block == CBC with a zero IV.
    final encryptedPerms = _aesCbcNoPad(_fileKey, Uint8List(16), perms);

    PdfString bin(Uint8List v) =>
        PdfString(v, format: PdfStringFormat.binary, encrypted: false);

    params
      ..['/Filter'] = const PdfName('/Standard')
      ..['/V'] = const PdfNum(5)
      ..['/R'] = const PdfNum(6)
      ..['/Length'] = const PdfNum(256)
      ..['/CF'] = PdfDict({
        '/StdCF': PdfDict({
          '/AuthEvent': const PdfName('/DocOpen'),
          '/CFM': const PdfName('/AESV3'),
          '/Length': const PdfNum(32),
        }),
      })
      ..['/StmF'] = const PdfName('/StdCF')
      ..['/StrF'] = const PdfName('/StdCF')
      ..['/O'] = bin(o)
      ..['/U'] = bin(u)
      ..['/OE'] = bin(oe)
      ..['/UE'] = bin(ue)
      ..['/P'] = const PdfNum(permissions)
      ..['/Perms'] = bin(encryptedPerms)
      ..['/EncryptMetadata'] = const PdfBool(true);

    // AES-256 R6 is PDF 2.0 / Adobe extension level 8 of PDF 1.7.
    pdfDocument.catalog.params['/Extensions'] = PdfDict({
      '/ADBE': PdfDict({
        '/BaseVersion': const PdfName('/1.7'),
        '/ExtensionLevel': const PdfNum(8),
      }),
    });
  }

  /// All permission bits granted (bits 1–2 must be 0).
  static const permissions = -4;
  static const maxPasswordLength = 127;
  static const minPasswordLength = 4;

  static bool isValidPassword(String p) =>
      p.length >= minPasswordLength &&
      p.length <= maxPasswordLength &&
      p.codeUnits.every((c) => c >= 0x20 && c <= 0x7E);

  final Random _random;
  late final Uint8List _fileKey;

  @override
  Uint8List encrypt(Uint8List input, PdfObjectBase object) {
    final iv = _bytes(16);
    final padLen = 16 - input.length % 16;
    final padded = Uint8List(input.length + padLen)
      ..setRange(0, input.length, input)
      ..fillRange(input.length, input.length + padLen, padLen);
    return Uint8List.fromList([...iv, ..._aesCbcNoPad(_fileKey, iv, padded)]);
  }

  /// ISO 32000-2 Algorithm 2.B: the R6 password hash.
  static Uint8List hash(Uint8List password, Uint8List salt, Uint8List udata) {
    var k = SHA256Digest().process(
      Uint8List.fromList([...password, ...salt, ...udata]),
    );
    for (var round = 0; ; round++) {
      final block = [...password, ...k, ...udata];
      final k1 = Uint8List(block.length * 64);
      for (var i = 0; i < 64; i++) {
        k1.setRange(i * block.length, (i + 1) * block.length, block);
      }
      final e = _aesCbcNoPad(
        Uint8List.sublistView(k, 0, 16),
        Uint8List.sublistView(k, 16, 32),
        k1,
        keyBits: 128,
      );
      // First 16 bytes of E as a big-endian number, mod 3 == byte sum mod 3.
      var sum = 0;
      for (var i = 0; i < 16; i++) {
        sum += e[i];
      }
      k = switch (sum % 3) {
        0 => SHA256Digest().process(e),
        1 => SHA384Digest().process(e),
        _ => SHA512Digest().process(e),
      };
      if (round >= 63 && e.last <= round - 31) break;
    }
    return Uint8List.sublistView(k, 0, 32);
  }

  static Uint8List _aesCbcNoPad(
    Uint8List key,
    Uint8List iv,
    Uint8List data, {
    int keyBits = 256,
  }) {
    assert(key.length * 8 == keyBits && data.length % 16 == 0);
    final cipher = CBCBlockCipher(AESEngine())
      ..init(true, ParametersWithIV(KeyParameter(key), iv));
    final out = Uint8List(data.length);
    for (var off = 0; off < data.length; off += 16) {
      cipher.processBlock(data, off, out, off);
    }
    return out;
  }

  Uint8List _bytes(int n) =>
      Uint8List.fromList(List.generate(n, (_) => _random.nextInt(256)));
}
