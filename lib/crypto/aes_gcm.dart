import 'dart:typed_data';
import 'sha.dart';

/// Pure-Dart FIPS 197 AES-256 + NIST SP 800-38D AES-256-GCM.
/// Zero external dependencies — byte-for-byte compatible with Android JCA / Windows CNG.
class AesGcm {
  static const List<int> _sbox = [
    0x63, 0x7c, 0x77, 0x7b, 0xf2, 0x6b, 0x6f, 0xc5, 0x30, 0x01, 0x67, 0x2b, 0xfe, 0xd7, 0xab, 0x76,
    0xca, 0x82, 0xc9, 0x7d, 0xfa, 0x59, 0x47, 0xf0, 0xad, 0xd4, 0xa2, 0xaf, 0x9c, 0xa4, 0x72, 0xc0,
    0xb7, 0xfd, 0x93, 0x26, 0x36, 0x3f, 0xf7, 0xcc, 0x34, 0xa5, 0xe5, 0xf1, 0x71, 0xd8, 0x31, 0x15,
    0x04, 0xc7, 0x23, 0xc3, 0x18, 0x96, 0x05, 0x9a, 0x07, 0x12, 0x80, 0xe2, 0xeb, 0x27, 0xb2, 0x75,
    0x09, 0x83, 0x2c, 0x1a, 0x1b, 0x6e, 0x5a, 0xa0, 0x52, 0x3b, 0xd6, 0xb3, 0x29, 0xe3, 0x2f, 0x84,
    0x53, 0xd1, 0x00, 0xed, 0x20, 0xfc, 0xb1, 0x5b, 0x6a, 0xcb, 0xbe, 0x39, 0x4a, 0x4c, 0x58, 0xcf,
    0xd0, 0xef, 0xaa, 0xfb, 0x43, 0x4d, 0x33, 0x85, 0x45, 0xf9, 0x02, 0x7f, 0x50, 0x3c, 0x9f, 0xa8,
    0x51, 0xa3, 0x40, 0x8f, 0x92, 0x9d, 0x38, 0xf5, 0xbc, 0xb6, 0xda, 0x21, 0x10, 0xff, 0xf3, 0xd2,
    0xcd, 0x0c, 0x13, 0xec, 0x5f, 0x97, 0x44, 0x17, 0xc4, 0xa7, 0x7e, 0x3d, 0x64, 0x5d, 0x19, 0x73,
    0x60, 0x81, 0x4f, 0xdc, 0x22, 0x2a, 0x90, 0x88, 0x46, 0xee, 0xb8, 0x14, 0xde, 0x5e, 0x0b, 0xdb,
    0xe0, 0x32, 0x3a, 0x0a, 0x49, 0x06, 0x24, 0x5c, 0xc2, 0xd3, 0xac, 0x62, 0x91, 0x95, 0xe4, 0x79,
    0xe7, 0xc8, 0x37, 0x6d, 0x8d, 0xd5, 0x4e, 0xa9, 0x6c, 0x56, 0xf4, 0xea, 0x65, 0x7a, 0xae, 0x08,
    0xba, 0x78, 0x25, 0x2e, 0x1c, 0xa6, 0xb4, 0xc6, 0xe8, 0xdd, 0x74, 0x1f, 0x4b, 0xbd, 0x8b, 0x8a,
    0x70, 0x3e, 0xb5, 0x66, 0x48, 0x03, 0xf6, 0x0e, 0x61, 0x35, 0x57, 0xb9, 0x86, 0xc1, 0x1d, 0x9e,
    0xe1, 0xf8, 0x98, 0x11, 0x69, 0xd9, 0x8e, 0x94, 0x9b, 0x1e, 0x87, 0xe9, 0xce, 0x55, 0x28, 0xdf,
    0x8c, 0xa1, 0x89, 0x0d, 0xbf, 0xe6, 0x42, 0x68, 0x41, 0x99, 0x2d, 0x0f, 0xb0, 0x54, 0xbb, 0x16,
  ];

  static const List<int> _rcon = [
    0x00, 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40,
  ];

  static int _xtime(int a) => ((a << 1) ^ (((a >>> 7) & 1) * 0x1b)) & 0xFF;

  static Uint8List _expandKey256(Uint8List key) {
    if (key.length != 32) {
      throw ArgumentError('AES-256 requires a 32-byte key');
    }
    final rk = Uint8List(240);
    rk.setRange(0, 32, key);
    var bytesGen = 32;
    var rconIdx = 1;
    final temp = Uint8List(4);
    while (bytesGen < 240) {
      temp[0] = rk[bytesGen - 4];
      temp[1] = rk[bytesGen - 3];
      temp[2] = rk[bytesGen - 2];
      temp[3] = rk[bytesGen - 1];
      if (bytesGen % 32 == 0) {
        final t = temp[0];
        temp[0] = _sbox[temp[1]] ^ _rcon[rconIdx++];
        temp[1] = _sbox[temp[2]];
        temp[2] = _sbox[temp[3]];
        temp[3] = _sbox[t];
      } else if (bytesGen % 32 == 16) {
        temp[0] = _sbox[temp[0]];
        temp[1] = _sbox[temp[1]];
        temp[2] = _sbox[temp[2]];
        temp[3] = _sbox[temp[3]];
      }
      for (var i = 0; i < 4; i++) {
        rk[bytesGen] = rk[bytesGen - 32] ^ temp[i];
        bytesGen++;
      }
    }
    return rk;
  }

  static void _aesEncryptBlock(Uint8List rk, Uint8List input, Uint8List output) {
    final s = Uint8List.fromList(input);
    for (var i = 0; i < 16; i++) {
      s[i] ^= rk[i];
    }
    for (var round = 1; round <= 14; round++) {
      // SubBytes
      for (var i = 0; i < 16; i++) {
        s[i] = _sbox[s[i]];
      }
      // ShiftRows
      var t = s[1];
      s[1] = s[5];
      s[5] = s[9];
      s[9] = s[13];
      s[13] = t;
      t = s[2];
      final t2 = s[6];
      s[2] = s[10];
      s[6] = s[14];
      s[10] = t;
      s[14] = t2;
      t = s[15];
      s[15] = s[11];
      s[11] = s[7];
      s[7] = s[3];
      s[3] = t;

      // MixColumns (except final round)
      if (round < 14) {
        for (var c = 0; c < 4; c++) {
          final i = c * 4;
          final a0 = s[i], a1 = s[i + 1], a2 = s[i + 2], a3 = s[i + 3];
          final xorAll = a0 ^ a1 ^ a2 ^ a3;
          s[i] ^= xorAll ^ _xtime(a0 ^ a1);
          s[i + 1] ^= xorAll ^ _xtime(a1 ^ a2);
          s[i + 2] ^= xorAll ^ _xtime(a2 ^ a3);
          s[i + 3] ^= xorAll ^ _xtime(a3 ^ a0);
        }
      }

      final roff = round * 16;
      for (var i = 0; i < 16; i++) {
        s[i] ^= rk[roff + i];
      }
    }
    output.setRange(0, 16, s);
  }

  static void _gf128Mul(Uint8List x, Uint8List h, Uint8List out) {
    final z = Uint8List(16);
    final v = Uint8List.fromList(h);
    for (var i = 0; i < 128; i++) {
      final bit = (x[i >>> 3] >>> (7 - (i & 7))) & 1;
      if (bit != 0) {
        for (var j = 0; j < 16; j++) {
          z[j] ^= v[j];
        }
      }
      final lsb = v[15] & 1;
      for (var j = 15; j > 0; j--) {
        v[j] = ((v[j] >>> 1) | ((v[j - 1] & 1) << 7)) & 0xFF;
      }
      v[0] >>>= 1;
      if (lsb != 0) {
        v[0] ^= 0xE1;
      }
    }
    out.setRange(0, 16, z);
  }

  static Uint8List _ghash(Uint8List h, Uint8List aad, Uint8List ct) {
    final y = Uint8List(16);
    final tmp = Uint8List(16);

    void absorb(Uint8List data) {
      for (var off = 0; off < data.length; off += 16) {
        final end = (off + 16 < data.length) ? off + 16 : data.length;
        for (var i = 0; i < end - off; i++) {
          y[i] ^= data[off + i];
        }
        _gf128Mul(y, h, tmp);
        y.setRange(0, 16, tmp);
      }
    }

    if (aad.isNotEmpty) absorb(aad);
    if (ct.isNotEmpty) absorb(ct);

    final lenBlock = Uint8List(16);
    final bd = ByteData.sublistView(lenBlock);
    bd.setUint64(0, aad.length * 8, Endian.big);
    bd.setUint64(8, ct.length * 8, Endian.big);
    for (var i = 0; i < 16; i++) {
      y[i] ^= lenBlock[i];
    }
    _gf128Mul(y, h, tmp);
    return tmp;
  }

  static Uint8List _buildJ0(Uint8List h, Uint8List nonce) {
    if (nonce.length == 12) {
      final j0 = Uint8List(16);
      j0.setRange(0, 12, nonce);
      j0[15] = 1;
      return j0;
    }
    return _ghash(h, Uint8List(0), nonce);
  }

  static void _inc32(Uint8List block) {
    for (var i = 15; i >= 12; i--) {
      block[i] = (block[i] + 1) & 0xFF;
      if (block[i] != 0) break;
    }
  }

  static Uint8List _gctr(Uint8List rk, Uint8List icb, Uint8List input) {
    final out = Uint8List(input.length);
    final cb = Uint8List.fromList(icb);
    final stream = Uint8List(16);
    for (var off = 0; off < input.length; off += 16) {
      _aesEncryptBlock(rk, cb, stream);
      final take = (off + 16 < input.length) ? 16 : input.length - off;
      for (var i = 0; i < take; i++) {
        out[off + i] = input[off + i] ^ stream[i];
      }
      _inc32(cb);
    }
    return out;
  }

  static Uint8List seal(
    Uint8List key,
    Uint8List nonce,
    Uint8List plaintext,
    Uint8List? aad,
  ) {
    final rk = _expandKey256(key);
    final h = Uint8List(16);
    _aesEncryptBlock(rk, Uint8List(16), h);
    final j0 = _buildJ0(h, nonce);
    final icb = Uint8List.fromList(j0);
    _inc32(icb);
    final ct = _gctr(rk, icb, plaintext);
    final s = _ghash(h, aad ?? Uint8List(0), ct);
    final tag = _gctr(rk, j0, s);
    final out = Uint8List(ct.length + 16);
    out.setRange(0, ct.length, ct);
    out.setRange(ct.length, ct.length + 16, tag);
    return out;
  }

  static Uint8List? open(
    Uint8List key,
    Uint8List nonce,
    Uint8List ctWithTag,
    Uint8List? aad,
  ) {
    if (ctWithTag.length < 16) return null;
    try {
      final rk = _expandKey256(key);
      final h = Uint8List(16);
      _aesEncryptBlock(rk, Uint8List(16), h);
      final j0 = _buildJ0(h, nonce);
      final ctLen = ctWithTag.length - 16;
      final ct = Uint8List.sublistView(ctWithTag, 0, ctLen);
      final gotTag = Uint8List.sublistView(ctWithTag, ctLen);
      final s = _ghash(h, aad ?? Uint8List(0), ct);
      final expectedTag = _gctr(rk, j0, s);
      if (!CryptoPrimitives.constantTimeEquals(gotTag, expectedTag)) {
        return null;
      }
      final icb = Uint8List.fromList(j0);
      _inc32(icb);
      return _gctr(rk, icb, ct);
    } catch (_) {
      return null;
    }
  }
}
