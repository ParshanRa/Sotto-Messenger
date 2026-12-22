import 'dart:convert';
import 'dart:typed_data';
import 'sha.dart';

/// Pure-Dart radix-2^16 (TweetNaCl-style) RFC 7748 X25519 key agreement.
/// 100% byte-for-byte compatible with Android X25519.kt and Windows X25519.cs.
class X25519 {
  static final Uint8List _base = Uint8List(32)..[0] = 9;
  static final Int64List _k121665 = Int64List(16)
    ..[0] = 0xDB41
    ..[1] = 1;

  static void _car25519(Int64List o) {
    for (var i = 0; i < 16; i++) {
      o[i] += 1 << 16;
      final c = o[i] >> 16;
      final nextIdx = i < 15 ? i + 1 : 0;
      final carryMul = i == 15 ? 38 : 1;
      o[nextIdx] += (c - 1) * carryMul;
      o[i] -= c << 16;
    }
  }

  static void _sel25519(Int64List p, Int64List q, int b) {
    final c = ~(b - 1);
    for (var i = 0; i < 16; i++) {
      final t = c & (p[i] ^ q[i]);
      p[i] ^= t;
      q[i] ^= t;
    }
  }

  static void _pack25519(Uint8List o, Int64List n) {
    final m = Int64List(16);
    final t = Int64List.fromList(n);
    _car25519(t);
    _car25519(t);
    _car25519(t);
    for (var j = 0; j < 2; j++) {
      m[0] = t[0] - 0xffed;
      for (var i = 1; i < 15; i++) {
        m[i] = t[i] - 0xffff - ((m[i - 1] >> 16) & 1);
        m[i - 1] &= 0xffff;
      }
      m[15] = t[15] - 0x7fff - ((m[14] >> 16) & 1);
      final b = (m[15] >> 16) & 1;
      m[14] &= 0xffff;
      _sel25519(t, m, 1 - b);
    }
    for (var i = 0; i < 16; i++) {
      o[2 * i] = t[i] & 0xff;
      o[2 * i + 1] = (t[i] >> 8) & 0xff;
    }
  }

  static void _unpack25519(Int64List o, Uint8List n) {
    for (var i = 0; i < 16; i++) {
      o[i] = (n[2 * i] & 0xff) + ((n[2 * i + 1] & 0xff) << 8);
    }
    o[15] &= 0x7fff;
  }

  static void _a(Int64List o, Int64List a, Int64List b) {
    for (var i = 0; i < 16; i++) {
      o[i] = a[i] + b[i];
    }
  }

  static void _z(Int64List o, Int64List a, Int64List b) {
    for (var i = 0; i < 16; i++) {
      o[i] = a[i] - b[i];
    }
  }

  static void _m(Int64List o, Int64List a, Int64List b) {
    final t = Int64List(31);
    for (var i = 0; i < 16; i++) {
      for (var j = 0; j < 16; j++) {
        t[i + j] += a[i] * b[j];
      }
    }
    for (var i = 0; i < 15; i++) {
      t[i] += 38 * t[i + 16];
    }
    for (var i = 0; i < 16; i++) {
      o[i] = t[i];
    }
    _car25519(o);
    _car25519(o);
  }

  static void _s(Int64List o, Int64List a) => _m(o, a, a);

  static void _inv25519(Int64List o, Int64List inp) {
    final c = Int64List.fromList(inp);
    for (var a = 253; a >= 0; a--) {
      _s(c, c);
      if (a != 2 && a != 4) _m(c, c, inp);
    }
    for (var i = 0; i < 16; i++) {
      o[i] = c[i];
    }
  }

  static Uint8List scalarMult(Uint8List scalar, Uint8List point) {
    if (scalar.length != 32 || point.length != 32) {
      throw ArgumentError('X25519 scalar and point must be 32 bytes');
    }
    final z = Uint8List.fromList(scalar);
    z[0] &= 248;
    z[31] = (z[31] & 127) | 64;

    final x = Int64List(16);
    final aArr = Int64List(16);
    final bArr = Int64List(16);
    final cArr = Int64List(16);
    final dArr = Int64List(16);
    final eArr = Int64List(16);
    final fArr = Int64List(16);

    _unpack25519(x, point);
    for (var i = 0; i < 16; i++) {
      bArr[i] = x[i];
    }
    aArr[0] = 1;
    dArr[0] = 1;

    for (var i = 254; i >= 0; i--) {
      final r = (z[i >> 3] >> (i & 7)) & 1;
      _sel25519(aArr, bArr, r);
      _sel25519(cArr, dArr, r);
      _a(eArr, aArr, cArr);
      _z(aArr, aArr, cArr);
      _a(cArr, bArr, dArr);
      _z(bArr, bArr, dArr);
      _s(dArr, eArr);
      _s(fArr, aArr);
      _m(aArr, cArr, aArr);
      _m(cArr, bArr, eArr);
      _a(eArr, aArr, cArr);
      _z(aArr, aArr, cArr);
      _s(bArr, aArr);
      _z(cArr, dArr, fArr);
      _m(aArr, cArr, _k121665);
      _a(aArr, aArr, dArr);
      _m(cArr, cArr, aArr);
      _m(aArr, dArr, fArr);
      _m(dArr, bArr, x);
      _s(bArr, eArr);
      _sel25519(aArr, bArr, r);
      _sel25519(cArr, dArr, r);
    }

    _inv25519(cArr, cArr);
    _m(aArr, aArr, cArr);
    final q = Uint8List(32);
    _pack25519(q, aArr);
    return q;
  }

  static (Uint8List priv, Uint8List pub) generateKeyPair() {
    final priv = CryptoPrimitives.randomBytes(32);
    final pub = scalarMult(priv, _base);
    return (priv, pub);
  }

  static Uint8List publicFromPrivate(Uint8List priv) => scalarMult(priv, _base);

  static Uint8List sharedSecret(Uint8List priv, Uint8List peerPub) {
    final shared = scalarMult(priv, peerPub);
    var acc = 0;
    for (final b in shared) {
      acc |= b;
    }
    if (acc == 0) {
      throw StateError('Invalid X25519 public key (low-order point)');
    }
    return shared;
  }
}

class _EdPt {
  final BigInt x;
  final BigInt y;
  final BigInt z;
  final BigInt t;
  const _EdPt(this.x, this.y, this.z, this.t);
}

/// XEd25519 proof-of-possession signatures bound to X25519 identity keys.
/// 100% byte-for-byte compatible with Android XEd25519 and Windows XEd25519.
class XEd25519 {
  static final BigInt _p = (BigInt.one << 255) - BigInt.from(19);
  static final BigInt _l = (BigInt.one << 252) +
      BigInt.parse('27742317777372353535851937790883648493');
  static final BigInt _d =
      _mod(BigInt.from(-121665) * _modInv(BigInt.from(121666)));
  static final BigInt _sqrtM1 =
      BigInt.from(2).modPow((_p - BigInt.one) ~/ BigInt.from(4), _p);
  static final BigInt _by = _mod(BigInt.from(4) * _modInv(BigInt.from(5)));
  static final BigInt _bx = _recoverX(_by, 0)!;
  static final Uint8List _sigDomain =
      Uint8List.fromList(utf8.encode('SOTTO-XED25519-V1'));

  static BigInt _mod(BigInt a) {
    final r = a % _p;
    return r.isNegative ? r + _p : r;
  }

  static BigInt _modL(BigInt a) {
    final r = a % _l;
    return r.isNegative ? r + _l : r;
  }

  static BigInt _modInv(BigInt a) => _mod(a).modPow(_p - BigInt.two, _p);

  static BigInt? _recoverX(BigInt y, int sign) {
    final y2 = _mod(y * y);
    final u = _mod(y2 - BigInt.one);
    final v = _mod(_d * y2 + BigInt.one);
    final x2 = _mod(u * _modInv(v));
    var x = x2.modPow((_p + BigInt.from(3)) ~/ BigInt.from(8), _p);
    if (_mod(x * x - x2) != BigInt.zero) x = _mod(x * _sqrtM1);
    if (_mod(x * x - x2) != BigInt.zero) return null;
    final isOdd = x.isOdd ? 1 : 0;
    if (isOdd != (sign & 1)) x = _mod(_p - x);
    return x;
  }

  static _EdPt _neutral() => _EdPt(BigInt.zero, BigInt.one, BigInt.one, BigInt.zero);
  static _EdPt _basePt() => _EdPt(_bx, _by, BigInt.one, _mod(_bx * _by));

  static _EdPt _add(_EdPt p, _EdPt q) {
    final a = _mod((p.y - p.x) * (q.y - q.x));
    final b = _mod((p.y + p.x) * (q.y + q.x));
    final c = _mod(BigInt.two * p.t * q.t * _d);
    final d = _mod(BigInt.two * p.z * q.z);
    final e = _mod(b - a);
    final f = _mod(d - c);
    final g = _mod(d + c);
    final h = _mod(b + a);
    return _EdPt(_mod(e * f), _mod(g * h), _mod(f * g), _mod(e * h));
  }

  static _EdPt _scalarMul(_EdPt p, BigInt s) {
    var r = _neutral();
    var cur = p;
    var k = _modL(s);
    while (k > BigInt.zero) {
      if (k.isOdd) r = _add(r, cur);
      cur = _add(cur, cur);
      k >>= 1;
    }
    return r;
  }

  static BigInt _leToBig(Uint8List u8) {
    var r = BigInt.zero;
    for (var i = u8.length - 1; i >= 0; i--) {
      r = (r << 8) | BigInt.from(u8[i]);
    }
    return r;
  }

  static Uint8List _bigToLe32(BigInt n) {
    var v = n;
    final out = Uint8List(32);
    for (var i = 0; i < 32 && v > BigInt.zero; i++) {
      out[i] = (v & BigInt.from(0xFF)).toInt();
      v >>= 8;
    }
    return out;
  }

  static Uint8List _encodePt(_EdPt p) {
    final zi = _modInv(p.z);
    final x = _mod(p.x * zi);
    final y = _mod(p.y * zi);
    final out = _bigToLe32(y);
    if (x.isOdd) out[31] |= 0x80;
    return out;
  }

  static _EdPt? _decodePt(Uint8List b) {
    if (b.length != 32) return null;
    final sign = (b[31] >>> 7) & 1;
    final copy = Uint8List.fromList(b);
    copy[31] &= 0x7F;
    final y = _leToBig(copy);
    if (y >= _p) return null;
    final x = _recoverX(y, sign);
    if (x == null) return null;
    return _EdPt(x, y, BigInt.one, _mod(x * y));
  }

  static Uint8List _montgomeryToEdwardsPub(Uint8List x25519Pub) {
    final uBytes = Uint8List.fromList(x25519Pub);
    uBytes[31] &= 0x7F;
    final u = _mod(_leToBig(uBytes));
    final y = _mod((u - BigInt.one) * _modInv(u + BigInt.one));
    final aBytes = _bigToLe32(y);
    aBytes[31] &= 0x7F;
    return aBytes;
  }

  static Uint8List sign(Uint8List x25519Priv, Uint8List msg) {
    final clamped = Uint8List.fromList(x25519Priv);
    clamped[0] &= 248;
    clamped[31] = (clamped[31] & 127) | 64;
    var a = _modL(_leToBig(clamped));
    final aPt = _scalarMul(_basePt(), a);
    final aEnc = _encodePt(aPt);
    if ((aEnc[31] & 0x80) != 0) {
      a = _modL(_l - a);
      aEnc[31] &= 0x7F;
    }
    final rnd = CryptoPrimitives.randomBytes(32);
    final r = _modL(_leToBig(
        CryptoPrimitives.sha512Parts([_sigDomain, _bigToLe32(a), msg, rnd])));
    final rEnc = _encodePt(_scalarMul(_basePt(), r));
    final h = _modL(_leToBig(
        CryptoPrimitives.sha512Parts([_sigDomain, rEnc, aEnc, msg])));
    final s = _modL(r + h * a);
    final sig = Uint8List(64);
    sig.setRange(0, 32, rEnc);
    sig.setRange(32, 64, _bigToLe32(s));
    return sig;
  }

  static bool verify(Uint8List x25519Pub, Uint8List msg, Uint8List sig64) {
    if (x25519Pub.length != 32 || sig64.length != 64) return false;
    try {
      final aEnc = _montgomeryToEdwardsPub(x25519Pub);
      final aPt = _decodePt(aEnc);
      if (aPt == null) return false;
      final rEnc = Uint8List.sublistView(sig64, 0, 32);
      final sBytes = Uint8List.sublistView(sig64, 32, 64);
      final rPt = _decodePt(rEnc);
      if (rPt == null) return false;
      final s = _leToBig(sBytes);
      if (s >= _l) return false;
      final h = _modL(_leToBig(
          CryptoPrimitives.sha512Parts([_sigDomain, rEnc, aEnc, msg])));
      final lhs = _scalarMul(_basePt(), s);
      final rhs = _add(rPt, _scalarMul(aPt, h));
      return CryptoPrimitives.constantTimeEquals(_encodePt(lhs), _encodePt(rhs));
    } catch (_) {
      return false;
    }
  }
}
