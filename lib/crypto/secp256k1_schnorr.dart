import 'dart:convert';
import 'dart:typed_data';
import 'sha.dart';

class _SecpPt {
  final BigInt x;
  final BigInt y;
  final bool inf;
  const _SecpPt(this.x, this.y, [this.inf = false]);
}

/// Pure-Dart secp256k1 + BIP-340 Schnorr ephemeral signer for blind relay events.
/// 100% compatible with Android BlindRelay.kt & Windows BlindRelay.cs.
class Secp256k1Schnorr {
  static final BigInt _p = BigInt.parse(
    'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F',
    radix: 16,
  );
  static final BigInt _n = BigInt.parse(
    'FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141',
    radix: 16,
  );
  static final BigInt _gx = BigInt.parse(
    '79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798',
    radix: 16,
  );
  static final BigInt _gy = BigInt.parse(
    '483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8',
    radix: 16,
  );
  static final _SecpPt _inf = _SecpPt(BigInt.zero, BigInt.zero, true);

  static BigInt _mod(BigInt v, BigInt m) {
    final r = v % m;
    return r.isNegative ? r + m : r;
  }

  static BigInt _bytesToBig(Uint8List bytes) {
    var r = BigInt.zero;
    for (final b in bytes) {
      r = (r << 8) | BigInt.from(b);
    }
    return r;
  }

  static Uint8List _toBe32(BigInt v) {
    var x = v;
    final out = Uint8List(32);
    for (var i = 31; i >= 0 && x > BigInt.zero; i--) {
      out[i] = (x & BigInt.from(0xFF)).toInt();
      x >>= 8;
    }
    return out;
  }

  static _SecpPt _double(_SecpPt a) {
    if (a.inf || a.y == BigInt.zero) return _inf;
    final lam = _mod(
      BigInt.from(3) * a.x * a.x * (BigInt.two * a.y).modInverse(_p),
      _p,
    );
    final xr = _mod(lam * lam - BigInt.two * a.x, _p);
    final yr = _mod(lam * (a.x - xr) - a.y, _p);
    return _SecpPt(xr, yr);
  }

  static _SecpPt _add(_SecpPt a, _SecpPt b) {
    if (a.inf) return b;
    if (b.inf) return a;
    if (a.x == b.x) return a.y == b.y ? _double(a) : _inf;
    final lam = _mod((b.y - a.y) * _mod(b.x - a.x, _p).modInverse(_p), _p);
    final xr = _mod(lam * lam - a.x - b.x, _p);
    final yr = _mod(lam * (a.x - xr) - a.y, _p);
    return _SecpPt(xr, yr);
  }

  static _SecpPt _mulG(BigInt k) {
    var r = _inf;
    var add = _SecpPt(_gx, _gy);
    final kb = _toBe32(_mod(k, _n));
    for (var i = 31; i >= 0; i--) {
      final b = kb[i];
      for (var bit = 0; bit < 8; bit++) {
        if ((b & (1 << bit)) != 0) r = _add(r, add);
        add = _double(add);
      }
    }
    return r;
  }

  static Uint8List _taggedHash(String tag, Uint8List msg) {
    final th = CryptoPrimitives.sha256(Uint8List.fromList(ascii.encode(tag)));
    return CryptoPrimitives.sha256Parts([th, th, msg]);
  }

  static Uint8List getPublicKeyX(Uint8List sk32) {
    var d = _mod(_bytesToBig(sk32), _n);
    if (d == BigInt.zero) d = BigInt.one;
    return _toBe32(_mulG(d).x);
  }

  static Uint8List signBip340(Uint8List sk32, Uint8List msg32) {
    var d0 = _mod(_bytesToBig(sk32), _n);
    if (d0 == BigInt.zero) d0 = BigInt.one;
    final ppt = _mulG(d0);
    final d = ppt.y.isEven ? d0 : _n - d0;
    final px = _toBe32(ppt.x);

    final hAux = _taggedHash('BIP0340/aux', CryptoPrimitives.randomBytes(32));
    final dBytes = _toBe32(d);
    final t = Uint8List(32);
    for (var i = 0; i < 32; i++) {
      t[i] = dBytes[i] ^ hAux[i];
    }

    var k0 = _mod(
      _bytesToBig(_taggedHash('BIP0340/nonce', CryptoPrimitives.concat([t, px, msg32]))),
      _n,
    );
    if (k0 == BigInt.zero) k0 = BigInt.one;

    final rpt = _mulG(k0);
    final k = rpt.y.isEven ? k0 : _n - k0;
    final rx = _toBe32(rpt.x);

    final e = _mod(
      _bytesToBig(
        _taggedHash('BIP0340/challenge', CryptoPrimitives.concat([rx, px, msg32])),
      ),
      _n,
    );
    final s = _mod(k + e * d, _n);

    final sig = Uint8List(64);
    sig.setRange(0, 32, rx);
    sig.setRange(32, 64, _toBe32(s));
    return sig;
  }
}
