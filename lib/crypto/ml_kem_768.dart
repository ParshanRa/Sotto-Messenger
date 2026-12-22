import 'dart:typed_data';
import 'sha.dart';

/// Pure-Dart NIST FIPS 203 ML-KEM-768 (Post-Quantum Key Encapsulation Mechanism, Category 3).
/// Zero external dependencies — 100% byte-for-byte compatible with Android MlKem768.kt & Windows MlKem768.cs.
class MlKem768 {
  static const int q = 3329;
  static const int n = 256;
  static const int k = 3;
  static const int ekSize = 1184;
  static const int dkSize = 2400;
  static const int ctSize = 1088;
  static const int ssSize = 32;
  static const int seedSize = 64;

  static final Int32List _zetaNtt = _buildZetaNtt();
  static final Int32List _gammaMul = _buildGammaMul();

  static Int32List _buildZetaNtt() {
    final t = Int32List(128);
    for (var i = 0; i < 128; i++) {
      t[i] = _modPow(17, _bitRev7(i), q);
    }
    return t;
  }

  static Int32List _buildGammaMul() {
    final t = Int32List(128);
    for (var i = 0; i < 128; i++) {
      t[i] = _modPow(17, 2 * _bitRev7(i) + 1, q);
    }
    return t;
  }

  static int _bitRev7(int x) {
    var v = x;
    var r = 0;
    for (var i = 0; i < 7; i++) {
      r = (r << 1) | (v & 1);
      v >>>= 1;
    }
    return r;
  }

  static int _modPow(int b, int e, int m) {
    var r = 1;
    var a = b % m;
    var exp = e;
    while (exp > 0) {
      if ((exp & 1) != 0) r = (r * a) % m;
      a = (a * a) % m;
      exp >>>= 1;
    }
    return r;
  }

  static int _compress(int x, int d) {
    final num = (x << d) + 1664;
    return (num ~/ q) & ((1 << d) - 1);
  }

  static int _decompress(int y, int d) => (y * q + (1 << (d - 1))) >>> d;

  static void _ntt(Int32List f) {
    var i = 1;
    var len = 128;
    while (len >= 2) {
      var start = 0;
      while (start < 256) {
        final zeta = _zetaNtt[i++];
        for (var j = start; j < start + len; j++) {
          final t = (zeta * f[j + len]) % q;
          final a = f[j] - t;
          f[j + len] = a < 0 ? a + q : a;
          final b = f[j] + t;
          f[j] = b >= q ? b - q : b;
        }
        start += 2 * len;
      }
      len >>>= 1;
    }
  }

  static void _invNtt(Int32List f) {
    var i = 127;
    var len = 2;
    while (len <= 128) {
      var start = 0;
      while (start < 256) {
        final zeta = _zetaNtt[i--];
        for (var j = start; j < start + len; j++) {
          final t = f[j];
          final s = t + f[j + len];
          f[j] = s >= q ? s - q : s;
          var diff = f[j + len] - t;
          if (diff < 0) diff += q;
          f[j + len] = (zeta * diff) % q;
        }
        start += 2 * len;
      }
      len <<= 1;
    }
    for (var j = 0; j < 256; j++) {
      f[j] = (f[j] * 3303) % q;
    }
  }

  static void _multiplyNttsAdd(Int32List acc, Int32List a, Int32List b) {
    for (var i = 0; i < 128; i++) {
      final idx = 2 * i;
      final a0 = a[idx], a1 = a[idx + 1];
      final b0 = b[idx], b1 = b[idx + 1];
      final c0 = (a0 * b0 + ((a1 * b1) % q) * _gammaMul[i]) % q;
      final c1 = (a0 * b1 + a1 * b0) % q;
      final s0 = acc[idx] + c0;
      acc[idx] = s0 >= q ? s0 - q : s0;
      final s1 = acc[idx + 1] + c1;
      acc[idx + 1] = s1 >= q ? s1 - q : s1;
    }
  }

  static void _polyAdd(Int32List dst, Int32List src) {
    for (var i = 0; i < 256; i++) {
      final s = dst[i] + src[i];
      dst[i] = s >= q ? s - q : s;
    }
  }

  static void _polySub(Int32List dst, Int32List src) {
    for (var i = 0; i < 256; i++) {
      final d = dst[i] - src[i];
      dst[i] = d < 0 ? d + q : d;
    }
  }

  static Int32List _sampleNtt(Uint8List rho, int b1, int b2) {
    final seed = Uint8List(34);
    seed.setRange(0, 32, rho);
    seed[32] = b1;
    seed[33] = b2;
    final xof = Shake128Xof(seed);
    final a = Int32List(256);
    var j = 0;
    while (j < 256) {
      final c0 = xof.nextByte();
      final c1 = xof.nextByte();
      final c2 = xof.nextByte();
      final d1 = c0 | ((c1 & 0x0F) << 8);
      final d2 = (c1 >>> 4) | (c2 << 4);
      if (d1 < q) a[j++] = d1;
      if (d2 < q && j < 256) a[j++] = d2;
    }
    return a;
  }

  static Int32List _samplePolyCbd2(Uint8List sigma, int nonce) {
    final prfIn = Uint8List(33);
    prfIn.setRange(0, 32, sigma);
    prfIn[32] = nonce;
    final b = Sha3.shake256(prfIn, 128);
    final f = Int32List(256);
    for (var i = 0; i < 256; i++) {
      final bitPos = 4 * i;
      final byteVal = (b[bitPos >>> 3] >>> (bitPos & 7)) & 0x0F;
      final x = (byteVal & 1) + ((byteVal >>> 1) & 1);
      final y = ((byteVal >>> 2) & 1) + ((byteVal >>> 3) & 1);
      final diff = x - y;
      f[i] = diff < 0 ? diff + q : diff;
    }
    return f;
  }

  static Uint8List _byteEncode(Int32List f, int d) {
    final out = Uint8List(32 * d);
    var bitBuf = 0;
    var bitCnt = 0;
    var outPos = 0;
    final mask = (1 << d) - 1;
    for (var i = 0; i < 256; i++) {
      bitBuf |= (f[i] & mask) << bitCnt;
      bitCnt += d;
      while (bitCnt >= 8) {
        out[outPos++] = bitBuf & 0xFF;
        bitBuf >>>= 8;
        bitCnt -= 8;
      }
    }
    return out;
  }

  static Int32List? _byteDecode(
    Uint8List data,
    int offset,
    int d,
    bool checkModQ,
  ) {
    final f = Int32List(256);
    var bitBuf = 0;
    var bitCnt = 0;
    var inPos = offset;
    final mask = (1 << d) - 1;
    for (var i = 0; i < 256; i++) {
      while (bitCnt < d) {
        bitBuf |= (data[inPos++] & 0xFF) << bitCnt;
        bitCnt += 8;
      }
      final v = bitBuf & mask;
      bitBuf >>>= d;
      bitCnt -= d;
      if (checkModQ && v >= q) return null;
      f[i] = d == 12 ? (v % q) : v;
    }
    return f;
  }

  static (Uint8List ekPke, Uint8List dkPke) _kPkeKeyGen(Uint8List d32) {
    final dWithK = Uint8List(33);
    dWithK.setRange(0, 32, d32);
    dWithK[32] = k;
    final g = Sha3.sha3_512([dWithK]);
    final rho = Uint8List.sublistView(g, 0, 32);
    final sigma = Uint8List.sublistView(g, 32, 64);

    var nonce = 0;
    final sHat = List<Int32List>.generate(
      k,
      (_) => _samplePolyCbd2(sigma, nonce++)..also(_ntt),
    );
    final eHat = List<Int32List>.generate(
      k,
      (_) => _samplePolyCbd2(sigma, nonce++)..also(_ntt),
    );

    final tHat = List<Int32List>.generate(k, (i) {
      final acc = Int32List(256);
      for (var j = 0; j < k; j++) {
        final aij = _sampleNtt(rho, j, i);
        _multiplyNttsAdd(acc, aij, sHat[j]);
      }
      _polyAdd(acc, eHat[i]);
      return acc;
    });

    final ekPke = Uint8List(ekSize);
    final dkPke = Uint8List(384 * k);
    for (var i = 0; i < k; i++) {
      ekPke.setRange(i * 384, (i + 1) * 384, _byteEncode(tHat[i], 12));
      dkPke.setRange(i * 384, (i + 1) * 384, _byteEncode(sHat[i], 12));
    }
    ekPke.setRange(384 * k, ekSize, rho);
    return (ekPke, dkPke);
  }

  static Uint8List? _kPkeEncrypt(
    Uint8List ekPke,
    Uint8List m32,
    Uint8List r32,
  ) {
    final tHat = <Int32List>[];
    for (var i = 0; i < k; i++) {
      final dec = _byteDecode(ekPke, i * 384, 12, true);
      if (dec == null) return null;
      tHat.add(dec);
    }
    final rho = Uint8List.sublistView(ekPke, 384 * k, ekSize);

    var nonce = 0;
    final yHat = List<Int32List>.generate(
      k,
      (_) => _samplePolyCbd2(r32, nonce++)..also(_ntt),
    );
    final e1 = List<Int32List>.generate(
      k,
      (_) => _samplePolyCbd2(r32, nonce++),
    );
    final e2 = _samplePolyCbd2(r32, nonce);

    final ct = Uint8List(ctSize);
    for (var i = 0; i < k; i++) {
      final u = Int32List(256);
      for (var j = 0; j < k; j++) {
        final aji = _sampleNtt(rho, i, j);
        _multiplyNttsAdd(u, aji, yHat[j]);
      }
      _invNtt(u);
      _polyAdd(u, e1[i]);
      for (var c = 0; c < 256; c++) {
        u[c] = _compress(u[c], 10);
      }
      ct.setRange(i * 320, (i + 1) * 320, _byteEncode(u, 10));
    }

    final v = Int32List(256);
    for (var i = 0; i < k; i++) {
      _multiplyNttsAdd(v, tHat[i], yHat[i]);
    }
    _invNtt(v);
    _polyAdd(v, e2);
    final mu = _byteDecode(m32, 0, 1, false)!;
    for (var c = 0; c < 256; c++) {
      mu[c] = _decompress(mu[c], 1);
    }
    _polyAdd(v, mu);
    for (var c = 0; c < 256; c++) {
      v[c] = _compress(v[c], 4);
    }
    ct.setRange(960, ctSize, _byteEncode(v, 4));
    return ct;
  }

  static Uint8List _kPkeDecrypt(Uint8List dkPke, Uint8List ct) {
    final sHat = List<Int32List>.generate(
      k,
      (i) => _byteDecode(dkPke, i * 384, 12, false)!,
    );
    final uHat = List<Int32List>.generate(k, (i) {
      final u = _byteDecode(ct, i * 320, 10, false)!;
      for (var c = 0; c < 256; c++) {
        u[c] = _decompress(u[c], 10);
      }
      _ntt(u);
      return u;
    });
    final v = _byteDecode(ct, 960, 4, false)!;
    for (var c = 0; c < 256; c++) {
      v[c] = _decompress(v[c], 4);
    }

    final su = Int32List(256);
    for (var i = 0; i < k; i++) {
      _multiplyNttsAdd(su, sHat[i], uHat[i]);
    }
    _invNtt(su);
    _polySub(v, su);
    for (var c = 0; c < 256; c++) {
      v[c] = _compress(v[c], 1);
    }
    return _byteEncode(v, 1);
  }

  static Uint8List generateSeed() => CryptoPrimitives.randomBytes(seedSize);

  static (Uint8List ek, Uint8List dk) keyGenFromSeed(Uint8List seed64) {
    if (seed64.length != seedSize) {
      throw ArgumentError('ML-KEM-768 seed must be 64 bytes');
    }
    final d = Uint8List.sublistView(seed64, 0, 32);
    final z = Uint8List.sublistView(seed64, 32, 64);
    final (ekPke, dkPke) = _kPkeKeyGen(d);
    final hEk = Sha3.sha3_256([ekPke]);
    final dk = Uint8List(dkSize);
    dk.setRange(0, 1152, dkPke);
    dk.setRange(1152, 2336, ekPke);
    dk.setRange(2336, 2368, hEk);
    dk.setRange(2368, 2400, z);
    return (ekPke, dk);
  }

  static bool validateEk(Uint8List? ek) {
    if (ek == null || ek.length != ekSize) return false;
    for (var i = 0; i < k; i++) {
      if (_byteDecode(ek, i * 384, 12, true) == null) return false;
    }
    return true;
  }

  static (Uint8List ss, Uint8List ct)? encaps(Uint8List ek) =>
      encapsDeterministic(ek, CryptoPrimitives.randomBytes(32));

  static (Uint8List ss, Uint8List ct)? encapsDeterministic(
    Uint8List ek,
    Uint8List m32,
  ) {
    if (ek.length != ekSize || m32.length != 32) return null;
    final hEk = Sha3.sha3_256([ek]);
    final kr = Sha3.sha3_512([m32, hEk]);
    final shared = Uint8List.fromList(Uint8List.sublistView(kr, 0, 32));
    final r = Uint8List.sublistView(kr, 32, 64);
    final ct = _kPkeEncrypt(ek, m32, r);
    if (ct == null) return null;
    return (shared, ct);
  }

  static Uint8List decaps(Uint8List dk, Uint8List ct) {
    if (dk.length != dkSize || ct.length != ctSize) {
      throw ArgumentError('Invalid ML-KEM-768 dk or ct size');
    }
    final dkPke = Uint8List.sublistView(dk, 0, 1152);
    final ekPke = Uint8List.sublistView(dk, 1152, 2336);
    final hEk = Uint8List.sublistView(dk, 2336, 2368);
    final z = Uint8List.sublistView(dk, 2368, 2400);

    final mPrime = _kPkeDecrypt(dkPke, ct);
    final krPrime = Sha3.sha3_512([mPrime, hEk]);
    final kPrime = Uint8List.sublistView(krPrime, 0, 32);
    final rPrime = Uint8List.sublistView(krPrime, 32, 64);

    final zc = Uint8List(32 + ctSize);
    zc.setRange(0, 32, z);
    zc.setRange(32, 32 + ctSize, ct);
    final kBar = Sha3.shake256(zc, 32);

    final ctPrime = _kPkeEncrypt(ekPke, mPrime, rPrime);
    var diff = ctPrime == null ? 1 : 0;
    if (ctPrime != null) {
      for (var i = 0; i < ctSize; i++) {
        diff |= ct[i] ^ ctPrime[i];
      }
    }
    final isZero = ((diff | -diff) >>> 31) ^ 1;
    final mask = (0 - isZero) & 0xFF;
    final invMask = (~mask) & 0xFF;
    final out = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      out[i] = ((kPrime[i] & mask) | (kBar[i] & invMask)) & 0xFF;
    }
    return out;
  }
}

extension _AlsoInt32 on Int32List {
  void also(void Function(Int32List) fn) => fn(this);
}
