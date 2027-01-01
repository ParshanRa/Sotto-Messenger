import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'sha.dart';

/// Capability bitmask carried inside Sotto Short ID v2 (`sotto:...`).
class SottoCapFlags {
  static const int lan = 0x01;
  static const int dht = 0x02;
  static const int rendezvous = 0x04;
  static const int bluetooth = 0x08;
  static const int bridge = 0x10;
  static const int defaultAll = lan | dht | rendezvous | bridge;
}

class DecodedSottoIdV2 {
  final int version;
  final int capabilities;
  final String fingerprint20Hex;

  const DecodedSottoIdV2({
    required this.version,
    required this.capabilities,
    required this.fingerprint20Hex,
  });

  bool get supportsLan => (capabilities & SottoCapFlags.lan) != 0;
  bool get supportsDht => (capabilities & SottoCapFlags.dht) != 0;
  bool get supportsRendezvous => (capabilities & SottoCapFlags.rendezvous) != 0;
  bool get supportsBluetooth => (capabilities & SottoCapFlags.bluetooth) != 0;
  bool get supportsBridge => (capabilities & SottoCapFlags.bridge) != 0;
}

class DecodedSottoId {
  final String kind; // direct, bridge, dht, dual, universal, v2
  final String host;
  final int port;
  final String? oneTimeToken;
  final String? peerTag;
  final String? dhtHashHex;
  final String? pubHex;
  final String? keyHashHex;
  final int? capabilities;
  final String? fingerprint20Hex;

  const DecodedSottoId({
    required this.kind,
    required this.host,
    required this.port,
    this.oneTimeToken,
    this.peerTag,
    this.dhtHashHex,
    this.pubHex,
    this.keyHashHex,
    this.capabilities,
    this.fingerprint20Hex,
  });
}

/// Compact Sotto Multi-Path Short Invite ID (`SOT-...` / legacy `OBS-...`):
/// - Full 128-bit one-time burn token (flag 0x20)
/// - 64-bit public-key identity binding (flag 0x80)
/// - 100% byte-for-byte compatible with Android SottoId.kt & Windows SottoId.cs.
class SottoId {
  static const int defaultPort = 48291;
  static const int defaultBridgePort = 48295;
  static const String _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
  static final Uint8List _tagInvKey = Uint8List.fromList(utf8.encode('SOTTO-INV-KEY'));
  static final Uint8List _tagFpV2 = Uint8List.fromList(utf8.encode('SOTTO-ID-FP-V2'));

  /// Computes the 20-byte identity key fingerprint for Sotto Short ID v2.
  /// ML-KEM-768 key is NOT embedded in the ID; when supplied, it is bound into
  /// the 20-byte fingerprint so first-contact PQ key exchange is verified against it.
  static Uint8List computeFingerprint20(
    Uint8List x25519Pub32, {
    Uint8List? pqEk,
  }) {
    if (x25519Pub32.length != 32) {
      throw ArgumentError('x25519Pub32 must be 32 bytes');
    }
    final parts = <Uint8List>[_tagFpV2, x25519Pub32];
    if (pqEk != null && pqEk.isNotEmpty) {
      parts.add(pqEk);
    }
    final h = CryptoPrimitives.sha256Parts(parts);
    return Uint8List.fromList(Uint8List.sublistView(h, 0, 20));
  }

  static bool matchesFingerprint20(
    String expectedFp20Hex,
    Uint8List x25519Pub32, {
    Uint8List? pqEk,
  }) {
    if (expectedFp20Hex.length != 40 || x25519Pub32.length != 32) return false;
    final exp = CryptoPrimitives.fromHex(expectedFp20Hex);
    if (exp.length != 20) return false;
    final gotWithPq = computeFingerprint20(x25519Pub32, pqEk: pqEk);
    if (CryptoPrimitives.constantTimeEquals(gotWithPq, exp)) return true;
    if (pqEk != null && pqEk.isNotEmpty) {
      final gotPubOnly = computeFingerprint20(x25519Pub32);
      return CryptoPrimitives.constantTimeEquals(gotPubOnly, exp);
    }
    return false;
  }

  static int _crc16Ccitt(Uint8List data, int len) {
    var crc = 0xFFFF;
    for (var i = 0; i < len; i++) {
      crc ^= (data[i] & 0xFF) << 8;
      for (var b = 0; b < 8; b++) {
        crc = (crc & 0x8000) != 0
            ? ((crc << 1) ^ 0x1021) & 0xFFFF
            : (crc << 1) & 0xFFFF;
      }
    }
    return crc;
  }

  /// Encodes a Sotto Short ID v2 (`sotto:xxxx-xxxx-...`):
  /// 1 byte version (0x02) + 1 byte capability flags + 20 bytes fingerprint + 2 bytes CRC-16.
  static String encodeV2(
    Uint8List fingerprint20, {
    int capabilities = SottoCapFlags.defaultAll,
  }) {
    if (fingerprint20.length != 20) {
      throw ArgumentError('fingerprint20 must be 20 bytes');
    }
    final pkt = Uint8List(24);
    pkt[0] = 0x02;
    pkt[1] = capabilities & 0xFF;
    pkt.setRange(2, 22, fingerprint20);
    final crc = _crc16Ccitt(pkt, 22);
    pkt[22] = (crc >>> 8) & 0xFF;
    pkt[23] = crc & 0xFF;
    final raw = _base32Encode(pkt).toLowerCase();
    final sb = StringBuffer('sotto:');
    for (var i = 0; i < raw.length; i += 4) {
      if (i > 0) sb.write('-');
      final end = (i + 4 < raw.length) ? i + 4 : raw.length;
      sb.write(raw.substring(i, end));
    }
    return sb.toString();
  }

  /// Decodes a Sotto Short ID v2 (`sotto:xxxx-xxxx-...`).
  /// Throws a descriptive [FormatException] when prefix, length, version, or checksum is invalid.
  static DecodedSottoIdV2 decodeV2(String input) {
    final s = input.trim();
    if (!s.toLowerCase().startsWith('sotto:')) {
      throw const FormatException('Invalid Sotto ID v2: missing "sotto:" prefix.');
    }
    final body = s.substring(6).trim();
    final pkt = _base32Decode(body);
    if (pkt == null || pkt.length != 24) {
      throw const FormatException('Invalid Sotto ID v2: malformed Base32 payload or wrong length.');
    }
    if (pkt[0] != 0x02) {
      throw FormatException('Unsupported Sotto ID v2 version byte: 0x${pkt[0].toRadixString(16)}.');
    }
    final expectedCrc = _crc16Ccitt(pkt, 22);
    final gotCrc = ((pkt[22] & 0xFF) << 8) | (pkt[23] & 0xFF);
    if (expectedCrc != gotCrc) {
      throw const FormatException(
        'Invalid Sotto ID v2 checksum — please verify the ID and try again.',
      );
    }
    final fpHex = CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, 2, 22)));
    return DecodedSottoIdV2(
      version: pkt[0],
      capabilities: pkt[1] & 0xFF,
      fingerprint20Hex: fpHex,
    );
  }

  static DecodedSottoIdV2? tryDecodeV2(String input) {
    try {
      return decodeV2(input);
    } catch (_) {
      return null;
    }
  }

  static final List<int> _decodeMap = _buildDecodeMap();

  static List<int> _buildDecodeMap() {
    final map = List<int>.filled(128, -1);
    for (var i = 0; i < _alphabet.length; i++) {
      final c = _alphabet.codeUnitAt(i);
      map[c] = i;
      if (c >= 65 && c <= 90) map[c + 32] = i;
    }
    map['O'.codeUnitAt(0)] = 0;
    map['o'.codeUnitAt(0)] = 0;
    map['I'.codeUnitAt(0)] = 1;
    map['i'.codeUnitAt(0)] = 1;
    map['L'.codeUnitAt(0)] = 1;
    map['l'.codeUnitAt(0)] = 1;
    return map;
  }

  static Uint8List? computeKeyHash8(Uint8List? pub32) {
    if (pub32 == null || pub32.length != 32) return null;
    final h = CryptoPrimitives.sha256Parts([_tagInvKey, pub32]);
    return Uint8List.fromList(Uint8List.sublistView(h, 0, 8));
  }

  static bool matchesExpectedKey(
    Uint8List? peerPub32,
    String? expectedPubHex,
    String? expectedKeyHashHex,
  ) {
    if (peerPub32 == null || peerPub32.length != 32) return false;
    if (expectedPubHex != null && expectedPubHex.length == 64) {
      final exp = CryptoPrimitives.fromHex(expectedPubHex);
      if (!CryptoPrimitives.constantTimeEquals(peerPub32, exp)) return false;
    }
    if (expectedKeyHashHex != null && expectedKeyHashHex.length == 16) {
      final got = computeKeyHash8(peerPub32);
      final exp = CryptoPrimitives.fromHex(expectedKeyHashHex);
      if (!CryptoPrimitives.constantTimeEquals(got, exp)) return false;
    }
    return true;
  }

  static int _crc8(Uint8List data, int len) {
    var crc = 0;
    for (var i = 0; i < len; i++) {
      crc ^= data[i] & 0xFF;
      for (var b = 0; b < 8; b++) {
        crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) & 0xFF : (crc << 1) & 0xFF;
      }
    }
    return crc;
  }

  static String _base32Encode(Uint8List data) {
    final sb = StringBuffer();
    var buf = 0;
    var bits = 0;
    for (final b in data) {
      buf = (buf << 8) | (b & 0xFF);
      bits += 8;
      while (bits >= 5) {
        bits -= 5;
        sb.write(_alphabet[(buf >>> bits) & 31]);
      }
    }
    if (bits > 0) sb.write(_alphabet[(buf << (5 - bits)) & 31]);
    return sb.toString();
  }

  static Uint8List? _base32Decode(String s) {
    final out = <int>[];
    var buf = 0;
    var bits = 0;
    for (var i = 0; i < s.length; i++) {
      final code = s.codeUnitAt(i);
      if (code == 45 || code == 32 || code == 9 || code == 13 || code == 10) {
        continue;
      }
      if (code >= 128) return null;
      final v = _decodeMap[code];
      if (v < 0) return null;
      buf = (buf << 5) | v;
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        out.add((buf >>> bits) & 0xFF);
      }
    }
    return Uint8List.fromList(out);
  }

  static String _formatId(Uint8List pkt) {
    final raw = _base32Encode(pkt);
    final sb = StringBuffer('SOT');
    for (var i = 0; i < raw.length; i += 4) {
      sb.write('-');
      final end = (i + 4 < raw.length) ? i + 4 : raw.length;
      sb.write(raw.substring(i, end));
    }
    return sb.toString();
  }

  static Uint8List? _parse4Bytes(String? hex) {
    if (hex == null || hex.trim().isEmpty) return null;
    final p = CryptoPrimitives.fromHex(hex);
    return p.length >= 4 ? Uint8List.fromList(Uint8List.sublistView(p, 0, 4)) : null;
  }

  static Uint8List? _parse16Bytes(String? hex) {
    if (hex == null || hex.trim().isEmpty) return null;
    final p = CryptoPrimitives.fromHex(hex);
    return p.length == 16 ? p : null;
  }

  static InternetAddress? _tryParseIp(String host) {
    var c = host.trim();
    if (c.startsWith('[') && c.endsWith(']')) {
      c = c.substring(1, c.length - 1);
    }
    return InternetAddress.tryParse(c);
  }

  static String? encode(
    String host,
    int port,
    String? oneTimeHex, {
    Uint8List? pub32,
  }) {
    final addr = _tryParseIp(host);
    if (addr == null) return null;
    final ipBytes = addr.rawAddress;
    var flags = addr.type == InternetAddressType.IPv6 ? 0x06 : 0x04;
    final hasPort = port > 0 && port != defaultPort;
    if (hasPort) flags |= 0x10;
    final otB = _parse16Bytes(oneTimeHex);
    if (otB != null) flags |= 0x20;
    final kh = computeKeyHash8(pub32);
    if (kh != null) flags |= 0x80;

    final pkt = Uint8List(
      1 +
          ipBytes.length +
          (hasPort ? 2 : 0) +
          (otB != null ? 16 : 0) +
          (kh != null ? 8 : 0) +
          1,
    );
    var p = 0;
    pkt[p++] = flags;
    pkt.setRange(p, p + ipBytes.length, ipBytes);
    p += ipBytes.length;
    if (hasPort) {
      pkt[p++] = (port >>> 8) & 0xFF;
      pkt[p++] = port & 0xFF;
    }
    if (otB != null) {
      pkt.setRange(p, p + 16, otB);
      p += 16;
    }
    if (kh != null) {
      pkt.setRange(p, p + 8, kh);
      p += 8;
    }
    pkt[p] = _crc8(pkt, p);
    return _formatId(pkt);
  }

  static String? encodeBridge(
    String bridgeHost,
    int bridgePort,
    String peerTagHex,
    String? oneTimeHex, {
    Uint8List? pub32,
  }) {
    final h = bridgeHost.trim();
    if (h.isEmpty) return null;
    final tagB = _parse4Bytes(peerTagHex);
    if (tagB == null) return null;
    final bp = bridgePort > 0 ? bridgePort : defaultBridgePort;
    final otB = _parse16Bytes(oneTimeHex);
    final kh = computeKeyHash8(pub32);
    final numIp = _tryParseIp(h);

    if (numIp != null && numIp.type == InternetAddressType.IPv4) {
      var flags = 0x0B;
      if (otB != null) flags |= 0x20;
      if (kh != null) flags |= 0x80;
      final pkt = Uint8List(11 + (otB != null ? 16 : 0) + (kh != null ? 8 : 0) + 1);
      var p = 0;
      pkt[p++] = flags;
      pkt.setRange(p, p + 4, numIp.rawAddress);
      p += 4;
      pkt[p++] = (bp >>> 8) & 0xFF;
      pkt[p++] = bp & 0xFF;
      pkt.setRange(p, p + 4, tagB);
      p += 4;
      if (otB != null) {
        pkt.setRange(p, p + 16, otB);
        p += 16;
      }
      if (kh != null) {
        pkt.setRange(p, p + 8, kh);
        p += 8;
      }
      pkt[p] = _crc8(pkt, p);
      return _formatId(pkt);
    }

    final hostB = ascii.encode(h);
    if (hostB.length > 60) return null;
    var flags = 0x0C;
    if (otB != null) flags |= 0x20;
    if (kh != null) flags |= 0x80;
    final pkt = Uint8List(
      2 + hostB.length + 6 + (otB != null ? 16 : 0) + (kh != null ? 8 : 0) + 1,
    );
    var p = 0;
    pkt[p++] = flags;
    pkt[p++] = hostB.length;
    pkt.setRange(p, p + hostB.length, hostB);
    p += hostB.length;
    pkt[p++] = (bp >>> 8) & 0xFF;
    pkt[p++] = bp & 0xFF;
    pkt.setRange(p, p + 4, tagB);
    p += 4;
    if (otB != null) {
      pkt.setRange(p, p + 16, otB);
      p += 16;
    }
    if (kh != null) {
      pkt.setRange(p, p + 8, kh);
      p += 8;
    }
    pkt[p] = _crc8(pkt, p);
    return _formatId(pkt);
  }

  static String? encodeDht(
    Uint8List dhtHash20,
    String? extIpv4Hint,
    int extPortHint,
    String? oneTimeHex, {
    Uint8List? pub32,
  }) {
    if (dhtHash20.length != 20) return null;
    var flags = 0x0D;
    Uint8List? hintIp;
    if (extIpv4Hint != null && extIpv4Hint.trim().isNotEmpty && extPortHint > 0) {
      final parsed = _tryParseIp(extIpv4Hint);
      if (parsed != null && parsed.type == InternetAddressType.IPv4) {
        hintIp = parsed.rawAddress;
      }
    }
    if (hintIp != null) flags |= 0x10;
    final otB = _parse16Bytes(oneTimeHex);
    if (otB != null) flags |= 0x20;
    final kh = computeKeyHash8(pub32);
    if (kh != null) flags |= 0x80;

    final pkt = Uint8List(
      21 +
          (hintIp != null ? 6 : 0) +
          (otB != null ? 16 : 0) +
          (kh != null ? 8 : 0) +
          1,
    );
    var p = 0;
    pkt[p++] = flags;
    pkt.setRange(p, p + 20, dhtHash20);
    p += 20;
    if (hintIp != null) {
      pkt.setRange(p, p + 4, hintIp);
      p += 4;
      pkt[p++] = (extPortHint >>> 8) & 0xFF;
      pkt[p++] = extPortHint & 0xFF;
    }
    if (otB != null) {
      pkt.setRange(p, p + 16, otB);
      p += 16;
    }
    if (kh != null) {
      pkt.setRange(p, p + 8, kh);
      p += 8;
    }
    pkt[p] = _crc8(pkt, p);
    return _formatId(pkt);
  }

  static String? encodeDualStack(
    String? ipv6Host,
    int port,
    Uint8List dhtHash20,
    String? oneTimeHex, {
    Uint8List? pub32,
  }) {
    if (dhtHash20.length != 20 || ipv6Host == null || ipv6Host.trim().isEmpty) {
      return null;
    }
    final ip = _tryParseIp(ipv6Host);
    if (ip == null || ip.type != InternetAddressType.IPv6) return null;
    final ipB = ip.rawAddress;
    final prt = port > 0 ? port : defaultPort;
    var flags = 0x0E;
    final otB = _parse16Bytes(oneTimeHex);
    if (otB != null) flags |= 0x20;
    final kh = computeKeyHash8(pub32);
    if (kh != null) flags |= 0x80;

    final pkt = Uint8List(39 + (otB != null ? 16 : 0) + (kh != null ? 8 : 0) + 1);
    var p = 0;
    pkt[p++] = flags;
    pkt.setRange(p, p + 16, ipB);
    p += 16;
    pkt[p++] = (prt >>> 8) & 0xFF;
    pkt[p++] = prt & 0xFF;
    pkt.setRange(p, p + 20, dhtHash20);
    p += 20;
    if (otB != null) {
      pkt.setRange(p, p + 16, otB);
      p += 16;
    }
    if (kh != null) {
      pkt.setRange(p, p + 8, kh);
      p += 8;
    }
    pkt[p] = _crc8(pkt, p);
    return _formatId(pkt);
  }

  static String? encodeUniversal(
    Uint8List pub32,
    String? directHost,
    int port,
    String? oneTimeHex,
  ) {
    if (pub32.length != 32) return null;
    var flags = 0x0F;
    final ipObj =
        (directHost != null && directHost.trim().isNotEmpty) ? _tryParseIp(directHost) : null;
    Uint8List? ipB;
    if (ipObj != null) {
      if (ipObj.type == InternetAddressType.IPv4) {
        flags |= 0x10;
        ipB = ipObj.rawAddress;
      } else if (ipObj.type == InternetAddressType.IPv6) {
        flags |= 0x40;
        ipB = ipObj.rawAddress;
      }
    }
    final prt = port > 0 ? port : defaultPort;
    final otB = _parse16Bytes(oneTimeHex);
    if (otB != null) flags |= 0x20;

    final ipExtra = ipB != null ? ipB.length + 2 : 0;
    final pkt = Uint8List(33 + ipExtra + (otB != null ? 16 : 0) + 1);
    var p = 0;
    pkt[p++] = flags;
    pkt.setRange(p, p + 32, pub32);
    p += 32;
    if (ipB != null) {
      pkt.setRange(p, p + ipB.length, ipB);
      p += ipB.length;
      pkt[p++] = (prt >>> 8) & 0xFF;
      pkt[p++] = prt & 0xFF;
    }
    if (otB != null) {
      pkt.setRange(p, p + 16, otB);
      p += 16;
    }
    pkt[p] = _crc8(pkt, p);
    return _formatId(pkt);
  }

  static bool looksLike(String? raw) {
    if (raw == null || raw.trim().isEmpty) return false;
    var s = raw.trim();
    final low = s.toLowerCase();
    if (low.startsWith('sotto://')) {
      s = s.substring(8).trim();
    } else if (low.startsWith('obsidian://')) {
      s = s.substring(11).trim();
    }
    if (s.toLowerCase().startsWith('sotto:')) return true;
    final su = s.toUpperCase();
    return su.startsWith('SOT-') || su.startsWith('OBS-');
  }

  static DecodedSottoId? tryDecode(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    var s = raw.trim();
    final low = s.toLowerCase();
    if (low.startsWith('sotto://')) {
      s = s.substring(8).trim();
    } else if (low.startsWith('obsidian://')) {
      s = s.substring(11).trim();
    }
    if (s.toLowerCase().startsWith('sotto:')) {
      final v2 = tryDecodeV2(s);
      if (v2 == null) return null;
      return DecodedSottoId(
        kind: 'v2',
        host: '',
        port: defaultPort,
        capabilities: v2.capabilities,
        fingerprint20Hex: v2.fingerprint20Hex,
      );
    }
    final su = s.toUpperCase();
    if (!su.startsWith('SOT-') && !su.startsWith('OBS-')) return null;
    final pkt = _base32Decode(s.substring(4));
    if (pkt == null || pkt.length < 6) return null;
    if (_crc8(pkt, pkt.length - 1) != pkt[pkt.length - 1]) return null;

    final flags = pkt[0] & 0xFF;
    final ver = flags & 0x0F;
    final hasFlag10 = (flags & 0x10) != 0;
    final hasOt = (flags & 0x20) != 0;
    final hasKh = (flags & 0x80) != 0;
    final otLen = hasOt ? 16 : 0;
    final khLen = hasKh ? 8 : 0;

    if (ver == 4 || ver == 6) {
      final ipLen = ver == 4 ? 4 : 16;
      final expected = 1 + ipLen + (hasFlag10 ? 2 : 0) + otLen + khLen + 1;
      if (pkt.length != expected) return null;
      var p = 1;
      final ipBytes = Uint8List.fromList(Uint8List.sublistView(pkt, p, p + ipLen));
      p += ipLen;
      final ipStr = InternetAddress.fromRawAddress(ipBytes).address.split('%').first;
      final host = ver == 6 ? '[$ipStr]' : ipStr;
      final port = hasFlag10
          ? (((pkt[p] & 0xFF) << 8) | (pkt[p + 1] & 0xFF))
          : defaultPort;
      if (hasFlag10) p += 2;
      final ot = hasOt
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 16)))
          : null;
      if (hasOt) p += 16;
      final kh = hasKh
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 8)))
          : null;
      return DecodedSottoId(
        kind: 'direct',
        host: host,
        port: port,
        oneTimeToken: ot,
        keyHashHex: kh,
      );
    }

    if (ver == 0x0B) {
      final expected = 1 + 4 + 2 + 4 + otLen + khLen + 1;
      if (pkt.length != expected) return null;
      final ipStr = InternetAddress.fromRawAddress(
        Uint8List.fromList(Uint8List.sublistView(pkt, 1, 5)),
      ).address;
      final bPort = ((pkt[5] & 0xFF) << 8) | (pkt[6] & 0xFF);
      final tag = CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, 7, 11)));
      var p = 11;
      final ot = hasOt
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 16)))
          : null;
      if (hasOt) p += 16;
      final kh = hasKh
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 8)))
          : null;
      return DecodedSottoId(
        kind: 'bridge',
        host: ipStr,
        port: bPort,
        oneTimeToken: ot,
        peerTag: tag,
        keyHashHex: kh,
      );
    }

    if (ver == 0x0C) {
      if (pkt.length < 10) return null;
      final hLen = pkt[1] & 0xFF;
      final expected = 1 + 1 + hLen + 2 + 4 + otLen + khLen + 1;
      if (pkt.length != expected) return null;
      final host = ascii.decode(Uint8List.sublistView(pkt, 2, 2 + hLen));
      var p = 2 + hLen;
      final bPort = ((pkt[p] & 0xFF) << 8) | (pkt[p + 1] & 0xFF);
      p += 2;
      final tag =
          CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 4)));
      p += 4;
      final ot = hasOt
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 16)))
          : null;
      if (hasOt) p += 16;
      final kh = hasKh
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 8)))
          : null;
      return DecodedSottoId(
        kind: 'bridge',
        host: host,
        port: bPort,
        oneTimeToken: ot,
        peerTag: tag,
        keyHashHex: kh,
      );
    }

    if (ver == 0x0D) {
      final expected = 1 + 20 + (hasFlag10 ? 6 : 0) + otLen + khLen + 1;
      if (pkt.length != expected) return null;
      final h20 =
          CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, 1, 21)));
      var p = 21;
      var hintHost = '';
      var hintPort = defaultPort;
      if (hasFlag10) {
        hintHost = InternetAddress.fromRawAddress(
          Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 4)),
        ).address;
        p += 4;
        hintPort = ((pkt[p] & 0xFF) << 8) | (pkt[p + 1] & 0xFF);
        p += 2;
      }
      final ot = hasOt
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 16)))
          : null;
      if (hasOt) p += 16;
      final kh = hasKh
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 8)))
          : null;
      return DecodedSottoId(
        kind: 'dht',
        host: hintHost,
        port: hintPort,
        oneTimeToken: ot,
        dhtHashHex: h20,
        keyHashHex: kh,
      );
    }

    if (ver == 0x0E) {
      final expected = 1 + 16 + 2 + 20 + otLen + khLen + 1;
      if (pkt.length != expected) return null;
      final ipStr = InternetAddress.fromRawAddress(
        Uint8List.fromList(Uint8List.sublistView(pkt, 1, 17)),
      ).address.split('%').first;
      final port = ((pkt[17] & 0xFF) << 8) | (pkt[18] & 0xFF);
      final h20 =
          CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, 19, 39)));
      var p = 39;
      final ot = hasOt
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 16)))
          : null;
      if (hasOt) p += 16;
      final kh = hasKh
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 8)))
          : null;
      return DecodedSottoId(
        kind: 'dual',
        host: '[$ipStr]',
        port: port,
        oneTimeToken: ot,
        dhtHashHex: h20,
        keyHashHex: kh,
      );
    }

    if (ver == 0x0F) {
      final hasV6 = (flags & 0x40) != 0;
      final ipLen = hasFlag10 ? 4 : (hasV6 ? 16 : 0);
      final expected = 1 + 32 + (ipLen > 0 ? ipLen + 2 : 0) + otLen + 1;
      if (pkt.length != expected) return null;
      final pubHex =
          CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, 1, 33)));
      var p = 33;
      var host = '';
      var port = defaultPort;
      if (ipLen > 0) {
        final ipStr = InternetAddress.fromRawAddress(
          Uint8List.fromList(Uint8List.sublistView(pkt, p, p + ipLen)),
        ).address.split('%').first;
        p += ipLen;
        host = ipLen == 16 ? '[$ipStr]' : ipStr;
        port = ((pkt[p] & 0xFF) << 8) | (pkt[p + 1] & 0xFF);
        p += 2;
      }
      final ot = hasOt
          ? CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(pkt, p, p + 16)))
          : null;
      return DecodedSottoId(
        kind: 'universal',
        host: host,
        port: port,
        oneTimeToken: ot,
        pubHex: pubHex,
      );
    }

    return null;
  }
}
