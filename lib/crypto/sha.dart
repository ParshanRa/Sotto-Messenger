import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

/// Pure-Dart cryptographic primitives:
/// - CSPRNG, constant-time equality, hex codecs
/// - SHA-1 (used only for BEP-5 DHT info_hash), SHA-256, SHA-512
/// - HMAC-SHA256, HKDF-SHA256, PBKDF2-HMAC-SHA256
/// - FIPS 202 SHA3-256, SHA3-512, SHAKE128, SHAKE256
class CryptoPrimitives {
  static final Random _rng = Random.secure();

  static Uint8List randomBytes(int n) {
    final out = Uint8List(n);
    for (var i = 0; i < n; i++) {
      out[i] = _rng.nextInt(256);
    }
    return out;
  }

  static bool constantTimeEquals(Uint8List? a, Uint8List? b) {
    if (a == null || b == null || a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static String toHex(Uint8List bytes) {
    const digits = '0123456789abcdef';
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(digits[(b >> 4) & 0x0F]);
      sb.write(digits[b & 0x0F]);
    }
    return sb.toString();
  }

  static Uint8List fromHex(String hex) {
    final clean = hex.trim();
    if (clean.length.isOdd) return Uint8List(0);
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      final v = int.tryParse(clean.substring(i * 2, i * 2 + 2), radix: 16);
      if (v == null) return Uint8List(0);
      out[i] = v;
    }
    return out;
  }

  static Uint8List concat(List<Uint8List> parts) {
    var total = 0;
    for (final p in parts) {
      total += p.length;
    }
    final out = Uint8List(total);
    var off = 0;
    for (final p in parts) {
      if (p.isNotEmpty) {
        out.setRange(off, off + p.length, p);
        off += p.length;
      }
    }
    return out;
  }

  static int compareBytes(Uint8List a, Uint8List b) {
    final n = a.length < b.length ? a.length : b.length;
    for (var i = 0; i < n; i++) {
      if (a[i] != b[i]) return a[i] - b[i];
    }
    return a.length - b.length;
  }

  static Uint8List sha1(Uint8List data) => _Sha1.hash(data);
  static Uint8List sha1Parts(List<Uint8List> parts) => _Sha1.hash(concat(parts));

  static Uint8List sha256(Uint8List data) => _Sha256.hash(data);
  static Uint8List sha256Parts(List<Uint8List> parts) => _Sha256.hash(concat(parts));

  static Uint8List sha512(Uint8List data) => _Sha512.hash(data);
  static Uint8List sha512Parts(List<Uint8List> parts) => _Sha512.hash(concat(parts));

  static Uint8List hmacSha256(Uint8List key, Uint8List data) {
    const blockSize = 64;
    final k = key.length > blockSize ? sha256(key) : key;
    final padKey = Uint8List(blockSize)..setRange(0, k.length, k);
    final ipad = Uint8List(blockSize);
    final opad = Uint8List(blockSize);
    for (var i = 0; i < blockSize; i++) {
      ipad[i] = padKey[i] ^ 0x36;
      opad[i] = padKey[i] ^ 0x5C;
    }
    final inner = sha256Parts([ipad, data]);
    return sha256Parts([opad, inner]);
  }

  static Uint8List hkdfSha256(
    Uint8List ikm,
    Uint8List? salt,
    Uint8List? info,
    int outLen,
  ) {
    final s = (salt == null || salt.isEmpty) ? Uint8List(32) : salt;
    final inf = info ?? Uint8List(0);
    final prk = hmacSha256(s, ikm);
    final out = Uint8List(outLen);
    var prev = Uint8List(0);
    var offset = 0;
    var counter = 1;
    while (offset < outLen) {
      final inp = Uint8List(prev.length + inf.length + 1);
      inp.setRange(0, prev.length, prev);
      inp.setRange(prev.length, prev.length + inf.length, inf);
      inp[inp.length - 1] = counter;
      counter++;
      prev = hmacSha256(prk, inp);
      final take = min(prev.length, outLen - offset);
      out.setRange(offset, offset + take, prev);
      offset += take;
    }
    return out;
  }

  static Uint8List pbkdf2HmacSha256(
    String password,
    Uint8List salt,
    int iterations,
    int dkLen,
  ) {
    final passBytes = Uint8List.fromList(utf8.encode(password));
    const hLen = 32;
    final blocks = (dkLen + hLen - 1) ~/ hLen;
    final out = Uint8List(dkLen);
    var outOff = 0;
    for (var b = 1; b <= blocks; b++) {
      final sb = Uint8List(salt.length + 4);
      sb.setRange(0, salt.length, salt);
      sb[salt.length] = (b >>> 24) & 0xFF;
      sb[salt.length + 1] = (b >>> 16) & 0xFF;
      sb[salt.length + 2] = (b >>> 8) & 0xFF;
      sb[salt.length + 3] = b & 0xFF;
      var u = hmacSha256(passBytes, sb);
      final t = Uint8List.fromList(u);
      for (var i = 1; i < iterations; i++) {
        u = hmacSha256(passBytes, u);
        for (var j = 0; j < hLen; j++) {
          t[j] ^= u[j];
        }
      }
      final take = min(hLen, dkLen - outOff);
      out.setRange(outOff, outOff + take, t);
      outOff += take;
    }
    return out;
  }

  static Uint8List sha3_256(Uint8List data) => Sha3.sha3_256([data]);
  static Uint8List sha3_256Parts(List<Uint8List> parts) => Sha3.sha3_256(parts);
  static Uint8List sha3_512Parts(List<Uint8List> parts) => Sha3.sha3_512(parts);
  static Uint8List shake128(Uint8List input, int outLen) => Sha3.shake128(input, outLen);
  static Uint8List shake256(Uint8List input, int outLen) => Sha3.shake256(input, outLen);

  static int crc32(Uint8List data) {
    var crc = 0xFFFFFFFF;
    for (final b in data) {
      crc ^= b;
      for (var i = 0; i < 8; i++) {
        if ((crc & 1) != 0) {
          crc = (crc >>> 1) ^ 0xEDB88320;
        } else {
          crc >>>= 1;
        }
      }
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  static Uint8List uint32Be(int v) => Uint8List.fromList([
        (v >>> 24) & 0xFF,
        (v >>> 16) & 0xFF,
        (v >>> 8) & 0xFF,
        v & 0xFF,
      ]);

  static int readUint32Be(Uint8List b, int off) =>
      ((b[off] & 0xFF) << 24) |
      ((b[off + 1] & 0xFF) << 16) |
      ((b[off + 2] & 0xFF) << 8) |
      (b[off + 3] & 0xFF);
}

class _Sha1 {
  static int _rotl(int x, int n) => ((x << n) | (x >>> (32 - n))) & 0xFFFFFFFF;

  static Uint8List hash(Uint8List data) {
    final len = data.length;
    final bitLen = len * 8;
    final padLen = ((len + 9 + 63) ~/ 64) * 64;
    final buf = Uint8List(padLen);
    buf.setRange(0, len, data);
    buf[len] = 0x80;
    final bd = ByteData.sublistView(buf);
    bd.setUint64(padLen - 8, bitLen, Endian.big);

    var h0 = 0x67452301;
    var h1 = 0xEFCDAB89;
    var h2 = 0x98BADCFE;
    var h3 = 0x10325476;
    var h4 = 0xC3D2E1F0;
    final w = Uint32List(80);

    for (var off = 0; off < padLen; off += 64) {
      for (var i = 0; i < 16; i++) {
        w[i] = bd.getUint32(off + i * 4, Endian.big);
      }
      for (var i = 16; i < 80; i++) {
        w[i] = _rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
      }
      var a = h0;
      var b = h1;
      var c = h2;
      var d = h3;
      var e = h4;
      for (var i = 0; i < 80; i++) {
        int f, k;
        if (i < 20) {
          f = (b & c) | ((~b & 0xFFFFFFFF) & d);
          k = 0x5A827999;
        } else if (i < 40) {
          f = b ^ c ^ d;
          k = 0x6ED9EBA1;
        } else if (i < 60) {
          f = (b & c) | (b & d) | (c & d);
          k = 0x8F1BBCDC;
        } else {
          f = b ^ c ^ d;
          k = 0xCA62C1D6;
        }
        final temp = (_rotl(a, 5) + f + e + k + w[i]) & 0xFFFFFFFF;
        e = d;
        d = c;
        c = _rotl(b, 30);
        b = a;
        a = temp;
      }
      h0 = (h0 + a) & 0xFFFFFFFF;
      h1 = (h1 + b) & 0xFFFFFFFF;
      h2 = (h2 + c) & 0xFFFFFFFF;
      h3 = (h3 + d) & 0xFFFFFFFF;
      h4 = (h4 + e) & 0xFFFFFFFF;
    }

    final out = Uint8List(20);
    final obd = ByteData.sublistView(out);
    obd.setUint32(0, h0, Endian.big);
    obd.setUint32(4, h1, Endian.big);
    obd.setUint32(8, h2, Endian.big);
    obd.setUint32(12, h3, Endian.big);
    obd.setUint32(16, h4, Endian.big);
    return out;
  }
}

class _Sha256 {
  static const List<int> _k = [
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
    0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
    0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
    0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
    0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
    0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
    0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
  ];

  static int _rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xFFFFFFFF;

  static Uint8List hash(Uint8List data) {
    final len = data.length;
    final bitLen = len * 8;
    final padLen = ((len + 9 + 63) ~/ 64) * 64;
    final buf = Uint8List(padLen);
    buf.setRange(0, len, data);
    buf[len] = 0x80;
    final bd = ByteData.sublistView(buf);
    bd.setUint64(padLen - 8, bitLen, Endian.big);

    var h0 = 0x6a09e667;
    var h1 = 0xbb67ae85;
    var h2 = 0x3c6ef372;
    var h3 = 0xa54ff53a;
    var h4 = 0x510e527f;
    var h5 = 0x9b05688c;
    var h6 = 0x1f83d9ab;
    var h7 = 0x5be0cd19;
    final w = Uint32List(64);

    for (var off = 0; off < padLen; off += 64) {
      for (var i = 0; i < 16; i++) {
        w[i] = bd.getUint32(off + i * 4, Endian.big);
      }
      for (var i = 16; i < 64; i++) {
        final s0 = _rotr(w[i - 15], 7) ^ _rotr(w[i - 15], 18) ^ (w[i - 15] >>> 3);
        final s1 = _rotr(w[i - 2], 17) ^ _rotr(w[i - 2], 19) ^ (w[i - 2] >>> 10);
        w[i] = (w[i - 16] + s0 + w[i - 7] + s1) & 0xFFFFFFFF;
      }
      var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7;
      for (var i = 0; i < 64; i++) {
        final s1 = _rotr(e, 6) ^ _rotr(e, 11) ^ _rotr(e, 25);
        final ch = (e & f) ^ ((~e & 0xFFFFFFFF) & g);
        final t1 = (h + s1 + ch + _k[i] + w[i]) & 0xFFFFFFFF;
        final s0 = _rotr(a, 2) ^ _rotr(a, 13) ^ _rotr(a, 22);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final t2 = (s0 + maj) & 0xFFFFFFFF;
        h = g;
        g = f;
        f = e;
        e = (d + t1) & 0xFFFFFFFF;
        d = c;
        c = b;
        b = a;
        a = (t1 + t2) & 0xFFFFFFFF;
      }
      h0 = (h0 + a) & 0xFFFFFFFF;
      h1 = (h1 + b) & 0xFFFFFFFF;
      h2 = (h2 + c) & 0xFFFFFFFF;
      h3 = (h3 + d) & 0xFFFFFFFF;
      h4 = (h4 + e) & 0xFFFFFFFF;
      h5 = (h5 + f) & 0xFFFFFFFF;
      h6 = (h6 + g) & 0xFFFFFFFF;
      h7 = (h7 + h) & 0xFFFFFFFF;
    }

    final out = Uint8List(32);
    final obd = ByteData.sublistView(out);
    obd.setUint32(0, h0, Endian.big);
    obd.setUint32(4, h1, Endian.big);
    obd.setUint32(8, h2, Endian.big);
    obd.setUint32(12, h3, Endian.big);
    obd.setUint32(16, h4, Endian.big);
    obd.setUint32(20, h5, Endian.big);
    obd.setUint32(24, h6, Endian.big);
    obd.setUint32(28, h7, Endian.big);
    return out;
  }
}

class _Sha512 {
  static const List<int> _k = [
    0x428a2f98d728ae22, 0x7137449123ef65cd, 0xb5c0fbcfec4d3b2f, 0xe9b5dba58189dbbc,
    0x3956c25bf348b538, 0x59f111f1b605d019, 0x923f82a4af194f9b, 0xab1c5ed5da6d8118,
    0xd807aa98a3030242, 0x12835b0145706fbe, 0x243185be4ee4b28c, 0x550c7dc3d5ffb4e2,
    0x72be5d74f27b896f, 0x80deb1fe3b1696b1, 0x9bdc06a725c71235, 0xc19bf174cf692694,
    0xe49b69c19ef14ad2, 0xefbe4786384f25e3, 0x0fc19dc68b8cd5b5, 0x240ca1cc77ac9c65,
    0x2de92c6f592b0275, 0x4a7484aa6ea6e483, 0x5cb0a9dcbd41fbd4, 0x76f988da831153b5,
    0x983e5152ee66dfab, 0xa831c66d2db43210, 0xb00327c898fb213f, 0xbf597fc7beef0ee4,
    0xc6e00bf33da88fc2, 0xd5a79147930aa725, 0x06ca6351e003826f, 0x142929670a0e6e70,
    0x27b70a8546d22ffc, 0x2e1b21385c26c926, 0x4d2c6dfc5ac42aed, 0x53380d139d95b3df,
    0x650a73548baf63de, 0x766a0abb3c77b2a8, 0x81c2c92e47edaee6, 0x92722c851482353b,
    0xa2bfe8a14cf10364, 0xa81a664bbc423001, 0xc24b8b70d0f89791, 0xc76c51a30654be30,
    0xd192e819d6ef5218, 0xd69906245565a910, 0xf40e35855771202a, 0x106aa07032bbd1b8,
    0x19a4c116b8d2d0c8, 0x1e376c085141ab53, 0x2748774cdf8eeb99, 0x34b0bcb5e19b48a8,
    0x391c0cb3c5c95a63, 0x4ed8aa4ae3418acb, 0x5b9cca4f7763e373, 0x682e6ff3d6b2b8a3,
    0x748f82ee5defb2fc, 0x78a5636f43172f60, 0x84c87814a1f0ab72, 0x8cc702081a6439ec,
    0x90befffa23631e28, 0xa4506cebde82bde9, 0xbef9a3f7b2c67915, 0xc67178f2e372532b,
    0xca273eceea26619c, 0xd186b8c721c0c207, 0xeada7dd6cde0eb1e, 0xf57d4f7fee6ed178,
    0x06f067aa72176fba, 0x0a637dc5a2c898a6, 0x113f9804bef90dae, 0x1b710b35131c471b,
    0x28db77f523047d84, 0x32caab7b40c72493, 0x3c9ebe0a15c9bebc, 0x431d67c49c100d4c,
    0x4cc5d4becb3e42b6, 0x597f299cfc657e2a, 0x5fcb6fab3ad6faec, 0x6c44198c4a475817,
  ];

  static int _rotr(int x, int n) => (x >>> n) | (x << (64 - n));

  static Uint8List hash(Uint8List data) {
    final len = data.length;
    final bitLen = len * 8;
    final padLen = ((len + 17 + 127) ~/ 128) * 128;
    final buf = Uint8List(padLen);
    buf.setRange(0, len, data);
    buf[len] = 0x80;
    final bd = ByteData.sublistView(buf);
    bd.setUint64(padLen - 8, bitLen, Endian.big);

    var h0 = 0x6a09e667f3bcc908;
    var h1 = 0xbb67ae8584caa73b;
    var h2 = 0x3c6ef372fe94f82b;
    var h3 = 0xa54ff53a5f1d36f1;
    var h4 = 0x510e527fade682d1;
    var h5 = 0x9b05688c2b3e6c1f;
    var h6 = 0x1f83d9abfb41bd6b;
    var h7 = 0x5be0cd19137e2179;
    final w = Int64List(80);

    for (var off = 0; off < padLen; off += 128) {
      for (var i = 0; i < 16; i++) {
        w[i] = bd.getInt64(off + i * 8, Endian.big);
      }
      for (var i = 16; i < 80; i++) {
        final s0 = _rotr(w[i - 15], 1) ^ _rotr(w[i - 15], 8) ^ (w[i - 15] >>> 7);
        final s1 = _rotr(w[i - 2], 19) ^ _rotr(w[i - 2], 61) ^ (w[i - 2] >>> 6);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
      }
      var a = h0, b = h1, c = h2, d = h3, e = h4, f = h5, g = h6, h = h7;
      for (var i = 0; i < 80; i++) {
        final s1 = _rotr(e, 14) ^ _rotr(e, 18) ^ _rotr(e, 41);
        final ch = (e & f) ^ ((~e) & g);
        final t1 = h + s1 + ch + _k[i] + w[i];
        final s0 = _rotr(a, 28) ^ _rotr(a, 34) ^ _rotr(a, 39);
        final maj = (a & b) ^ (a & c) ^ (b & c);
        final t2 = s0 + maj;
        h = g;
        g = f;
        f = e;
        e = d + t1;
        d = c;
        c = b;
        b = a;
        a = t1 + t2;
      }
      h0 += a;
      h1 += b;
      h2 += c;
      h3 += d;
      h4 += e;
      h5 += f;
      h6 += g;
      h7 += h;
    }

    final out = Uint8List(64);
    final obd = ByteData.sublistView(out);
    obd.setInt64(0, h0, Endian.big);
    obd.setInt64(8, h1, Endian.big);
    obd.setInt64(16, h2, Endian.big);
    obd.setInt64(24, h3, Endian.big);
    obd.setInt64(32, h4, Endian.big);
    obd.setInt64(40, h5, Endian.big);
    obd.setInt64(48, h6, Endian.big);
    obd.setInt64(56, h7, Endian.big);
    return out;
  }
}

/// Pure-Dart NIST FIPS 202 (SHA3-256, SHA3-512, SHAKE128, SHAKE256).
class Sha3 {
  static const List<int> _rc = [
    0x0000000000000001, 0x0000000000008082, -0x7fffffffffff7f76, -0x7fffffff7fff8000,
    0x000000000000808B, 0x0000000080000001, -0x7fffffff7fff7f7f, -0x7fffffffffff7ff7,
    0x000000000000008A, 0x0000000000000088, 0x0000000080008009, 0x000000008000000A,
    0x000000008000808B, -0x7fffffffffffff75, -0x7fffffffffff7f77, -0x7fffffffffff7ffd,
    -0x7fffffffffff7ffe, -0x7fffffffffffff80, 0x000000000000800A, -0x7fffffff7ffffff6,
    -0x7fffffff7fff7f7f, -0x7fffffffffff7f80, 0x0000000080000001, -0x7fffffff7fff7ff8,
  ];

  static const List<int> _rotc = [
    1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14,
    27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44,
  ];

  static const List<int> _piln = [
    10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4,
    15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1,
  ];

  static int _rol64(int x, int s) => (x << s) | (x >>> (64 - s));

  static void keccakF1600(Int64List st) {
    final bc = Int64List(5);
    for (var r = 0; r < 24; r++) {
      for (var i = 0; i < 5; i++) {
        bc[i] = st[i] ^ st[i + 5] ^ st[i + 10] ^ st[i + 15] ^ st[i + 20];
      }
      for (var i = 0; i < 5; i++) {
        final t = bc[(i + 4) % 5] ^ _rol64(bc[(i + 1) % 5], 1);
        for (var j = 0; j < 25; j += 5) {
          st[j + i] ^= t;
        }
      }
      var tmp = st[1];
      for (var i = 0; i < 24; i++) {
        final j = _piln[i];
        bc[0] = st[j];
        st[j] = _rol64(tmp, _rotc[i]);
        tmp = bc[0];
      }
      for (var j = 0; j < 25; j += 5) {
        for (var i = 0; i < 5; i++) {
          bc[i] = st[j + i];
        }
        for (var i = 0; i < 5; i++) {
          st[j + i] ^= (~bc[(i + 1) % 5]) & bc[(i + 2) % 5];
        }
      }
      st[0] ^= _rc[r];
    }
  }

  static void _xorByte(Int64List st, int byteIdx, int b) {
    st[byteIdx >>> 3] ^= (b & 0xFF) << ((byteIdx & 7) << 3);
  }

  static int _readByte(Int64List st, int byteIdx) =>
      (st[byteIdx >>> 3] >>> ((byteIdx & 7) << 3)) & 0xFF;

  static Uint8List _sponge(int rate, int domainSep, Uint8List input, int outLen) {
    final st = Int64List(25);
    var pos = 0;
    for (final b in input) {
      _xorByte(st, pos++, b);
      if (pos == rate) {
        keccakF1600(st);
        pos = 0;
      }
    }
    _xorByte(st, pos, domainSep);
    _xorByte(st, rate - 1, 0x80);
    keccakF1600(st);

    final out = Uint8List(outLen);
    var outPos = 0;
    while (outPos < outLen) {
      final chunk = min(rate, outLen - outPos);
      for (var i = 0; i < chunk; i++) {
        out[outPos + i] = _readByte(st, i);
      }
      outPos += chunk;
      if (outPos < outLen) keccakF1600(st);
    }
    return out;
  }

  static Uint8List sha3_256(List<Uint8List> parts) =>
      _sponge(136, 0x06, CryptoPrimitives.concat(parts), 32);

  static Uint8List sha3_512(List<Uint8List> parts) =>
      _sponge(72, 0x06, CryptoPrimitives.concat(parts), 64);

  static Uint8List shake128(Uint8List input, int outLen) =>
      _sponge(168, 0x1F, input, outLen);

  static Uint8List shake256(Uint8List input, int outLen) =>
      _sponge(136, 0x1F, input, outLen);
}

class Shake128Xof {
  final Int64List _st = Int64List(25);
  int _pos = 0;

  Shake128Xof(Uint8List input) {
    var p = 0;
    for (final b in input) {
      Sha3._xorByte(_st, p++, b);
      if (p == 168) {
        Sha3.keccakF1600(_st);
        p = 0;
      }
    }
    Sha3._xorByte(_st, p, 0x1F);
    Sha3._xorByte(_st, 167, 0x80);
    Sha3.keccakF1600(_st);
  }

  int nextByte() {
    if (_pos == 168) {
      Sha3.keccakF1600(_st);
      _pos = 0;
    }
    return Sha3._readByte(_st, _pos++);
  }
}
