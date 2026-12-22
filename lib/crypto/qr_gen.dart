import 'dart:convert';

/// Zero-dependency native QR Code generator (Byte mode, ECC Level L, Versions 1..8).
/// Identical encoder to Android QrGen.kt and Windows QrGen.cs.
class QrGen {
  static const List<List<int>> _verInfo = [
    [],
    [26, 7, 1, 0],
    [44, 10, 1, 18],
    [70, 15, 1, 22],
    [100, 20, 1, 26],
    [134, 26, 1, 30],
    [172, 18, 2, 34],
    [196, 20, 2, 22],
    [242, 24, 2, 24],
  ];

  static int _gfMul(int x, int y) {
    var z = 0;
    for (var i = 7; i >= 0; i--) {
      z = (z << 1) ^ ((z >>> 7) * 0x11D);
      z ^= ((y >>> i) & 1) * x;
    }
    return z & 0xFF;
  }

  static List<int> _rsDivisor(int deg) {
    final res = List<int>.filled(deg, 0);
    res[deg - 1] = 1;
    var root = 1;
    for (var i = 0; i < deg; i++) {
      for (var j = 0; j < deg; j++) {
        res[j] = _gfMul(res[j], root);
        if (j + 1 < deg) res[j] ^= res[j + 1];
      }
      root = _gfMul(root, 0x02);
    }
    return res;
  }

  static List<int> _rsRemainder(List<int> data, List<int> div) {
    final res = List<int>.filled(div.length, 0);
    for (final b in data) {
      final factor = b ^ res[0];
      for (var i = 0; i < res.length - 1; i++) {
        res[i] = res[i + 1];
      }
      res[res.length - 1] = 0;
      for (var j = 0; j < div.length; j++) {
        res[j] ^= _gfMul(div[j], factor);
      }
    }
    return res;
  }

  static List<List<bool>> encode(String text) {
    final data = utf8.encode(text);
    var ver = 1;
    var dataCap = 0;
    while (ver <= 8) {
      final cap = _verInfo[ver][0] - _verInfo[ver][1] * _verInfo[ver][2];
      if (data.length + 2 <= cap) {
        dataCap = cap;
        break;
      }
      ver++;
    }
    if (ver > 8) {
      throw ArgumentError('QR text exceeds version 8 capacity');
    }

    final bits = <int>[];
    void putBits(int v, int n) {
      for (var i = n - 1; i >= 0; i--) {
        bits.add((v >>> i) & 1);
      }
    }

    putBits(4, 4);
    putBits(data.length, 8);
    for (final b in data) {
      putBits(b & 0xFF, 8);
    }
    final maxBits = dataCap * 8;
    var t = 0;
    while (t < 4 && bits.length < maxBits) {
      bits.add(0);
      t++;
    }
    while (bits.length % 8 != 0) {
      bits.add(0);
    }
    const pad = [0xEC, 0x11];
    var pi = 0;
    while (bits.length < maxBits) {
      putBits(pad[pi & 1], 8);
      pi++;
    }

    final codewords = List<int>.generate(dataCap, (i) {
      var b = 0;
      for (var k = 0; k < 8; k++) {
        b = (b << 1) | bits[i * 8 + k];
      }
      return b;
    });

    final eccLen = _verInfo[ver][1];
    final blocks = _verInfo[ver][2];
    final blockDataLen = dataCap ~/ blocks;
    final rsDiv = _rsDivisor(eccLen);
    final dBlocks = List<List<int>>.generate(
      blocks,
      (b) => codewords.sublist(b * blockDataLen, (b + 1) * blockDataLen),
    );
    final eBlocks = List<List<int>>.generate(
      blocks,
      (b) => _rsRemainder(dBlocks[b], rsDiv),
    );

    final finalBytes = <int>[];
    for (var i = 0; i < blockDataLen; i++) {
      for (var b = 0; b < blocks; b++) {
        finalBytes.add(dBlocks[b][i]);
      }
    }
    for (var i = 0; i < eccLen; i++) {
      for (var b = 0; b < blocks; b++) {
        finalBytes.add(eBlocks[b][i]);
      }
    }

    final sz = ver * 4 + 17;
    final mod = List<List<bool>>.generate(sz, (_) => List<bool>.filled(sz, false));
    final isFn = List<List<bool>>.generate(sz, (_) => List<bool>.filled(sz, false));

    void setFn(int x, int y, bool dark) {
      if (x >= 0 && x < sz && y >= 0 && y < sz) {
        mod[y][x] = dark;
        isFn[y][x] = true;
      }
    }

    void drawFinder(int cx, int cy) {
      for (var dy = -4; dy <= 4; dy++) {
        for (var dx = -4; dx <= 4; dx++) {
          final ax = dx.abs();
          final ay = dy.abs();
          final d = ax > ay ? ax : ay;
          setFn(cx + dx, cy + dy, d != 2 && d != 4);
        }
      }
    }

    drawFinder(3, 3);
    drawFinder(sz - 4, 3);
    drawFinder(3, sz - 4);

    for (var i = 8; i < sz - 8; i++) {
      setFn(i, 6, (i & 1) == 0);
      setFn(6, i, (i & 1) == 0);
    }

    if (ver >= 2) {
      final pos = ver >= 7 ? [6, _verInfo[ver][3], sz - 7] : [6, _verInfo[ver][3]];
      for (final cx in pos) {
        for (final cy in pos) {
          if ((cx == 6 && cy == 6) ||
              (cx == 6 && cy == sz - 7) ||
              (cx == sz - 7 && cy == 6)) {
            continue;
          }
          for (var dy = -2; dy <= 2; dy++) {
            for (var dx = -2; dx <= 2; dx++) {
              final ax = dx.abs();
              final ay = dy.abs();
              setFn(cx + dx, cy + dy, (ax > ay ? ax : ay) != 1);
            }
          }
        }
      }
    }

    for (var i = 0; i <= 8; i++) {
      setFn(8, i, false);
      setFn(i, 8, false);
    }
    for (var i = sz - 8; i < sz; i++) {
      setFn(8, i, false);
      setFn(i, 8, false);
    }
    setFn(8, sz - 8, true);
    if (ver >= 7) {
      var rem = ver;
      for (var i = 0; i < 12; i++) {
        rem = (rem << 1) ^ ((rem >>> 11) * 0x1F25);
      }
      final vbits = (ver << 12) | rem;
      for (var i = 0; i < 18; i++) {
        final d = ((vbits >>> i) & 1) != 0;
        final a = sz - 11 + (i % 3);
        final b = i ~/ 3;
        setFn(a, b, d);
        setFn(b, a, d);
      }
    }

    var bitPos = 0;
    final totalDataBits = finalBytes.length * 8;
    var right = sz - 1;
    while (right >= 1) {
      if (right == 6) right = 5;
      for (var vert = 0; vert < sz; vert++) {
        for (var j = 0; j < 2; j++) {
          final x = right - j;
          final upward = ((right + 1) & 2) == 0;
          final y = upward ? sz - 1 - vert : vert;
          if (isFn[y][x]) continue;
          var dark = false;
          if (bitPos < totalDataBits) {
            dark = ((finalBytes[bitPos >>> 3] >>> (7 - (bitPos & 7))) & 1) != 0;
          }
          bitPos++;
          if (((x + y) & 1) == 0) dark = !dark;
          mod[y][x] = dark;
        }
      }
      right -= 2;
    }

    const fmt = 0x77C4;
    for (var i = 0; i <= 5; i++) {
      mod[i][8] = ((fmt >>> i) & 1) != 0;
    }
    mod[7][8] = ((fmt >>> 6) & 1) != 0;
    mod[8][8] = ((fmt >>> 7) & 1) != 0;
    mod[8][7] = ((fmt >>> 8) & 1) != 0;
    for (var i = 9; i < 15; i++) {
      mod[8][14 - i] = ((fmt >>> i) & 1) != 0;
    }
    for (var i = 0; i < 8; i++) {
      mod[8][sz - 1 - i] = ((fmt >>> i) & 1) != 0;
    }
    for (var i = 8; i < 15; i++) {
      mod[sz - 15 + i][8] = ((fmt >>> i) & 1) != 0;
    }
    mod[sz - 8][8] = true;
    return mod;
  }
}
