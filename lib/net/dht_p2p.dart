import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import '../crypto/pc3_engine.dart';
import '../crypto/sha.dart';
import '../crypto/x25519.dart';
import 'direct_net.dart';

class _DhtNodeInfo {
  Uint8List? id20;
  final InternetAddress address;
  final int port;
  _DhtNodeInfo(this.id20, this.address, this.port);
  String get key => '${address.address}:$port';
}

class _PinnedTunnel {
  final RawDatagramSocket socket;
  final InternetAddress address;
  final int port;
  int lastActiveMs;
  _PinnedTunnel(this.socket, this.address, this.port, this.lastActiveMs);
}

class _AnnounceJob {
  final Uint8List hash20;
  final int explicitPort;
  _AnnounceJob(this.hash20, this.explicitPort);
}

class _SwarmEntry {
  final InternetAddress address;
  final int port;
  final int expiresMs;
  _SwarmEntry(this.address, this.port, this.expiresMs);
  String get key => '${address.address}:$port';
}

class _ReassemblyBuf {
  final int frameKind;
  final int total;
  final int createdMs;
  final List<Uint8List?> chunks;
  int received = 0;

  _ReassemblyBuf(this.frameKind, this.total, this.createdMs)
      : chunks = List<Uint8List?>.filled(total, null);
}

class UdpEndpoint {
  final InternetAddress address;
  final int port;
  const UdpEndpoint(this.address, this.port);

  String get key => '${address.address}:$port';

  @override
  bool operator ==(Object other) =>
      other is UdpEndpoint &&
      other.address.address == address.address &&
      other.port == port;

  @override
  int get hashCode => Object.hash(address.address, port);

  @override
  String toString() => key;
}

/// Full Sotto Survival P2P Engine (pure Dart — 100% wire-compatible with Android DhtP2p.kt & Windows DhtP2p.cs):
/// 1) Iterative Kademlia XOR-Closest DHT (Mainline BEP-5 + Self-Healing Sotto DHT Responder)
/// 2) 14-bit PoW node IDs, per-IP & /24 subnet caps, rate limiting, and /24 quorum voting
/// 3) XEd25519-signed short-lived presence records
/// 4) Simultaneous Bidirectional UDP Hole Punching + Birthday-Paradox Multi-Socket Punching
/// 5) Reliable chunked OBSU UDP framing (0x01..0x06), Knock-Box watcher, and Peer Gossip
class DhtP2p {
  static final Uint8List obsuMagic = Uint8List.fromList(ascii.encode('OBSU'));
  static const int pktPunch = 0x01;
  static const int pktPunchAck = 0x02;
  static const int pktDataChunk = 0x03;
  static const int pktDataAck = 0x04;
  static const int pktVoice = 0x05;
  static const int pktGossip = 0x06;
  static const int _maxChunkPayload = 1050;

  static const int powZeroBits = 14;
  static final Uint8List _tagPow = Uint8List.fromList(ascii.encode('SOTTO-DHT-POW-V1:'));
  static final Uint8List _tagPresence = Uint8List.fromList(ascii.encode('SOTTO-PRESENCE-V1:'));
  static final Uint8List volunteerRelayHash =
      CryptoPrimitives.sha1(Uint8List.fromList(ascii.encode('OBS-VOLUNTEER-RELAY-V1')));

  static const List<(String host, int port)> _bootstrapHosts = [
    ('router.bittorrent.com', 6881),
    ('dht.transmissionbt.com', 6881),
    ('router.utorrent.com', 6881),
    ('dht.aelitis.com', 6881),
  ];

  static const List<int> _sprayPortDeltas = [
    0, 1, -1, 2, -2, 3, -3, 4, -4, 5, 6, 7, 8, 10, 12, 16, -6, -8,
  ];

  static bool verifyPowNodeId(Uint8List? id20) {
    if (id20 == null || id20.length != 20) return false;
    final h = CryptoPrimitives.sha256Parts([_tagPow, id20]);
    const fullBytes = powZeroBits ~/ 8;
    const remBits = powZeroBits % 8;
    for (var i = 0; i < fullBytes; i++) {
      if (h[i] != 0) return false;
    }
    if (remBits > 0 && (h[fullBytes] >>> (8 - remBits)) != 0) return false;
    return true;
  }

  static Uint8List generatePowNodeId() {
    final cand = CryptoPrimitives.randomBytes(20);
    for (var attempt = 0; attempt < 200000; attempt++) {
      cand[16] = attempt & 0xFF;
      cand[17] = (attempt >>> 8) & 0xFF;
      cand[18] = (attempt >>> 16) & 0xFF;
      if (verifyPowNodeId(cand)) return cand;
    }
    return cand;
  }

  static Uint8List computePeerDhtHash(Uint8List pubKey) {
    final dayEpoch = DateTime.now().millisecondsSinceEpoch ~/ 86400000;
    final prefix = Uint8List.fromList(ascii.encode('SOTTO-DHT-V2:$dayEpoch:'));
    return CryptoPrimitives.sha1Parts([prefix, pubKey]);
  }

  static Uint8List computeKnockHash(Uint8List peerHash20) {
    final prefix = Uint8List.fromList(ascii.encode('OBS-KNOCK-V1:'));
    return CryptoPrimitives.sha1Parts([prefix, peerHash20]);
  }

  static String buildSignedPresenceRecord(
    Identity me,
    String ip,
    int port, {
    int ttlSec = 900,
  }) {
    final clampedTtl = ttlSec.clamp(60, 900);
    final exp = (DateTime.now().millisecondsSinceEpoch ~/ 1000) + clampedTtl;
    final pubHex = Pc3Engine.toHex(me.pubKey);
    final body = '$pubHex|$ip|$port|$exp';
    final sig = XEd25519.sign(
      me.privKey,
      CryptoPrimitives.sha256Parts([
        _tagPresence,
        Uint8List.fromList(utf8.encode(body)),
      ]),
    );
    return '$body|${Pc3Engine.toHex(sig)}';
  }

  static ({String pubHex, String ip, int port})? verifySignedPresenceRecord(
    String record,
  ) {
    final parts = record.split('|');
    if (parts.length != 5) return null;
    final port = int.tryParse(parts[2]);
    final exp = int.tryParse(parts[3]);
    if (port == null || exp == null) return null;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    if (exp < now || exp > now + 1200) return null;
    final pub = Pc3Engine.fromHex(parts[0]);
    final sig = Pc3Engine.fromHex(parts[4]);
    if (pub.length != 32 || sig.length != 64) return null;
    final body = '${parts[0]}|${parts[1]}|${parts[2]}|${parts[3]}';
    final ok = XEd25519.verify(
      pub,
      CryptoPrimitives.sha256Parts([
        _tagPresence,
        Uint8List.fromList(utf8.encode(body)),
      ]),
      sig,
    );
    if (!ok) return null;
    return (pubHex: parts[0], ip: parts[1], port: port);
  }

  static int _compareXorDistance(Uint8List? a, Uint8List? b, Uint8List target) {
    if (a == null && b == null) return 0;
    if (a == null) return 1;
    if (b == null) return -1;
    final len = min(min(20, a.length), min(b.length, target.length));
    for (var i = 0; i < len; i++) {
      final da = (a[i] ^ target[i]) & 0xFF;
      final db = (b[i] ^ target[i]) & 0xFF;
      if (da != db) return da < db ? -1 : 1;
    }
    return 0;
  }

  RawDatagramSocket? _udp;
  bool _running = false;
  bool dhtEnabled = true;
  bool backgroundMode = false;
  bool _volunteerRelayEnabled = false;
  int _volunteerTcpPort = 0;
  int _knockBoostUntilMs = 0;

  int localUdpPort = 0;
  String externalIp = '';
  int externalPort = 0;
  bool isSymmetricNat = false;
  String natTypeLabel = 'Checking NAT...';
  int punchesFired = 0;

  Uint8List _nodeId = generatePowNodeId();
  Uint8List? _myHash20;
  Uint8List? _myKnockHash20;
  final Uint8List _myTag8 = Uint8List(8);
  int _txSeq = 0;
  int _msgSeq = 0;
  Identity? _myIdentity;

  final Map<String, _DhtNodeInfo> _dhtNodes = {};
  final Map<String, UdpEndpoint> _sottoPeers = {};
  final Map<String, List<UdpEndpoint>> _foundPeers = {};
  final Map<String, Map<UdpEndpoint, Set<String>>> _foundPeerVotes = {};
  final Map<String, _AnnounceJob> _pendingAnnounces = {};
  final Map<String, List<_SwarmEntry>> _hostedSwarm = {};
  final Map<String, int> _recentPunched = {};
  final Map<String, int> _extPortsByNode = {};
  final Map<String, int> _subnetCounts = {};
  final Map<String, int> _ipNodeCounts = {};
  final Map<String, List<int>> _dhtRateByIp = {};

  final Map<String, Completer<void>> _chunkAcks = {};
  final Map<String, _ReassemblyBuf> _rxBuffers = {};
  final Map<String, UdpEndpoint> _livePunchByIp = {};
  final Map<String, _PinnedTunnel> _pinnedTunnels = {};

  Timer? _maintTimer;
  Timer? _knockTimer;
  bool _knockLoopRunning = false;

  void Function(UdpEndpoint remote, int frameKind, Uint8List payload)? onFrameReceived;
  void Function(UdpEndpoint remote, Uint8List payload)? onVoiceReceived;
  void Function(UdpEndpoint remote)? onKnockDetected;
  void Function(String msg)? onLog;
  void Function()? onStatusChanged;

  int get dhtNodeCount => _dhtNodes.length;
  int get sottoSwarmCount => _sottoPeers.length;
  bool get isRunning => _running;

  void _log(String msg) => onLog?.call('[DHT] $msg');

  void setIdentity(Identity? me) {
    _myIdentity = me;
    if (me != null) updateIdentity(me.pubKey);
  }

  void updateIdentity(Uint8List myPubKey) {
    if (myPubKey.length == 32) {
      final h = computePeerDhtHash(myPubKey);
      _myHash20 = h;
      _myKnockHash20 = computeKnockHash(h);
      _myTag8.setRange(0, 8, Uint8List.sublistView(myPubKey, 0, 8));
    }
  }

  Future<void> start({
    int preferredPort = 0,
    Uint8List? myPubKey,
    bool enableDht = true,
  }) async {
    if (_running) return;
    _running = true;
    dhtEnabled = enableDht;
    if (!verifyPowNodeId(_nodeId)) _nodeId = generatePowNodeId();
    if (myPubKey != null) updateIdentity(myPubKey);

    RawDatagramSocket sock;
    try {
      sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        preferredPort > 1024 ? preferredPort : 0,
      );
    } catch (_) {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
    }
    _udp = sock;
    localUdpPort = sock.port;
    _log('UDP socket bound on port $localUdpPort (dhtEnabled=$dhtEnabled)');

    sock.listen(
      (event) {
        if (event != RawSocketEvent.read) return;
        Datagram? dg;
        while ((dg = sock.receive()) != null) {
          _onDatagram(sock, dg!, false);
        }
      },
      onError: (_) {},
    );

    if (dhtEnabled) {
      unawaited(bootstrapDht());
    }
    _maintTimer = Timer.periodic(
      Duration(seconds: backgroundMode ? 240 : 45),
      (_) {
        if (!_running || !dhtEnabled) return;
        if (dhtNodeCount < 16) unawaited(bootstrapDht());
        final h = _myHash20;
        if (h != null) unawaited(announceHash(h));
        if (_volunteerRelayEnabled && _volunteerTcpPort > 0) {
          unawaited(announceHash(volunteerRelayHash, explicitPort: _volunteerTcpPort));
        }
        _pruneHostedSwarm();
        _pruneRxBuffers();
      },
    );
    _scheduleKnockLoop();
  }

  void setVolunteerRelay(bool enabled, int tcpListenPort) {
    _volunteerRelayEnabled = enabled;
    _volunteerTcpPort = tcpListenPort;
    if (enabled && tcpListenPort > 0 && dhtEnabled && _running) {
      unawaited(announceHash(volunteerRelayHash, explicitPort: tcpListenPort));
    }
  }

  void boostKnockWatch({int durationSec = 45}) {
    final until = DateTime.now().millisecondsSinceEpoch + durationSec * 1000;
    if (until > _knockBoostUntilMs) _knockBoostUntilMs = until;
  }

  void seedKnownPeers(List<String> ipPorts) {
    for (final raw in ipPorts) {
      try {
        final s = raw.trim();
        final col = s.lastIndexOf(':');
        if (col <= 0) continue;
        final host = s.substring(0, col).replaceAll('[', '').replaceAll(']', '');
        final port = int.tryParse(s.substring(col + 1));
        if (port == null || port < 1 || port > 65535) continue;
        final addr = InternetAddress.tryParse(host);
        if (addr == null || addr.type != InternetAddressType.IPv4) continue;
        final ep = UdpEndpoint(addr, port);
        tryAddDhtNode(null, ep, true);
        if (_running && dhtEnabled) {
          _sendDhtFindNode(ep, _myHash20 ?? _nodeId);
          sendGossipPacket(ep);
        }
      } catch (_) {}
    }
  }

  List<String> exportPeerCache({int maxCount = 64}) {
    final out = <String>[];
    for (final k in _sottoPeers.keys) {
      if (out.length >= maxCount) break;
      out.add(k);
    }
    for (final k in _dhtNodes.keys) {
      if (out.length >= maxCount) break;
      if (!out.contains(k)) out.add(k);
    }
    return out;
  }

  bool _allowDhtPacketFrom(String ip) {
    final nowMin = DateTime.now().millisecondsSinceEpoch ~/ 60000;
    if (_dhtRateByIp.length > 512) _dhtRateByIp.clear();
    final st = _dhtRateByIp[ip];
    if (st == null || st[0] != nowMin) {
      _dhtRateByIp[ip] = [nowMin, 1];
      return true;
    }
    if (st[1] >= 30) return false;
    st[1]++;
    return true;
  }

  bool tryAddDhtNode(Uint8List? id20, UdpEndpoint ep, bool isSotto) {
    if (ep.address.type != InternetAddressType.IPv4 || ep.port <= 0) return false;
    // Enforce 14-bit Sotto PoW on Sotto peers announcing/querying our swarm;
    // public Mainline BEP-5 DHT routers use standard BitTorrent node IDs.
    if (isSotto && id20 != null && !verifyPowNodeId(id20)) return false;
    final ip = ep.address.address;
    final k = ep.key;
    final parts = ip.split('.');
    final subnet24 = parts.length == 4 ? '${parts[0]}.${parts[1]}.${parts[2]}' : ip;

    if (isSotto && _sottoPeers.length < 140) _sottoPeers[k] = ep;
    final existing = _dhtNodes[k];
    if (existing != null) {
      if (existing.id20 == null && id20 != null && id20.length == 20) {
        existing.id20 = id20;
      }
      return true;
    }
    if (_dhtNodes.length < 450) {
      final ic = _ipNodeCounts[ip] ?? 0;
      if (ic >= 1) return false;
      final sc = _subnetCounts[subnet24] ?? 0;
      if (sc >= 4) return false;
      _ipNodeCounts[ip] = ic + 1;
      _subnetCounts[subnet24] = sc + 1;
      _dhtNodes[k] = _DhtNodeInfo(
        id20 != null && id20.length == 20 ? id20 : null,
        ep.address,
        ep.port,
      );
      return true;
    }
    return false;
  }

  bool acceptSignedPresenceAnnounce(
    String hashKey,
    UdpEndpoint remote,
    String presenceRecord,
  ) {
    final verified = verifySignedPresenceRecord(presenceRecord);
    if (verified == null) return false;
    final parsed =
        verified.ip.isNotEmpty ? InternetAddress.tryParse(verified.ip) : null;
    final addr = (parsed != null && parsed.type == InternetAddressType.IPv4)
        ? parsed
        : remote.address;
    final port = verified.port > 0 ? verified.port : remote.port;
    final exp = DateTime.now().millisecondsSinceEpoch + 900000;
    final lst = _hostedSwarm.putIfAbsent(hashKey, () => []);
    lst.removeWhere((e) => e.address.address == addr.address && e.port == port);
    lst.add(_SwarmEntry(addr, port, exp));
    while (lst.length > 32) {
      lst.removeAt(0);
    }
    return true;
  }

  void recordPeerVote(String prefix, UdpEndpoint reporter, UdpEndpoint candidate) {
    final rip = reporter.address.address;
    final parts = rip.split('.');
    final repSubnet = parts.length == 4 ? '${parts[0]}.${parts[1]}.${parts[2]}' : rip;
    final map = _foundPeerVotes.putIfAbsent(prefix, () => {});
    final subs = map.putIfAbsent(candidate, () => {});
    subs.add(repSubnet);
  }

  List<UdpEndpoint> getRankedLookupResults(String prefix) {
    final map = _foundPeerVotes[prefix];
    if (map != null && map.isNotEmpty) {
      final entries = map.entries.toList()
        ..sort((a, b) => b.value.length.compareTo(a.value.length));
      return entries.map((e) => e.key).toList();
    }
    return List<UdpEndpoint>.from(_foundPeers[prefix] ?? const []);
  }

  List<UdpEndpoint> _getClosestDhtNodes(
    Uint8List? target20,
    int maxCount,
    Set<String>? excludeKeys,
  ) {
    final domestic = <UdpEndpoint>[];
    final ranked = <_DhtNodeInfo>[];
    for (final entry in _sottoPeers.entries) {
      if (excludeKeys == null || !excludeKeys.contains(entry.key)) {
        domestic.add(entry.value);
      }
    }
    for (final entry in _dhtNodes.entries) {
      if (excludeKeys == null || !excludeKeys.contains(entry.key)) {
        ranked.add(entry.value);
      }
    }
    if (target20 != null && target20.length == 20) {
      ranked.sort((a, b) => _compareXorDistance(a.id20, b.id20, target20));
    }
    final out = <UdpEndpoint>[];
    final maxDom = min(6, maxCount);
    for (final ep in domestic) {
      if (out.length >= maxDom) break;
      if (!out.contains(ep)) out.add(ep);
    }
    for (final info in ranked) {
      if (out.length >= maxCount) break;
      final ep = UdpEndpoint(info.address, info.port);
      if (!out.contains(ep)) out.add(ep);
    }
    return out;
  }

  void _sendRaw(Uint8List data, UdpEndpoint ep) {
    if (!_running) return;
    final pin = _pinnedTunnels[ep.address.address];
    if (pin != null) {
      try {
        pin.socket.send(data, pin.address, pin.port);
        pin.lastActiveMs = DateTime.now().millisecondsSinceEpoch;
        return;
      } catch (_) {}
    }
    final s = _udp;
    if (s == null) return;
    try {
      s.send(data, ep.address, ep.port);
    } catch (_) {}
  }

  void _onDatagram(RawDatagramSocket sock, Datagram dg, bool isPinned) {
    final data = dg.data;
    if (data.length < 5) return;
    final remote = UdpEndpoint(dg.address, dg.port);
    if (data[0] == obsuMagic[0] &&
        data[1] == obsuMagic[1] &&
        data[2] == obsuMagic[2] &&
        data[3] == obsuMagic[3]) {
      _handleObsuPacket(sock, remote, data);
    } else if (!isPinned && dhtEnabled && data[0] == 0x64 /* 'd' */) {
      if (_allowDhtPacketFrom(remote.address.address)) {
        _handleDhtPacket(remote, data);
      }
    }
  }

  /* ==================== RELIABLE UDP + HOLE PUNCHING ==================== */

  Uint8List _buildPunchPacket(int ptype) {
    final pkt = Uint8List(13);
    pkt.setRange(0, 4, obsuMagic);
    pkt[4] = ptype;
    pkt.setRange(5, 13, _myTag8);
    return pkt;
  }

  void sendPunch(UdpEndpoint remote) {
    _sendRaw(_buildPunchPacket(pktPunch), remote);
  }

  void fireHolePunchSpray(UdpEndpoint remote) {
    if (!_running) return;
    punchesFired++;
    unawaited(() async {
      for (var wave = 0; wave < 3; wave++) {
        if (!_running) break;
        for (final d in _sprayPortDeltas) {
          final p = remote.port + d;
          if (p >= 1025 && p <= 65535) {
            sendPunch(UdpEndpoint(remote.address, p));
          }
        }
        if (wave < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
      if (isSymmetricNat && !_pinnedTunnels.containsKey(remote.address.address)) {
        await runBirthdayParadoxPunch(remote.address, remote.port);
      }
    }());
  }

  Future<UdpEndpoint?> runBirthdayParadoxPunch(
    InternetAddress targetIp,
    int hintPort, {
    int socketCount = 48,
    int durationMs = 2400,
  }) async {
    if (targetIp.type != InternetAddressType.IPv4 || !_running) return null;
    final ipKey = targetIp.address;
    final existing = _pinnedTunnels[ipKey];
    if (existing != null) return UdpEndpoint(existing.address, existing.port);

    final sockets = <RawDatagramSocket>[];
    final subs = <StreamSubscription<RawSocketEvent>>[];
    final rnd = Random();
    final punchPkt = _buildPunchPacket(pktPunch);
    final found = Completer<(RawDatagramSocket, UdpEndpoint)?>();

    try {
      for (var i = 0; i < socketCount; i++) {
        if (!_running) break;
        try {
          final ds = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
          sockets.add(ds);
          subs.add(
            ds.listen((ev) {
              if (ev != RawSocketEvent.read) return;
              final dg = ds.receive();
              if (dg == null || dg.data.length < 5) return;
              final d = dg.data;
              if (d[0] == obsuMagic[0] &&
                  d[1] == obsuMagic[1] &&
                  d[2] == obsuMagic[2] &&
                  d[3] == obsuMagic[3]) {
                final remote = UdpEndpoint(dg.address, dg.port);
                final ack = _buildPunchPacket(pktPunchAck);
                try {
                  ds.send(ack, dg.address, dg.port);
                } catch (_) {}
                _handleObsuPacket(ds, remote, d);
                if (!found.isCompleted) found.complete((ds, remote));
              }
            }, onError: (_) {}),
          );
        } catch (_) {
          break;
        }
      }
      if (sockets.isEmpty) return null;

      final deadline = DateTime.now().millisecondsSinceEpoch + durationMs;
      for (var wave = 0; wave < 3; wave++) {
        if (DateTime.now().millisecondsSinceEpoch >= deadline ||
            found.isCompleted ||
            !_running) {
          break;
        }
        for (var i = 0; i < sockets.length; i++) {
          final p1 = (wave == 0 && i < 32 && hintPort > 1024)
              ? (hintPort + (i - 16)).clamp(1025, 65535)
              : 1025 + rnd.nextInt(64500);
          final p2 = 1025 + rnd.nextInt(64500);
          try {
            sockets[i].send(punchPkt, targetIp, p1);
          } catch (_) {}
          try {
            sockets[i].send(punchPkt, targetIp, p2);
          } catch (_) {}
        }
        final rem = deadline - DateTime.now().millisecondsSinceEpoch;
        if (rem <= 0) break;
        final res = await found.future.timeout(
          Duration(milliseconds: min(rem, 700)),
          onTimeout: () => null,
        );
        if (res != null) {
          final (winSock, winRemote) = res;
          _promotePinnedTunnel(winSock, winRemote);
          for (var i = 0; i < sockets.length; i++) {
            if (!identical(sockets[i], winSock)) {
              await subs[i].cancel();
              sockets[i].close();
            }
          }
          _log('Birthday-paradox punch succeeded -> $winRemote');
          return winRemote;
        }
      }
      return null;
    } finally {
      if (!found.isCompleted) {
        for (var i = 0; i < sockets.length; i++) {
          await subs[i].cancel();
          sockets[i].close();
        }
      }
    }
  }

  void _promotePinnedTunnel(RawDatagramSocket winSock, UdpEndpoint remote) {
    final ipKey = remote.address.address;
    final old = _pinnedTunnels[ipKey];
    _pinnedTunnels[ipKey] = _PinnedTunnel(
      winSock,
      remote.address,
      remote.port,
      DateTime.now().millisecondsSinceEpoch,
    );
    if (old != null && !identical(old.socket, winSock)) {
      try {
        old.socket.close();
      } catch (_) {}
    }
    _livePunchByIp[ipKey] = remote;
    winSock.listen(
      (ev) {
        if (ev != RawSocketEvent.read) return;
        Datagram? dg;
        while ((dg = winSock.receive()) != null) {
          _onDatagram(winSock, dg!, true);
        }
      },
      onError: (_) {},
    );
  }

  void sendVoicePacket(UdpEndpoint remote, Uint8List framePayload) {
    if (!_running || framePayload.length > 1350) return;
    final pkt = Uint8List(5 + framePayload.length);
    pkt.setRange(0, 4, obsuMagic);
    pkt[4] = pktVoice;
    pkt.setRange(5, pkt.length, framePayload);
    _sendRaw(pkt, remote);
  }

  void sendGossipPacket(UdpEndpoint remote) {
    if (!_running) return;
    final sample = <UdpEndpoint>[];
    for (final ep in _sottoPeers.values) {
      if (sample.length >= 16) break;
      if (ep != remote && ep.address.type == InternetAddressType.IPv4) {
        sample.add(ep);
      }
    }
    final pkt = Uint8List(6 + sample.length * 6);
    pkt.setRange(0, 4, obsuMagic);
    pkt[4] = pktGossip;
    pkt[5] = sample.length;
    var pos = 6;
    for (final ep in sample) {
      pkt.setRange(pos, pos + 4, ep.address.rawAddress);
      pos += 4;
      pkt[pos++] = (ep.port >>> 8) & 0xFF;
      pkt[pos++] = ep.port & 0xFF;
    }
    _sendRaw(pkt, remote);
  }

  Future<UdpEndpoint?> knockAndSendReliable(
    Uint8List? targetHash20,
    List<UdpEndpoint> candidates,
    int frameKind,
    Uint8List payload, {
    int timeoutMs = 8000,
  }) async {
    if (!_running) return null;
    if (targetHash20 != null && targetHash20.length == 20 && dhtEnabled) {
      unawaited(announceHash(computeKnockHash(targetHash20)));
    }
    final cands = <UdpEndpoint>[];
    for (final ep in candidates) {
      if (cands.length >= 6) break;
      if (!cands.contains(ep)) cands.add(ep);
    }
    if (cands.isEmpty) return null;

    _log('Knock+punch against ${cands.map((e) => e.key).join(", ")}');
    for (final ep in cands) {
      fireHolePunchSpray(ep);
    }

    final deadline = DateTime.now().millisecondsSinceEpoch + timeoutMs;
    var birthdayTried = false;
    while (DateTime.now().millisecondsSinceEpoch < deadline && _running) {
      for (final ep in List<UdpEndpoint>.from(cands)) {
        final learned = _livePunchByIp[ep.address.address];
        if (learned != null && !cands.contains(learned)) cands.insert(0, learned);
      }
      for (final ep in List<UdpEndpoint>.from(cands)) {
        final rem = deadline - DateTime.now().millisecondsSinceEpoch;
        if (rem <= 0) break;
        final slice = max(450, min(1100, rem));
        if (await sendReliableFrame(ep, frameKind, payload, timeoutMs: slice)) {
          _log('Reliable UDP frame delivered to $ep');
          return ep;
        }
      }
      if (!birthdayTried && deadline - DateTime.now().millisecondsSinceEpoch > 2000) {
        birthdayTried = true;
        if (targetHash20 != null && targetHash20.length == 20 && dhtEnabled) {
          unawaited(announceHash(computeKnockHash(targetHash20)));
        }
        final bEp = await runBirthdayParadoxPunch(cands.first.address, cands.first.port);
        if (bEp != null && !cands.contains(bEp)) cands.insert(0, bEp);
      }
    }
    _log('Knock+punch timed out after ${timeoutMs}ms');
    return null;
  }

  Future<bool> sendReliableFrame(
    UdpEndpoint remote,
    int frameKind,
    Uint8List payload, {
    int timeoutMs = 3500,
  }) async {
    if (!_running) return false;
    sendPunch(remote);

    final msgId = ++_msgSeq;
    final totalChunks = max(1, (payload.length + _maxChunkPayload - 1) ~/ _maxChunkPayload);
    if (totalChunks > 65000) return false;

    final ackCompleters = List<Completer<void>>.generate(
      totalChunks,
      (_) => Completer<void>(),
    );
    final ackKeys = List<String>.generate(totalChunks, (c) => '$msgId:$c');
    for (var c = 0; c < totalChunks; c++) {
      _chunkAcks[ackKeys[c]] = ackCompleters[c];
    }

    try {
      final deadline = DateTime.now().millisecondsSinceEpoch + timeoutMs;
      var round = 0;
      while (DateTime.now().millisecondsSinceEpoch < deadline && _running && round < 8) {
        var allAcked = true;
        for (var c = 0; c < totalChunks; c++) {
          if (ackCompleters[c].isCompleted) continue;
          allAcked = false;
          final off = c * _maxChunkPayload;
          final len = min(_maxChunkPayload, payload.length - off);
          final pkt = Uint8List(14 + len);
          pkt.setRange(0, 4, obsuMagic);
          pkt[4] = pktDataChunk;
          pkt[5] = (msgId >>> 24) & 0xFF;
          pkt[6] = (msgId >>> 16) & 0xFF;
          pkt[7] = (msgId >>> 8) & 0xFF;
          pkt[8] = msgId & 0xFF;
          pkt[9] = (c >>> 8) & 0xFF;
          pkt[10] = c & 0xFF;
          pkt[11] = (totalChunks >>> 8) & 0xFF;
          pkt[12] = totalChunks & 0xFF;
          pkt[13] = frameKind & 0xFF;
          if (len > 0) {
            pkt.setRange(14, 14 + len, Uint8List.sublistView(payload, off, off + len));
          }
          _sendRaw(pkt, remote);
        }
        if (allAcked) return true;

        final waitEnd = min(deadline, DateTime.now().millisecondsSinceEpoch + 200);
        while (DateTime.now().millisecondsSinceEpoch < waitEnd) {
          if (ackCompleters.every((c) => c.isCompleted)) return true;
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
        round++;
      }
      return ackCompleters.every((c) => c.isCompleted);
    } finally {
      for (final k in ackKeys) {
        _chunkAcks.remove(k);
      }
    }
  }

  void _handleObsuPacket(RawDatagramSocket rxSock, UdpEndpoint remote, Uint8List data) {
    tryAddDhtNode(null, remote, true);
    final ptype = data[4];
    switch (ptype) {
      case pktPunch:
        _livePunchByIp[remote.address.address] = remote;
        final ack = _buildPunchPacket(pktPunchAck);
        try {
          rxSock.send(ack, remote.address, remote.port);
        } catch (_) {}
        break;
      case pktPunchAck:
        _livePunchByIp[remote.address.address] = remote;
        break;
      case pktVoice:
        if (data.length > 5) {
          onVoiceReceived?.call(
            remote,
            Uint8List.fromList(Uint8List.sublistView(data, 5)),
          );
        }
        break;
      case pktGossip:
        if (data.length >= 6) {
          final cnt = data[5];
          var pos = 6;
          for (var i = 0; i < cnt; i++) {
            if (pos + 6 > data.length) break;
            final addr = InternetAddress.fromRawAddress(
              Uint8List.fromList(Uint8List.sublistView(data, pos, pos + 4)),
            );
            final port = (data[pos + 4] << 8) | data[pos + 5];
            pos += 6;
            if (port > 1024 && !DirectNet.isPrivateOrCgnat(addr.address)) {
              tryAddDhtNode(null, UdpEndpoint(addr, port), true);
            }
          }
        }
        break;
      case pktDataAck:
        if (data.length >= 11) {
          final msgId = (data[5] << 24) | (data[6] << 16) | (data[7] << 8) | data[8];
          final chunkIdx = (data[9] << 8) | data[10];
          final c = _chunkAcks['$msgId:$chunkIdx'];
          if (c != null && !c.isCompleted) c.complete();
        }
        break;
      case pktDataChunk:
        if (data.length >= 14) {
          _livePunchByIp[remote.address.address] = remote;
          final msgId = (data[5] << 24) | (data[6] << 16) | (data[7] << 8) | data[8];
          final chunkIdx = (data[9] << 8) | data[10];
          final totalChunks = (data[11] << 8) | data[12];
          final fk = data[13];
          if (totalChunks < 1 || totalChunks > 65000 || chunkIdx < 0 || chunkIdx >= totalChunks) {
            return;
          }

          final ack = Uint8List(11);
          ack.setRange(0, 4, obsuMagic);
          ack[4] = pktDataAck;
          ack.setRange(5, 11, Uint8List.sublistView(data, 5, 11));
          try {
            rxSock.send(ack, remote.address, remote.port);
          } catch (_) {}

          final key = '${remote.key}#$msgId';
          final buf = _rxBuffers.putIfAbsent(
            key,
            () => _ReassemblyBuf(fk, totalChunks, DateTime.now().millisecondsSinceEpoch),
          );
          if (buf.chunks[chunkIdx] == null) {
            buf.chunks[chunkIdx] = Uint8List.fromList(Uint8List.sublistView(data, 14));
            buf.received++;
            if (buf.received >= buf.total) {
              _rxBuffers.remove(key);
              final totalLen = buf.chunks.fold<int>(0, (s, c) => s + (c?.length ?? 0));
              final full = Uint8List(totalLen);
              var pos = 0;
              for (final c in buf.chunks) {
                if (c != null) {
                  full.setRange(pos, pos + c.length, c);
                  pos += c.length;
                }
              }
              onFrameReceived?.call(remote, buf.frameKind, full);
            }
          }
        }
        break;
    }
  }

  /* ==================== ITERATIVE KADEMLIA BEP-5 DHT ==================== */

  void _scheduleKnockLoop() {
    if (_knockLoopRunning) return;
    _knockLoopRunning = true;
    unawaited(() async {
      while (_running) {
        final now = DateTime.now().millisecondsSinceEpoch;
        final boosted = now < _knockBoostUntilMs;
        final kh = _myKnockHash20;
        if (dhtEnabled && kh != null && dhtNodeCount > 0) {
          try {
            final knockers = await lookupPeersByPrefix(
              kh,
              timeoutMs: boosted ? 1800 : 2200,
            );
            for (final ep in knockers) {
              if (ep.address.address == externalIp && ep.port == externalPort) continue;
              final k = ep.key;
              final last = _recentPunched[k] ?? 0;
              if (now - last > 7000) {
                _recentPunched[k] = now;
                fireHolePunchSpray(ep);
                onKnockDetected?.call(ep);
              }
            }
          } catch (_) {}
        }
        final waitMs = boosted ? 2200 : (backgroundMode ? 60000 : 12000);
        await Future<void>.delayed(Duration(milliseconds: waitMs));
      }
      _knockLoopRunning = false;
    }());
  }

  void _pruneHostedSwarm() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _hostedSwarm.removeWhere((_, list) {
      list.removeWhere((e) => e.expiresMs < now);
      return list.isEmpty;
    });
  }

  void _pruneRxBuffers() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _rxBuffers.removeWhere((_, b) => now - b.createdMs > 60000);
  }

  Future<void> bootstrapDht() async {
    if (!dhtEnabled || !_running) return;
    for (final ep in _sottoPeers.values.take(20)) {
      _sendDhtFindNode(ep, _myHash20 ?? _nodeId);
      sendGossipPacket(ep);
    }
    for (final (host, port) in _bootstrapHosts) {
      try {
        final addrs = await InternetAddress.lookup(
          host,
          type: InternetAddressType.IPv4,
        );
        if (addrs.isEmpty) continue;
        final ep = UdpEndpoint(addrs.first, port);
        _sendDhtFindNode(ep, _myHash20 ?? _nodeId);
        final kh = _myKnockHash20;
        if (kh != null) _sendDhtFindNode(ep, kh);
      } catch (_) {}
    }
    _log('Bootstrap sent to ${_bootstrapHosts.length} mainline routers');
  }

  Future<void> announceHash(Uint8List hash20, {int explicitPort = 0}) async {
    if (!dhtEnabled || !_running || hash20.length != 20) return;
    final pfx = Pc3Engine.toHex(hash20).substring(0, 6);
    _pendingAnnounces[pfx] = _AnnounceJob(hash20, explicitPort);
    final queried = <String>{};
    for (var round = 0; round < 3; round++) {
      if (!_running) break;
      final batch = _getClosestDhtNodes(hash20, 12, queried);
      if (batch.isEmpty) break;
      for (final ep in batch) {
        queried.add(ep.key);
        _sendDhtGetPeers(ep, hash20, true);
      }
      if (round < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    }
  }

  Future<List<UdpEndpoint>> lookupVolunteerRelays({int timeoutMs = 3000}) =>
      lookupPeersByPrefix(volunteerRelayHash, timeoutMs: timeoutMs);

  Future<List<UdpEndpoint>> lookupPeersByPrefix(
    Uint8List hash20, {
    int timeoutMs = 3200,
  }) async {
    if (!dhtEnabled || !_running || hash20.length != 20) return [];
    final pfx = Pc3Engine.toHex(hash20).substring(0, 6);
    _foundPeers.remove(pfx);
    _foundPeerVotes.remove(pfx);
    if (dhtNodeCount < 6) await bootstrapDht();

    final queried = <String>{};
    final deadline = DateTime.now().millisecondsSinceEpoch + timeoutMs;
    for (var round = 0; round < 4; round++) {
      if (DateTime.now().millisecondsSinceEpoch >= deadline || !_running) break;
      final batch = _getClosestDhtNodes(hash20, 12, queried);
      for (final ep in batch) {
        queried.add(ep.key);
        _sendDhtGetPeers(ep, hash20, false);
      }
      final waitEnd = min(deadline, DateTime.now().millisecondsSinceEpoch + 420);
      while (DateTime.now().millisecondsSinceEpoch < waitEnd && _running) {
        final rankedNow = getRankedLookupResults(pfx);
        if (rankedNow.length >= 2 && round >= 1) return rankedNow;
        await Future<void>.delayed(const Duration(milliseconds: 70));
      }
    }
    final res = getRankedLookupResults(pfx);
    _log('Lookup $pfx finished: ${res.length} peer(s), routingTable=$dhtNodeCount');
    return res;
  }

  void _sendDhtFindNode(UdpEndpoint ep, Uint8List target20) {
    final tx = 'f${(++_txSeq & 0xFFFF).toRadixString(16)}';
    final b = BytesBuilder(copy: false)
      ..add(ascii.encode('d1:ad2:id20:'))
      ..add(_nodeId)
      ..add(ascii.encode('6:target20:'))
      ..add(target20)
      ..add(ascii.encode('e1:q9:find_node1:t${tx.length}:${tx}1:y1:qe'));
    _sendRaw(b.toBytes(), ep);
  }

  void _sendDhtGetPeers(UdpEndpoint ep, Uint8List hash20, bool forAnnounce) {
    final tx = (forAnnounce ? 'a' : 'g') + Pc3Engine.toHex(hash20).substring(0, 6);
    final b = BytesBuilder(copy: false)
      ..add(ascii.encode('d1:ad2:id20:'))
      ..add(_nodeId)
      ..add(ascii.encode('9:info_hash20:'))
      ..add(hash20)
      ..add(ascii.encode('e1:q9:get_peers1:t${tx.length}:${tx}1:y1:qe'));
    _sendRaw(b.toBytes(), ep);
  }

  void _sendDhtAnnounce(
    UdpEndpoint ep,
    Uint8List hash20,
    Uint8List token,
    int explicitPort,
  ) {
    final tx = 'p${(++_txSeq & 0xFFFF).toRadixString(16)}';
    final implied = explicitPort > 0 ? 0 : 1;
    final portVal = explicitPort > 0 ? explicitPort : localUdpPort;
    final b = BytesBuilder(copy: false)
      ..add(ascii.encode('d1:ad2:id20:'))
      ..add(_nodeId)
      ..add(ascii.encode('12:implied_porti${implied}e9:info_hash20:'))
      ..add(hash20)
      ..add(ascii.encode('4:porti${portVal}e'));
    final idObj = _myIdentity;
    if (idObj != null) {
      final pres = buildSignedPresenceRecord(idObj, externalIp, portVal);
      final pb = utf8.encode(pres);
      b
        ..add(ascii.encode('8:presence${pb.length}:'))
        ..add(pb);
    }
    b
      ..add(ascii.encode('5:token${token.length}:'))
      ..add(token)
      ..add(ascii.encode('e1:q13:announce_peer1:t${tx.length}:${tx}1:y1:qe'));
    _sendRaw(b.toBytes(), ep);
  }

  Uint8List? _packCompactIpPort(UdpEndpoint ep) {
    final ab = ep.address.rawAddress;
    if (ab.length != 4) return null;
    return Uint8List.fromList([
      ab[0],
      ab[1],
      ab[2],
      ab[3],
      (ep.port >>> 8) & 0xFF,
      ep.port & 0xFF,
    ]);
  }

  Uint8List _buildCompactNodes(Uint8List? target20, int maxCount) {
    final eps = _getClosestDhtNodes(target20, maxCount, null);
    final b = BytesBuilder(copy: false);
    for (final ep in eps) {
      final cp = _packCompactIpPort(ep);
      if (cp == null) continue;
      b
        ..add(_nodeId)
        ..add(cp);
    }
    return b.toBytes();
  }

  void _handleDhtQuery(UdpEndpoint remote, Map<String, Object> root) {
    if (remote.address.type != InternetAddressType.IPv4) return;
    final a = root['a'] as Map<String, Object>?;
    final qid = a?['id'] as Uint8List?;
    if (qid != null && !verifyPowNodeId(qid)) return;
    tryAddDhtNode(qid, remote, true);
    final qBytes = root['q'] as Uint8List?;
    final txBytes = root['t'] as Uint8List?;
    if (qBytes == null || txBytes == null || txBytes.isEmpty) return;
    final q = ascii.decode(qBytes, allowInvalid: true);
    final extIp = _packCompactIpPort(remote);
    final tok = ascii.encode('obs5');

    final b = BytesBuilder(copy: false)..add(ascii.encode('d'));
    if (extIp != null) {
      b
        ..add(ascii.encode('2:ip6:'))
        ..add(extIp);
    }
    b
      ..add(ascii.encode('1:rd2:id20:'))
      ..add(_nodeId);

    switch (q) {
      case 'find_node':
        final nodes = _buildCompactNodes(a?['target'] as Uint8List?, 8);
        b
          ..add(ascii.encode('5:nodes${nodes.length}:'))
          ..add(nodes);
        break;
      case 'get_peers':
        final ih = a?['info_hash'] as Uint8List?;
        final nodes = _buildCompactNodes(ih, 8);
        b
          ..add(ascii.encode('5:nodes${nodes.length}:'))
          ..add(nodes)
          ..add(ascii.encode('5:token${tok.length}:'))
          ..add(tok);
        if (ih != null && ih.length == 20) {
          final hk = Pc3Engine.toHex(ih);
          final vals = <Uint8List>[];
          final now = DateTime.now().millisecondsSinceEpoch;
          for (final se in (_hostedSwarm[hk] ?? const <_SwarmEntry>[])) {
            if (se.expiresMs > now && vals.length < 16) {
              final cp = _packCompactIpPort(UdpEndpoint(se.address, se.port));
              if (cp != null) vals.add(cp);
            }
          }
          if (vals.isNotEmpty) {
            b.add(ascii.encode('6:valuesl'));
            for (final v in vals) {
              b
                ..add(ascii.encode('6:'))
                ..add(v);
            }
            b.add(ascii.encode('e'));
          }
        }
        break;
      case 'announce_peer':
        final ih = a?['info_hash'] as Uint8List?;
        if (ih != null && ih.length == 20) {
          final hk = Pc3Engine.toHex(ih);
          final pb = a?['presence'] as Uint8List?;
          final presStr = pb != null ? utf8.decode(pb, allowMalformed: true) : '';
          acceptSignedPresenceAnnounce(hk, remote, presStr);
        }
        break;
    }

    b
      ..add(ascii.encode('e1:t${txBytes.length}:'))
      ..add(txBytes)
      ..add(ascii.encode('1:y1:re'));
    _sendRaw(b.toBytes(), remote);
  }

  void _recordObservedExternalEndpoint(UdpEndpoint dhtNode, String ipStr, int port) {
    final changed = externalIp != ipStr || externalPort != port;
    externalIp = ipStr;
    externalPort = port;
    final k = dhtNode.address.address;
    if (_extPortsByNode.length < 12) _extPortsByNode[k] = port;
    if (_extPortsByNode.length >= 2) {
      final distinct = _extPortsByNode.values.toSet().length;
      isSymmetricNat = distinct > 1;
      natTypeLabel = isSymmetricNat
          ? 'Symmetric CGNAT (multi-socket punch)'
          : 'Cone NAT (direct P2P friendly)';
    }
    if (changed) {
      _log('External endpoint observed: $ipStr:$port ($natTypeLabel)');
      onStatusChanged?.call();
    }
  }

  void _handleDhtPacket(UdpEndpoint remote, Uint8List data) {
    try {
      final res = bdecode(data);
      if (res is! Map<String, Object>) return;
      final yBytes = res['y'] as Uint8List?;
      final y = yBytes != null ? ascii.decode(yBytes, allowInvalid: true) : '';
      if (y == 'q') {
        _handleDhtQuery(remote, res);
        return;
      }

      final ext = res['ip'] as Uint8List?;
      if (ext != null && ext.length == 6) {
        final ipStr = InternetAddress.fromRawAddress(
          Uint8List.fromList(Uint8List.sublistView(ext, 0, 4)),
        ).address;
        final port = (ext[4] << 8) | ext[5];
        if (!DirectNet.isPrivateOrCgnat(ipStr) && port > 0) {
          _recordObservedExternalEndpoint(remote, ipStr, port);
        }
      }

      if (y != 'r') return;
      final r = res['r'] as Map<String, Object>?;
      if (r == null) return;
      final txBytes = res['t'] as Uint8List?;
      final tx = txBytes != null ? ascii.decode(txBytes, allowInvalid: true) : '';

      final rid = r['id'] as Uint8List?;
      if (rid != null && rid.length == 20) tryAddDhtNode(rid, remote, false);

      final nodes = r['nodes'] as Uint8List?;
      if (nodes != null) {
        for (var i = 0; i + 26 <= nodes.length; i += 26) {
          final nid = Uint8List.fromList(Uint8List.sublistView(nodes, i, i + 20));
          final nip = InternetAddress.fromRawAddress(
            Uint8List.fromList(Uint8List.sublistView(nodes, i + 20, i + 24)),
          );
          final nport = (nodes[i + 24] << 8) | nodes[i + 25];
          if (nport > 0) tryAddDhtNode(nid, UdpEndpoint(nip, nport), false);
        }
      }

      if (tx.startsWith('a') && tx.length >= 7) {
        final pfx = tx.substring(1);
        final job = _pendingAnnounces[pfx];
        final tok = r['token'] as Uint8List?;
        if (job != null && tok != null && tok.isNotEmpty) {
          _sendDhtAnnounce(remote, job.hash20, tok, job.explicitPort);
        }
      }

      if (tx.startsWith('g') && tx.length >= 7) {
        final vals = r['values'] as List<Object>?;
        if (vals == null) return;
        final pfx = tx.substring(1);
        for (final v in vals) {
          if (v is! Uint8List || v.length != 6) continue;
          final pip = InternetAddress.fromRawAddress(
            Uint8List.fromList(Uint8List.sublistView(v, 0, 4)),
          );
          final pport = (v[4] << 8) | v[5];
          if (pport <= 0) continue;
          final pep = UdpEndpoint(pip, pport);
          recordPeerVote(pfx, remote, pep);
          final list = _foundPeers.putIfAbsent(pfx, () => []);
          if (!list.contains(pep)) list.add(pep);
        }
      }
    } catch (_) {}
  }

  static Object? bdecode(Uint8List data) {
    final pos = [0];
    return _bdecodeAt(data, pos);
  }

  static Object? _bdecodeAt(Uint8List data, List<int> pos) {
    if (pos[0] >= data.length) return null;
    final ch = data[pos[0]];
    if (ch == 0x69 /* 'i' */) {
      pos[0]++;
      var end = pos[0];
      while (end < data.length && data[end] != 0x65 /* 'e' */) {
        end++;
      }
      if (end >= data.length) return null;
      final v = int.tryParse(ascii.decode(Uint8List.sublistView(data, pos[0], end)));
      pos[0] = end + 1;
      return v;
    }
    if (ch == 0x6C /* 'l' */) {
      pos[0]++;
      final list = <Object>[];
      while (pos[0] < data.length && data[pos[0]] != 0x65 /* 'e' */) {
        final item = _bdecodeAt(data, pos);
        if (item == null) break;
        list.add(item);
      }
      if (pos[0] < data.length) pos[0]++;
      return list;
    }
    if (ch == 0x64 /* 'd' */) {
      pos[0]++;
      final map = <String, Object>{};
      while (pos[0] < data.length && data[pos[0]] != 0x65 /* 'e' */) {
        final kb = _bdecodeAt(data, pos);
        final val = _bdecodeAt(data, pos);
        if (kb is Uint8List && val != null) {
          map[ascii.decode(kb, allowInvalid: true)] = val;
        } else {
          break;
        }
      }
      if (pos[0] < data.length) pos[0]++;
      return map;
    }
    if (ch >= 0x30 && ch <= 0x39) {
      var colon = pos[0];
      while (colon < data.length && data[colon] != 0x3A /* ':' */) {
        colon++;
      }
      if (colon >= data.length) return null;
      final len = int.tryParse(ascii.decode(Uint8List.sublistView(data, pos[0], colon)));
      if (len == null || len < 0) return null;
      pos[0] = colon + 1;
      if (pos[0] + len > data.length) return null;
      final buf = Uint8List.fromList(Uint8List.sublistView(data, pos[0], pos[0] + len));
      pos[0] += len;
      return buf;
    }
    return null;
  }

  void stop() {
    _running = false;
    _maintTimer?.cancel();
    _knockTimer?.cancel();
    _maintTimer = null;
    _knockTimer = null;
    try {
      _udp?.close();
    } catch (_) {}
    _udp = null;
    for (final pin in _pinnedTunnels.values) {
      try {
        pin.socket.close();
      } catch (_) {}
    }
    _pinnedTunnels.clear();
  }
}
