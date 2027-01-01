import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/foundation.dart' show debugPrint;
import '../crypto/pc3_engine.dart';
import '../crypto/pc4_engine.dart';
import '../crypto/sha.dart';
import '../crypto/sotto_id.dart';
import '../crypto/x25519.dart';
import '../data/local_store.dart';
import '../data/models.dart';
import 'blind_relay.dart';
import 'dht_p2p.dart';
import 'direct_net.dart';
import 'file_transfer_engine.dart';
import 'parallel_connector.dart';

/// Multi-Path Auto-Failover PeerNode (100% wire-compatible with Android PeerNode.kt & Windows PeerNode.cs):
/// - Framed TCP server & dialer (4-byte BE len + 1-byte kind + payload)
/// - LAN UDP 48292 Nearby Radar discovery
/// - Personal Self-Hosted Bridge (X25519 challenge-response auth + routing)
/// - Zero-Knowledge Decentralized Blind Relays (WSS TCP 443)
/// - PC4 Post-Quantum Double Ratchet + Anti-Downgrade Lock + Persistent Anti-Replay
class PeerNode {
  static const int discoveryPort = 48292;
  static const int framePersian = 0x00;
  static const int frameCallAudio = 0x01;
  static const int frameAutoHandshake = 0x02;
  static const int frameBlindDrop = 0x03;
  static const int frameKeepalive = 0x04;
  static const int frameBridgeRegister = 0x10;
  static const int frameBridgeRoute = 0x11;
  static const int frameBridgeAck = 0x12;
  static const int frameBridgeChallenge = 0x13;
  static const int frameBridgeAuth = 0x14;
  static const int _maxIncomingConns = 64;
  static const int _maxIncomingPerIp = 8;
  static const int _maxPreAuthFrame = 64 * 1024;
  static const int _maxAuthFrame = 40 * 1024 * 1024;

  final LocalStore store;
  final DhtP2p dht = DhtP2p();
  final BlindRelay relay = BlindRelay();
  final MessageDeduplicator messageDedup = MessageDeduplicator();
  final StreamingFileTransferEngine transferEngine = StreamingFileTransferEngine();

  bool _running = false;
  ServerSocket? _serverSock;
  RawDatagramSocket? _discSock;
  Timer? _discoveryTimer;
  Timer? _keepaliveTimer;

  final Map<String, Socket> _peers = {};
  final Map<String, UdpEndpoint> _udpPeers = {};
  final Map<String, DiscoveredPeer> _nearby = {};
  final Map<String, int> _ipConnCounts = {};
  int _totalIncomingConns = 0;

  final Map<String, int> _peerOnlineUntilMs = {};
  final Map<String, int> _peerTypingUntilMs = {};
  final Set<String> _peerExplicitOffline = {};
  final Map<String, int> _lastTypingSentMs = {};
  final Map<String, int> _lastSyncSentMs = {};
  final Map<String, int> _lastPqSyncSentMs = {};
  final Map<String, int> _tcpFailUntilMs = {};
  final Set<String> _canceledMsgIds = {};
  final Map<String, Completer<bool>> _ackWaiters = {};

  // Personal Bridge state
  Socket? _bridgeSock;
  bool isBridgeConnected = false;
  String bridgeStatus = 'Disabled';
  bool _bridgeLoopActive = false;
  String _bridgeChalNonce = '';

  // Pending handshake waiter
  Completer<ContactRecord?>? _hsWaiter;
  String? _hsExpectedPubHex;
  String? _hsExpectedKeyHashHex;

  String? activeChatPeerId;
  int listenPort = 48291;
  NetProbeResult lastProbe = const NetProbeResult();

  void Function(MessageRecord msg)? onMessageReceived;
  void Function(String peerId)? onMessageUpdated;
  void Function(ContactRecord contact)? onContactAdded;
  void Function(DiscoveredPeer peer)? onPeerDiscovered;
  void Function(String peerId)? onPeerStatusChanged;
  void Function(CallSignal signal)? onCallSignal;

  PeerNode(this.store) {
    dht.onLog = _log;
    dht.onStatusChanged = () => onPeerStatusChanged?.call('');
    dht.onFrameReceived = (remote, fk, payload) {
      unawaited(_handleExternalFrame('udp', remote, '', fk, payload));
    };
    relay.onLog = _log;
    relay.onBlindContentReceived = _handleBlindRelayIncoming;
    relay.onStatusChanged = () => onPeerStatusChanged?.call('');
  }

  void _log(String msg) {
    debugPrint('[Sotto] $msg');
  }

  List<DiscoveredPeer> get nearbyPeers => _nearby.values.toList();

  bool isPeerOnline(String peerId) {
    final c = store.findContact(peerId);
    if (c != null && c.isSelf) return true;
    if (_peers.containsKey(peerId) || _udpPeers.containsKey(peerId)) return true;
    if (_peerExplicitOffline.contains(peerId)) return false;
    final until = _peerOnlineUntilMs[peerId] ?? 0;
    return until > DateTime.now().millisecondsSinceEpoch;
  }

  bool isPeerTyping(String peerId) =>
      (_peerTypingUntilMs[peerId] ?? 0) > DateTime.now().millisecondsSinceEpoch;

  static String computeTargetTag(Uint8List peerPub) {
    final h = CryptoPrimitives.sha256Parts([
      Uint8List.fromList(utf8.encode('OBS-DROP')),
      peerPub,
    ]);
    return CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(h, 0, 16)));
  }

  String getMyBridgeTag() {
    final m = store.me;
    if (m == null) return '00000000';
    return Pc3Engine.toHex(m.pubKey).substring(0, 8);
  }

  String _getMyPqEkB64() {
    final m = store.me;
    if (m == null) return '';
    m.ensurePqKeys();
    return base64.encode(m.pqEk);
  }

  String _generateUuid() {
    final b = CryptoPrimitives.randomBytes(16);
    b[6] = (b[6] & 0x0F) | 0x40;
    b[8] = (b[8] & 0x3F) | 0x80;
    final h = CryptoPrimitives.toHex(b);
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  Future<void> start() async {
    if (_running) return;
    _running = true;
    listenPort = store.prefs.listenPort > 1024 ? store.prefs.listenPort : 48291;

    try {
      final server = await ServerSocket.bind(
        InternetAddress.anyIPv4,
        listenPort,
        shared: true,
      );
      _serverSock = server;
      server.listen(
        _onIncomingSocket,
        onError: (_) {},
      );
    } catch (_) {
      try {
        final server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
        listenPort = server.port;
        _serverSock = server;
        server.listen(_onIncomingSocket, onError: (_) {});
      } catch (_) {}
    }

    await _startDiscoverySocket();
    unawaited(refreshProbe());

    if (store.me != null) {
      dht.setIdentity(store.me);
      await dht.start(
        preferredPort: listenPort,
        myPubKey: store.me!.pubKey,
        enableDht: store.prefs.dhtEnabled,
      );
      if (store.peerCache.isNotEmpty) {
        dht.seedKnownPeers(store.peerCache);
      }
      relay.start(
        store.me!.pubKey,
        store.prefs.blindRelaysEnabled,
        store.prefs.customRelays,
      );
    }
    if (store.prefs.bridgeHost.trim().isNotEmpty) {
      _startBridgeLoop();
    }

    _discoveryTimer = Timer.periodic(const Duration(seconds: 6), (_) {
      _sendDiscoveryBeacon();
    });
    _keepaliveTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      for (final s in List<Socket>.from(_peers.values)) {
        _writeFrame(s, frameKeepalive, Uint8List(0));
      }
      if (isBridgeConnected && _bridgeSock != null) {
        _writeFrame(_bridgeSock!, frameKeepalive, Uint8List(0));
      }
    });
    _sendDiscoveryBeacon();
  }

  void restartAfterIdentityCreated() {
    if (!_running) {
      unawaited(start());
      return;
    }
    final m = store.me;
    if (m != null) {
      dht.setIdentity(m);
      if (!dht.isRunning) {
        unawaited(
          dht.start(
            preferredPort: listenPort,
            myPubKey: m.pubKey,
            enableDht: store.prefs.dhtEnabled,
          ),
        );
      }
      relay.reconfigure(
        m.pubKey,
        store.prefs.blindRelaysEnabled,
        store.prefs.customRelays,
      );
    }
    reconnectBridge();
    _sendDiscoveryBeacon();
  }

  void reconfigureDht() {
    dht.dhtEnabled = store.prefs.dhtEnabled;
    if (store.prefs.dhtEnabled) {
      unawaited(dht.bootstrapDht());
    }
    onPeerStatusChanged?.call('');
  }

  void reconfigureRelays() {
    relay.reconfigure(
      store.me?.pubKey,
      store.prefs.blindRelaysEnabled,
      store.prefs.customRelays,
    );
    onPeerStatusChanged?.call('');
  }

  Future<void> refreshProbe() async {
    lastProbe = await DirectNet.probeAll(
      listenPort,
      allowPrivateTunnel: store.prefs.allowPrivateTunnel,
    );
    onPeerStatusChanged?.call('');
  }

  void triggerDiscoveryBurst() {
    _sendDiscoveryBeacon();
    Future<void>.delayed(const Duration(milliseconds: 500), _sendDiscoveryBeacon);
  }

  List<String> buildMyEndpoints() {
    final out = <String>[];
    final manual = store.prefs.manualPublicAddress.trim();
    if (manual.isNotEmpty) out.add(manual);
    for (final ep in lastProbe.allDirectEndpoints()) {
      if (!out.contains(ep)) out.add(ep);
    }
    return out;
  }

  (String host, String label) getMyQuickHostAndLabel() {
    final manual = store.prefs.manualPublicAddress.trim();
    if (manual.isNotEmpty) return (manual, 'Manual');
    if (lastProbe.globalIPv6.isNotEmpty) {
      return ('[${lastProbe.globalIPv6.first}]:$listenPort', 'IPv6 Direct');
    }
    if (lastProbe.tunnelIPv4.isNotEmpty) {
      return ('${lastProbe.tunnelIPv4.first}:$listenPort', 'Private Tunnel');
    }
    if (lastProbe.lanIPv4.isNotEmpty) {
      return ('${lastProbe.lanIPv4.first}:$listenPort', 'LAN');
    }
    return ('127.0.0.1:$listenPort', 'Local Only');
  }

  /// Generates this device's compact Sotto Short ID v2 (`sotto:xxxx-xxxx-...`).
  /// Contains version (0x02) + capability flags + 20-byte fingerprint + CRC-16.
  /// Never embeds ML-KEM keys or relay URLs.
  String generateMyShortIdV2() {
    final me = store.me;
    if (me == null) throw StateError('Identity not initialized yet.');
    var caps = SottoCapFlags.lan | SottoCapFlags.rendezvous;
    if (store.prefs.dhtEnabled) caps |= SottoCapFlags.dht;
    if (store.prefs.offlineBluetoothMesh) caps |= SottoCapFlags.bluetooth;
    if (store.prefs.bridgeHost.trim().isNotEmpty) caps |= SottoCapFlags.bridge;
    final fp20 = SottoId.computeFingerprint20(me.pubKey, pqEk: me.pqEk);
    return SottoId.encodeV2(fp20, capabilities: caps);
  }

  /// Derives the 32-byte X25519 shared secret with [peerPub32] for rotating
  /// Rendezvous presence tags.
  Uint8List deriveRendezvousSharedSecret(Uint8List peerPub32) {
    final me = store.me;
    if (me == null) throw StateError('Identity not initialized yet.');
    return X25519.sharedSecret(me.privKey, peerPub32);
  }

  String generateOneTimeInviteId() {
    final tok = store.createOneTimeToken();
    final me = store.me;
    final myPub = me?.pubKey;

    final bSpec = store.prefs.bridgeHost.trim();
    if (bSpec.isNotEmpty && me != null) {
      final (bHost, bPort) = _parseHostPort(bSpec, SottoId.defaultBridgePort);
      final bId = SottoId.encodeBridge(bHost, bPort, getMyBridgeTag(), tok, pub32: myPub);
      if (bId != null) return bId;
    }

    if (store.prefs.blindRelaysEnabled && me != null && relay.connectedCount > 0) {
      final (hostU, lblU) = getMyQuickHostAndLabel();
      final (hOnly, hPort) = lblU == 'Local Only'
          ? ('', listenPort)
          : _parseHostPort(hostU, listenPort);
      final uId = SottoId.encodeUniversal(
        me.pubKey,
        hOnly.isNotEmpty ? hOnly : null,
        hPort,
        tok,
      );
      if (uId != null) return uId;
    }

    final (host, lbl) = getMyQuickHostAndLabel();
    if (lbl != 'Local Only' && lbl != 'LAN') {
      final (hOnly, hPort) = _parseHostPort(host, listenPort);
      if (lbl.contains('IPv6') && store.prefs.dhtEnabled && me != null) {
        final h20 = DhtP2p.computePeerDhtHash(me.pubKey);
        unawaited(dht.announceHash(h20));
        final dsId = SottoId.encodeDualStack(hOnly, hPort, h20, tok, pub32: myPub);
        if (dsId != null) return dsId;
      }
      final dId = SottoId.encode(hOnly, hPort, tok, pub32: myPub);
      if (dId != null) return dId;
    }

    if (store.prefs.dhtEnabled &&
        me != null &&
        (dht.dhtNodeCount > 0 || dht.externalIp.isNotEmpty)) {
      final h20 = DhtP2p.computePeerDhtHash(me.pubKey);
      unawaited(dht.announceHash(h20));
      final dhtId = SottoId.encodeDht(
        h20,
        dht.externalIp,
        dht.externalPort,
        tok,
        pub32: myPub,
      );
      if (dhtId != null) return dhtId;
    }

    final (hOnly, hPort) = _parseHostPort(host, listenPort);
    return SottoId.encode(hOnly, hPort, tok, pub32: myPub) ?? 'sotto://$host?ot=$tok';
  }

  String exportMyContactCard() {
    final m = store.me;
    if (m == null) return '';
    return Pc3Engine.exportContactCard(m, listenPort, buildMyEndpoints());
  }

  /* ==================== DISCOVERY (UDP 48292) ==================== */

  Future<void> _startDiscoverySocket() async {
    try {
      final ds = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        discoveryPort,
        reuseAddress: true,
      );
      ds.broadcastEnabled = true;
      _discSock = ds;
      ds.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = ds.receive();
        if (dg == null) return;
        _handleDiscoveryDatagram(dg);
      }, onError: (_) {});
    } catch (_) {}
  }

  void _handleDiscoveryDatagram(Datagram dg) {
    final me = store.me;
    if (me == null) return;
    try {
      final txt = utf8.decode(dg.data, allowMalformed: true).trim();
      var hex = '';
      var name = '';
      var port = 48291;
      if (txt.startsWith('{')) {
        final o = jsonDecode(txt) as Map<String, dynamic>;
        hex = ((o['pub'] as String?) ?? '').toLowerCase();
        if (o['bye'] == 1) {
          if (_nearby.remove(hex) != null) onPeerStatusChanged?.call(hex);
          return;
        }
        name = (o['name'] as String?) ?? 'Sotto Peer';
        port = (o['port'] as num?)?.toInt() ?? 48291;
      } else {
        final card = Pc3Engine.importContactCard(txt);
        hex = Pc3Engine.toHex(card.pubKey).toLowerCase();
        name = card.displayName;
        port = card.port;
      }
      if (hex.length != 64 || hex == me.pubHex.toLowerCase()) return;
      final peer = DiscoveredPeer(
        pubHex: hex,
        name: name,
        ip: dg.address.address,
        port: port,
        seenAt: DateTime.now().millisecondsSinceEpoch ~/ 1000,
      );
      _nearby[hex] = peer;
      onPeerDiscovered?.call(peer);
    } catch (_) {}
  }

  Future<void> _sendDiscoveryBeacon() async {
    final me = store.me;
    final ds = _discSock;
    if (me == null || ds == null) return;
    try {
      final payload = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'pub': me.pubHex,
            'name': me.displayName,
            'port': listenPort,
          }),
        ),
      );
      final targets = await DirectNet.getSubnetBroadcastAddresses();
      for (final addr in targets) {
        try {
          ds.send(payload, addr, discoveryPort);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /* ==================== TCP SERVER & FRAMING ==================== */

  void _onIncomingSocket(Socket sock) {
    unawaited(sock.done.catchError((_) {}));
    final rip = sock.remoteAddress.address.split('%').first;
    final cur = _ipConnCounts[rip] ?? 0;
    if (_totalIncomingConns >= _maxIncomingConns || cur >= _maxIncomingPerIp) {
      sock.destroy();
      return;
    }
    _totalIncomingConns++;
    _ipConnCounts[rip] = cur + 1;
    unawaited(
      _handleClientSocket(sock, null, false).whenComplete(() {
        _totalIncomingConns = max(0, _totalIncomingConns - 1);
        final c = _ipConnCounts[rip] ?? 0;
        if (c <= 1) {
          _ipConnCounts.remove(rip);
        } else {
          _ipConnCounts[rip] = c - 1;
        }
      }),
    );
  }

  void _writeFrame(Socket sock, int kind, Uint8List payload) {
    try {
      final hdr = Uint8List(5);
      final bd = ByteData.sublistView(hdr);
      bd.setUint32(0, 1 + payload.length, Endian.big);
      hdr[4] = kind & 0xFF;
      sock.add(hdr);
      if (payload.isNotEmpty) sock.add(payload);
    } catch (_) {}
  }

  Future<void> _handleClientSocket(
    Socket sock,
    String? initialPeerId,
    bool initialHandshakeDone, {
    Stream<Uint8List>? streamOverride,
  }) async {
    var peerId = initialPeerId;
    var hsDone = initialHandshakeDone;
    final remoteIp = sock.remoteAddress.address.split('%').first;
    final buf = BytesBuilder(copy: false);

    try {
      await for (final chunk in (streamOverride ?? sock)) {
        buf.add(chunk);
        while (buf.isNotEmpty) {
          final bytes = buf.takeBytes();
          if (bytes.length < 4) {
            buf.add(bytes);
            break;
          }
          final total = ByteData.sublistView(bytes, 0, 4).getUint32(0, Endian.big);
          final maxLen = (hsDone || peerId != null) ? _maxAuthFrame : _maxPreAuthFrame;
          if (total < 1 || total > maxLen) {
            sock.destroy();
            return;
          }
          if (bytes.length < 4 + total) {
            buf.add(bytes);
            break;
          }
          final kind = bytes[4];
          final payload = Uint8List.fromList(Uint8List.sublistView(bytes, 5, 4 + total));
          if (bytes.length > 4 + total) {
            buf.add(Uint8List.sublistView(bytes, 4 + total));
          }

          if (kind == frameKeepalive) continue;
          if (kind == frameAutoHandshake) {
            final me = store.me;
            if (me == null) continue;
            var rawHs = utf8.decode(payload, allowMalformed: true);
            var otConsumed = false;
            if (rawHs.startsWith('OT:')) {
              final nl = rawHs.indexOf('\n');
              if (nl > 3) {
                final tok = rawHs.substring(3, nl).trim();
                rawHs = rawHs.substring(nl + 1);
                if (!store.consumeOneTimeToken(tok)) {
                  sock.destroy();
                  return;
                }
                otConsumed = true;
              }
            }
            try {
              final peerCard = Pc3Engine.importContactCard(rawHs);
              final sid = Pc3Engine.toHex(peerCard.pubKey);
              final existed = store.findContact(sid) != null;
              if (!existed && !otConsumed) {
                sock.destroy();
                return;
              }
              final eps = List<String>.from(peerCard.endpoints);
              if (remoteIp.isNotEmpty) {
                final epStr = remoteIp.contains(':') ? '[$remoteIp]' : remoteIp;
                if (!eps.contains(epStr)) eps.insert(0, epStr);
              }
              final c = store.upsertContact(
                peerCard.pubKey,
                peerCard.displayName,
                peerCard.port,
                eps,
              );
              peerId = c.id;
              if (!hsDone) {
                hsDone = true;
                final myCard = exportMyContactCard();
                _writeFrame(
                  sock,
                  frameAutoHandshake,
                  Uint8List.fromList(utf8.encode(myCard)),
                );
              }
              _registerSocket(c.id, sock);
              if (!existed) onContactAdded?.call(c);
              onPeerStatusChanged?.call(c.id);
              _sendPqSyncAsync(peerCard.pubKey, false);
            } catch (_) {}
            continue;
          }

          if (kind == framePersian) {
            final wireText = utf8.decode(payload, allowMalformed: true);
            final sid = _openAndDispatchWire(wireText, remoteIp, false);
            if (sid != null && peerId == null) {
              peerId = sid;
              _registerSocket(sid, sock);
            }
          }
        }
      }
    } catch (_) {
    } finally {
      if (peerId != null && identical(_peers[peerId], sock)) {
        _peers.remove(peerId);
        onPeerStatusChanged?.call(peerId);
      }
      try {
        sock.destroy();
      } catch (_) {}
    }
  }

  void _registerSocket(String peerId, Socket sock) {
    unawaited(sock.done.catchError((_) {}));
    final old = _peers.putIfAbsent(peerId, () => sock);
    if (!identical(old, sock)) {
      _peers[peerId] = sock;
      try {
        old.destroy();
      } catch (_) {}
    }
    onPeerStatusChanged?.call(peerId);
    unawaited(_flushPendingOutbox(peerId));
    _sendSyncHaveAsync(peerId);
  }

  /* ==================== BRIDGE CLIENT ==================== */

  void reconnectBridge() {
    isBridgeConnected = false;
    try {
      _bridgeSock?.destroy();
    } catch (_) {}
    _bridgeSock = null;
    if (store.prefs.bridgeHost.trim().isEmpty) {
      bridgeStatus = 'Disabled';
      onPeerStatusChanged?.call('');
      return;
    }
    if (!_bridgeLoopActive) {
      _startBridgeLoop();
    }
  }

  void _startBridgeLoop() {
    if (_bridgeLoopActive) return;
    _bridgeLoopActive = true;
    unawaited(_bridgeLoop());
  }

  Future<void> _bridgeLoop() async {
    while (_running && store.prefs.bridgeHost.trim().isNotEmpty) {
      final me = store.me;
      if (me == null) {
        await Future<void>.delayed(const Duration(seconds: 2));
        continue;
      }
      final (host, port) = _parseHostPort(
        store.prefs.bridgeHost.trim(),
        SottoId.defaultBridgePort,
      );
      bridgeStatus = 'Connecting to $host:$port...';
      onPeerStatusChanged?.call('');

      Socket? sock;
      try {
        sock = await Socket.connect(host, port, timeout: const Duration(seconds: 4));
        _bridgeSock = sock;
        final reg = jsonEncode({
          'pub': me.pubHex,
          'tag': getMyBridgeTag(),
          'sec': store.prefs.bridgeSecret.trim(),
        });
        _writeFrame(sock, frameBridgeRegister, Uint8List.fromList(utf8.encode(reg)));

        final buf = BytesBuilder(copy: false);
        await for (final chunk in sock) {
          buf.add(chunk);
          while (buf.isNotEmpty) {
            final bytes = buf.takeBytes();
            if (bytes.length < 4) {
              buf.add(bytes);
              break;
            }
            final total = ByteData.sublistView(bytes, 0, 4).getUint32(0, Endian.big);
            if (total < 1 || total > _maxAuthFrame) {
              sock.destroy();
              break;
            }
            if (bytes.length < 4 + total) {
              buf.add(bytes);
              break;
            }
            final fk = bytes[4];
            final pl = Uint8List.fromList(Uint8List.sublistView(bytes, 5, 4 + total));
            if (bytes.length > 4 + total) {
              buf.add(Uint8List.sublistView(bytes, 4 + total));
            }

            if (fk == frameBridgeChallenge) {
              final ch = jsonDecode(utf8.decode(pl)) as Map<String, dynamic>;
              final bpubHex = (ch['bpub'] as String?) ?? '';
              _bridgeChalNonce = (ch['nonce'] as String?) ?? '';
              final bpub = Pc3Engine.fromHex(bpubHex);
              if (bpub.length == 32 && _bridgeChalNonce.isNotEmpty) {
                final ss = X25519.sharedSecret(me.privKey, bpub);
                final proof = CryptoPrimitives.hmacSha256(
                  ss,
                  Uint8List.fromList(
                    utf8.encode('SOTTO-BRIDGE-AUTH-V1|$_bridgeChalNonce|${me.pubHex}'),
                  ),
                );
                _writeFrame(
                  sock,
                  frameBridgeAuth,
                  Uint8List.fromList(
                    utf8.encode(jsonEncode({'proof': Pc3Engine.toHex(proof)})),
                  ),
                );
              }
            } else if (fk == frameBridgeAck) {
              final ack = jsonDecode(utf8.decode(pl)) as Map<String, dynamic>;
              if (ack['ok'] == true && !isBridgeConnected) {
                isBridgeConnected = true;
                bridgeStatus = 'Connected ($host:$port)';
                onPeerStatusChanged?.call('');
                unawaited(_flushPendingOutbox(null));
              }
            } else if (fk == frameBridgeRoute) {
              final rt = jsonDecode(utf8.decode(pl)) as Map<String, dynamic>;
              final fromPub = (rt['from'] as String?) ?? '';
              final innerFk = (rt['fk'] as num?)?.toInt() ?? 0;
              final innerBytes = base64.decode((rt['b64'] as String?) ?? '');
              unawaited(
                _handleExternalFrame('bridge', null, fromPub, innerFk, innerBytes),
              );
            }
          }
        }
      } catch (_) {
        bridgeStatus = 'Unreachable ($host:$port)';
      } finally {
        isBridgeConnected = false;
        try {
          sock?.destroy();
        } catch (_) {}
        if (identical(_bridgeSock, sock)) _bridgeSock = null;
        onPeerStatusChanged?.call('');
      }
      if (!_running || store.prefs.bridgeHost.trim().isEmpty) break;
      await Future<void>.delayed(const Duration(seconds: 4));
    }
    _bridgeLoopActive = false;
  }

  bool _sendViaBridge(String targetIdOrTag, int innerFk, Uint8List payload) {
    final sock = _bridgeSock;
    final me = store.me;
    if (!isBridgeConnected || sock == null || me == null) return false;
    final rt = jsonEncode({
      'to': targetIdOrTag.toLowerCase(),
      'from': me.pubHex,
      'fk': innerFk,
      'b64': base64.encode(payload),
    });
    _writeFrame(sock, frameBridgeRoute, Uint8List.fromList(utf8.encode(rt)));
    return true;
  }

  /* ==================== CONNECT & HANDSHAKE ==================== */

  Future<ContactRecord> connectByAddress(String rawAddress) async {
    final me = store.me;
    if (me == null) throw StateError('Identity not initialized yet.');
    final clean = rawAddress.trim();
    if (clean.isEmpty) {
      throw ArgumentError('Enter an invite ID, contact card, or address.');
    }

    // Check if it's a compact signed Contact Card (~L4:...)
    if (clean.startsWith('~L4:')) {
      final card = Pc3Engine.importContactCard(clean);
      final c = store.upsertContact(card.pubKey, card.displayName, card.port, card.endpoints);
      onContactAdded?.call(c);
      _sendPqSyncAsync(card.pubKey, false);
      return c;
    }

    String? oneTimeToken;
    String? expectedPubHex;
    String? expectedKeyHashHex;
    var targetPort = 48291;
    var targetHost = clean;

    if (SottoId.looksLike(clean)) {
      if (clean.toLowerCase().startsWith('sotto:')) {
        // Explicit v2 checksum validation with clear error message (never crash or mis-connect)
        final v2 = SottoId.decodeV2(clean);
        final existing = store.contacts.where((c) {
          if (c.isSelf) return false;
          final pub = Pc3Engine.fromHex(c.pubHex);
          final pq = c.pc4.hasPeerPqEk ? Pc3Engine.fromHex(c.pc4.peerPqEkHex) : null;
          return SottoId.matchesFingerprint20(v2.fingerprint20Hex, pub, pqEk: pq);
        }).firstOrNull;
        if (existing != null) return existing;
        throw FormatException(
          'Valid Sotto ID v2 (${v2.fingerprint20Hex.substring(0, 8)}…), awaiting first-contact Rendezvous/LAN discovery.',
        );
      }
      final dec = SottoId.tryDecode(clean);
      if (dec == null) {
        throw const FormatException('Invalid invite ID or checksum mismatch.');
      }
      _log('Connecting via SOT-ID kind=${dec.kind} host=${dec.host}:${dec.port}');
      oneTimeToken = dec.oneTimeToken;
      expectedPubHex = dec.pubHex;
      expectedKeyHashHex = dec.keyHashHex;
      if (dec.kind == 'universal') {
        return _connectViaUniversalInvite(
          dec.pubHex ?? '',
          dec.host,
          dec.port,
          oneTimeToken,
        );
      }
      if (dec.kind == 'bridge') {
        return _connectViaBridgeInvite(
          dec.host,
          dec.port,
          dec.peerTag ?? '',
          oneTimeToken,
          expectedPubHex,
          expectedKeyHashHex,
        );
      }
      if (dec.kind == 'dht') {
        return _connectViaDhtInvite(
          dec.dhtHashHex ?? '',
          dec.host,
          dec.port,
          oneTimeToken,
          expectedPubHex,
          expectedKeyHashHex,
        );
      }
      if (dec.kind == 'dual') {
        try {
          return await _connectDirect(
            dec.host,
            dec.port,
            oneTimeToken,
            expectedPubHex,
            expectedKeyHashHex,
          );
        } catch (e) {
          _log('Dual-stack direct IPv6 failed ($e); falling back to DHT');
        }
        return _connectViaDhtInvite(
          dec.dhtHashHex ?? '',
          '',
          0,
          oneTimeToken,
          expectedPubHex,
          expectedKeyHashHex,
        );
      }
      targetHost = dec.host;
      targetPort = dec.port;
    } else {
      var s = clean;
      if (s.toLowerCase().startsWith('sotto://')) s = s.substring(8);
      if (s.toLowerCase().startsWith('obsidian://')) s = s.substring(11);
      final q = s.indexOf('?');
      if (q >= 0) {
        final qs = s.substring(q + 1);
        s = s.substring(0, q);
        for (final part in qs.split('&')) {
          if (part.toLowerCase().startsWith('ot=')) {
            oneTimeToken = part.substring(3).trim();
          }
        }
      }
      final (h, p) = _parseHostPort(s.replaceAll('/', ''), 48291);
      targetHost = h;
      targetPort = p;
    }

    try {
      return await _connectDirect(
        targetHost,
        targetPort,
        oneTimeToken,
        expectedPubHex,
        expectedKeyHashHex,
      );
    } catch (e) {
      _log('Direct TCP to $targetHost:$targetPort failed ($e); trying UDP fallback');
      final udpRes = await _tryUdpHandshake(
        targetHost,
        targetPort,
        oneTimeToken,
        expectedPubHex,
        expectedKeyHashHex,
      );
      if (udpRes != null) return udpRes;
      rethrow;
    }
  }

  Future<ContactRecord> _connectDirect(
    String host,
    int port,
    String? oneTimeToken,
    String? expectedPubHex,
    String? expectedKeyHashHex,
  ) async {
    final sock = await Socket.connect(
      host,
      port,
      timeout: const Duration(milliseconds: 3500),
    );
    final myCard = exportMyContactCard();
    final hsPayload = (oneTimeToken != null && oneTimeToken.isNotEmpty)
        ? 'OT:$oneTimeToken\n$myCard'
        : myCard;
    _writeFrame(
      sock,
      frameAutoHandshake,
      Uint8List.fromList(utf8.encode(hsPayload)),
    );

    final replyCompleter = Completer<Uint8List>();
    final buf = BytesBuilder(copy: false);
    final postHsStream = StreamController<Uint8List>();
    var hsFinished = false;
    sock.listen((chunk) {
      if (hsFinished) {
        if (!postHsStream.isClosed) postHsStream.add(chunk);
        return;
      }
      buf.add(chunk);
      final bytes = buf.takeBytes();
      if (bytes.length < 4) {
        buf.add(bytes);
        return;
      }
      final total = ByteData.sublistView(bytes, 0, 4).getUint32(0, Endian.big);
      if (bytes.length < 4 + total) {
        buf.add(bytes);
        return;
      }
      hsFinished = true;
      final fk = bytes[4];
      final pl = Uint8List.fromList(Uint8List.sublistView(bytes, 5, 4 + total));
      if (bytes.length > 4 + total && !postHsStream.isClosed) {
        postHsStream.add(Uint8List.fromList(Uint8List.sublistView(bytes, 4 + total)));
      }
      if (fk != frameAutoHandshake) {
        if (!replyCompleter.isCompleted) {
          replyCompleter.completeError(const FormatException('Invalid handshake reply'));
        }
      } else {
        if (!replyCompleter.isCompleted) replyCompleter.complete(pl);
      }
    }, onError: (Object e) {
      if (!replyCompleter.isCompleted) replyCompleter.completeError(e);
      if (!postHsStream.isClosed) postHsStream.addError(e);
    }, onDone: () {
      if (!replyCompleter.isCompleted) {
        replyCompleter.completeError(const SocketException('Connection closed'));
      }
      if (!postHsStream.isClosed) postHsStream.close();
    });

    final reply = await replyCompleter.future.timeout(const Duration(seconds: 4));
    final peerCard = Pc3Engine.importContactCard(utf8.decode(reply));
    if (!SottoId.matchesExpectedKey(peerCard.pubKey, expectedPubHex, expectedKeyHashHex)) {
      sock.destroy();
      throw StateError('Contact public key does not match invite (possible MITM)');
    }
    final eps = List<String>.from(peerCard.endpoints);
    if (!eps.contains(host)) eps.insert(0, host);
    final contact = store.upsertContact(
      peerCard.pubKey,
      peerCard.displayName,
      peerCard.port,
      eps,
    );
    _registerSocket(contact.id, sock);
    unawaited(_handleClientSocket(sock, contact.id, true, streamOverride: postHsStream.stream));
    onContactAdded?.call(contact);
    _sendMyProfileTo(contact);
    return contact;
  }

  Future<ContactRecord> _connectViaUniversalInvite(
    String targetPubHex,
    String directHost,
    int directPort,
    String? otToken,
  ) async {
    final me = store.me!;
    final targetPub = Pc3Engine.fromHex(targetPubHex);
    if (targetPub.length != 32) throw const FormatException('Invalid invite key');

    if (directHost.isNotEmpty) {
      try {
        return await _connectDirect(directHost, directPort, otToken, targetPubHex, null);
      } catch (_) {}
    }

    final hsJson = jsonEncode({
      't': 'hs',
      'name': me.displayName,
      'bio': store.prefs.bio,
      'avatar': store.prefs.avatarB64,
      'port': listenPort,
      'eps': buildMyEndpoints().join(','),
      'ot': otToken ?? '',
      'pqek': _getMyPqEkB64(),
      'reply': false,
    });
    final wire = _sealSmart(targetPub, 5, Uint8List.fromList(utf8.encode(hsJson)));

    final waiter = Completer<ContactRecord?>();
    _hsWaiter = waiter;
    _hsExpectedPubHex = targetPubHex;
    _hsExpectedKeyHashHex = null;
    try {
      final ok = await relay.publishBlindContent(targetPub, wire, timeoutMs: 3500);
      if (store.prefs.dhtEnabled) {
        unawaited(() async {
          try {
            final h20 = DhtP2p.computePeerDhtHash(targetPub);
            final found = await dht.lookupPeersByPrefix(h20, timeoutMs: 2200);
            if (found.isNotEmpty) {
              await dht.knockAndSendReliable(
                h20,
                found,
                framePersian,
                Uint8List.fromList(utf8.encode(wire)),
                timeoutMs: 4500,
              );
            }
          } catch (_) {}
        }());
      }
      final res = await waiter.future.timeout(
        const Duration(milliseconds: 5500),
        onTimeout: () => null,
      );
      if (res != null) {
        if (LocalStore.isPlaceholderName(res.name)) {
          _scheduleFastProfileSync(res);
        }
        return res;
      }
      if (ok) {
        final fallback = store.prefs.language == 'fa'
            ? 'مخاطب ${targetPubHex.substring(0, 6)}'
            : 'Contact ${targetPubHex.substring(0, 6)}';
        final c = store.upsertContact(
          targetPub,
          fallback,
          directPort,
          directHost.isNotEmpty ? [directHost] : [],
        );
        onContactAdded?.call(c);
        _scheduleFastProfileSync(c);
        return c;
      }
      throw const SocketException('Could not reach contact via direct TCP, DHT, or blind relays.');
    } finally {
      _hsWaiter = null;
    }
  }

  Future<ContactRecord> _connectViaDhtInvite(
    String dhtHashHex,
    String hintHost,
    int hintPort,
    String? otToken,
    String? expectedPubHex,
    String? expectedKeyHashHex,
  ) async {
    final myCard = exportMyContactCard();
    final hsPayload = (otToken != null && otToken.isNotEmpty)
        ? 'OT:$otToken\n$myCard'
        : myCard;

    final candidates = <UdpEndpoint>[];
    if (hintHost.isNotEmpty && hintPort > 0) {
      final parsed = InternetAddress.tryParse(hintHost);
      if (parsed != null && parsed.type == InternetAddressType.IPv4) {
        candidates.add(UdpEndpoint(parsed, hintPort));
      } else {
        try {
          final addrs = await InternetAddress.lookup(
            hintHost,
            type: InternetAddressType.IPv4,
          );
          if (addrs.isNotEmpty) candidates.add(UdpEndpoint(addrs.first, hintPort));
        } catch (_) {}
      }
    }
    final h20 = Pc3Engine.fromHex(dhtHashHex);
    if (h20.length == 20 && store.prefs.dhtEnabled) {
      final found = await dht.lookupPeersByPrefix(h20, timeoutMs: 3500);
      for (final ep in found) {
        if (!candidates.contains(ep)) candidates.add(ep);
      }
    }
    if (candidates.isEmpty) {
      throw const SocketException(
        'Contact was not found on Mainline DHT. Ensure DHT is enabled or use a Personal Bridge / Universal invite.',
      );
    }

    _log('DHT invite candidates: ${candidates.map((e) => e.key).join(", ")}');
    final waiter = Completer<ContactRecord?>();
    _hsWaiter = waiter;
    _hsExpectedPubHex = expectedPubHex;
    _hsExpectedKeyHashHex = expectedKeyHashHex;
    try {
      dht.boostKnockWatch(durationSec: 45);
      final hsBytes = Uint8List.fromList(utf8.encode(hsPayload));
      unawaited(
        dht.knockAndSendReliable(
          h20.length == 20 ? h20 : null,
          candidates,
          frameAutoHandshake,
          hsBytes,
          timeoutMs: 7500,
        ),
      );
      final res = await waiter.future.timeout(
        const Duration(seconds: 9),
        onTimeout: () => null,
      );
      if (res != null) return res;
      throw SocketException(
        'Contact found on DHT (${candidates.first.key}), but symmetric CGNAT blocked direct UDP hole-punching. Try a Universal (relay) invite, Personal Bridge, or signed Contact Card.',
      );
    } finally {
      _hsWaiter = null;
    }
  }

  Future<ContactRecord?> _tryUdpHandshake(
    String host,
    int port,
    String? otToken,
    String? expectedPubHex,
    String? expectedKeyHashHex,
  ) async {
    try {
      final addrs = await InternetAddress.lookup(host, type: InternetAddressType.IPv4);
      if (addrs.isEmpty) return null;
      final ep = UdpEndpoint(addrs.first, port);
      final myCard = exportMyContactCard();
      final hsPayload = (otToken != null && otToken.isNotEmpty)
          ? 'OT:$otToken\n$myCard'
          : myCard;
      final waiter = Completer<ContactRecord?>();
      _hsWaiter = waiter;
      _hsExpectedPubHex = expectedPubHex;
      _hsExpectedKeyHashHex = expectedKeyHashHex;
      try {
        final ok = await dht.sendReliableFrame(
          ep,
          frameAutoHandshake,
          Uint8List.fromList(utf8.encode(hsPayload)),
          timeoutMs: 3000,
        );
        if (!ok) return null;
        return await waiter.future.timeout(
          const Duration(milliseconds: 4000),
          onTimeout: () => null,
        );
      } finally {
        _hsWaiter = null;
      }
    } catch (_) {
      return null;
    }
  }

  Future<ContactRecord> _connectViaBridgeInvite(
    String bridgeHost,
    int bridgePort,
    String peerTag,
    String? otToken,
    String? expectedPubHex,
    String? expectedKeyHashHex,
  ) async {
    final addr = '$bridgeHost:$bridgePort';
    if (store.prefs.bridgeHost.trim().isEmpty) {
      store.prefs.bridgeHost = addr;
      store.save();
      reconnectBridge();
    }
    final deadline = DateTime.now().millisecondsSinceEpoch + 4000;
    while (!isBridgeConnected && DateTime.now().millisecondsSinceEpoch < deadline) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!isBridgeConnected) {
      throw SocketException('Could not connect to personal bridge $addr');
    }
    final myCard = exportMyContactCard();
    final hsPayload = (otToken != null && otToken.isNotEmpty)
        ? 'OT:$otToken\n$myCard'
        : myCard;
    final ok = _sendViaBridge(
      peerTag,
      frameAutoHandshake,
      Uint8List.fromList(utf8.encode(hsPayload)),
    );
    if (!ok) throw const SocketException('Bridge handshake send failed');
    final waiter = Completer<ContactRecord?>();
    _hsWaiter = waiter;
    _hsExpectedPubHex = expectedPubHex;
    _hsExpectedKeyHashHex = expectedKeyHashHex;
    try {
      final res = await waiter.future.timeout(
        const Duration(seconds: 6),
        onTimeout: () => null,
      );
      if (res != null) return res;
      throw SocketException('No reply from contact via bridge $addr');
    } finally {
      _hsWaiter = null;
    }
  }

  Future<void> _handleExternalFrame(
    String transport,
    UdpEndpoint? udpRemote,
    String fromPubHint,
    int fk,
    Uint8List payload,
  ) async {
    final remoteIp = udpRemote?.address.address ?? '';
    if (fk == frameAutoHandshake) {
      final me = store.me;
      if (me == null) return;
      var rawHs = utf8.decode(payload, allowMalformed: true);
      var otConsumed = false;
      if (rawHs.startsWith('OT:')) {
        final nl = rawHs.indexOf('\n');
        if (nl > 3) {
          final tok = rawHs.substring(3, nl).trim();
          rawHs = rawHs.substring(nl + 1);
          if (!store.consumeOneTimeToken(tok)) {
            _log('Rejected $transport handshake: invalid/expired burn token');
            return;
          }
          otConsumed = true;
        }
      }
      try {
        final peerCard = Pc3Engine.importContactCard(rawHs);
        final sid = Pc3Engine.toHex(peerCard.pubKey);
        final existed = store.findContact(sid) != null;
        final waiter = _hsWaiter;
        final isExpectedReply = waiter != null &&
            !waiter.isCompleted &&
            SottoId.matchesExpectedKey(
              peerCard.pubKey,
              _hsExpectedPubHex,
              _hsExpectedKeyHashHex,
            );
        if (!existed && !otConsumed && !isExpectedReply) {
          _log('Rejected unsolicited $transport handshake from ${sid.substring(0, 8)}');
          return;
        }
        final eps = List<String>.from(peerCard.endpoints);
        if (remoteIp.isNotEmpty) {
          final epStr = remoteIp.contains(':') ? '[$remoteIp]' : remoteIp;
          if (!eps.contains(epStr)) eps.insert(0, epStr);
        }
        final c = store.upsertContact(
          peerCard.pubKey,
          peerCard.displayName,
          peerCard.port,
          eps,
        );
        if (udpRemote != null) _udpPeers[c.id] = udpRemote;
        if (waiter != null && !waiter.isCompleted) {
          if (isExpectedReply) {
            waiter.complete(c);
          } else {
            _log('Rejected $transport handshake: key mismatch (possible MITM)');
            return;
          }
        } else {
          final myCard = Uint8List.fromList(utf8.encode(exportMyContactCard()));
          if (transport == 'udp' && udpRemote != null) {
            unawaited(dht.sendReliableFrame(udpRemote, frameAutoHandshake, myCard));
          } else if (transport == 'bridge' && fromPubHint.isNotEmpty) {
            _sendViaBridge(fromPubHint, frameAutoHandshake, myCard);
          }
        }
        if (!existed) onContactAdded?.call(c);
        onPeerStatusChanged?.call(c.id);
        _sendPqSyncAsync(peerCard.pubKey, false);
        _log('Accepted $transport handshake from ${c.name} (${c.id.substring(0, 8)})');
      } catch (e) {
        _log('Failed parsing $transport handshake: $e');
      }
      return;
    }

    if (fk == framePersian) {
      final wireText = utf8.decode(payload, allowMalformed: true);
      final sid = _openAndDispatchWire(wireText, remoteIp, transport == 'bridge');
      if (sid != null && udpRemote != null) {
        _udpPeers[sid] = udpRemote;
      }
    }
  }

  /* ==================== CRYPTO DISPATCH ==================== */

  final Set<String> _compactPeers = <String>{};

  String _sealSmart(
    Uint8List peerPub,
    int kind,
    Uint8List plaintext, {
    bool forcePqRekey = false,
  }) {
    final me = store.me!;
    final pid = Pc3Engine.toHex(peerPub);
    final st = store.getOrCreatePc4State(pid);
    final wire = Pc4Engine.sealForPeerSmart(
      me,
      peerPub,
      st,
      kind,
      plaintext,
      forcePqRekey: forcePqRekey,
      forceCompact: _compactPeers.contains(pid),
    );
    if (st != null && st.hasPeerPqEk) store.save();
    return wire;
  }

  void _handleBlindRelayIncoming(String opaqueWireText) {
    _openAndDispatchWire(opaqueWireText, '', true);
  }

  String? _openAndDispatchWire(String opaqueWireText, String remoteIp, bool viaRelay) {
    final me = store.me;
    if (me == null || opaqueWireText.isEmpty) return null;
    final res = Pc4Engine.openFromWireSmart(
      me,
      opaqueWireText,
      (pid) => store.getOrCreatePc4State(pid),
    );
    if (res.isReplay) return null;
    if (res.needPqSync) {
      if (res.senderPub.length == 32) _sendPqSyncAsync(res.senderPub, false);
      return null;
    }
    if (!res.ok) return null;
    if (!res.usedPc4) {
      final h = CryptoPrimitives.toHex(
        CryptoPrimitives.sha256(Uint8List.fromList(utf8.encode(opaqueWireText))),
      );
      if (store.checkAndRecordPc3Hash(h)) return null;
    }
    final sid = Pc3Engine.toHex(res.senderPub);
    if (res.kind != 3) {
      if (opaqueWireText.trimLeft().startsWith('~L4:')) {
        _compactPeers.add(sid);
      } else {
        _compactPeers.remove(sid);
      }
    }
    final stCheck = store.findContact(sid);
    final ptStr = utf8.decode(res.plaintext, allowMalformed: true);
    if (!res.usedPc4 && stCheck != null && stCheck.pc4.peerConfirmedPc4) {
      if (!ptStr.contains('"t":"pq_sync"')) return null;
    }
    if (res.usedPc4) store.save();
    _processDecrypted(sid, res.senderPub, remoteIp, opaqueWireText, ptStr, viaRelay);
    return sid;
  }

  void _tryApplyPeerPqEk(ContactRecord? c, Map<String, dynamic> obj) {
    if (c == null) return;
    final b64 = (obj['pqek'] as String?) ?? '';
    if (b64.isEmpty) return;
    try {
      final ek = base64.decode(b64);
      final hadPrev = c.pc4.hasPeerPqEk;
      final prevHex = c.pc4.peerPqEkHex;
      if (Pc4Engine.setPeerPqEk(c.pc4, ek)) {
        if (hadPrev && prevHex.toLowerCase() != c.pc4.peerPqEkHex.toLowerCase()) {
          c.keyChangedWarning = true;
          final warn = MessageRecord(
            id: 'keychg_${DateTime.now().millisecondsSinceEpoch}',
            peerId: c.id,
            fromMe: false,
            kind: 'text',
            body: store.prefs.language == 'fa'
                ? '⚠️ کلید امنیتی این مخاطب تغییر کرده است. لطفاً کلمات ایمنی را بررسی کنید.'
                : 'Security key changed for this contact. Verify Safety Words before continuing.',
            timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
            delivered: true,
            acked: true,
          );
          store.addMessage(warn);
          onMessageReceived?.call(warn);
        }
        store.save();
        onPeerStatusChanged?.call(c.id);
      }
    } catch (_) {}
  }

  void _processDecrypted(
    String peerId,
    Uint8List senderPub,
    String remoteIp,
    String wireText,
    String jsonStr,
    bool viaRelay,
  ) {
    try {
      final obj = jsonDecode(jsonStr) as Map<String, dynamic>;
      final t = (obj['t'] as String?) ?? '';
      if (t != 'presence' && t != 'ack') {
        _peerExplicitOffline.remove(peerId);
        _peerOnlineUntilMs[peerId] = DateTime.now().millisecondsSinceEpoch + 22000;
        store.updateContactLastSeen(peerId, DateTime.now().millisecondsSinceEpoch ~/ 1000);
      }

      switch (t) {
        case 'presence':
          final st = (obj['st'] as String?) ?? 'online';
          final ts = (obj['ts'] as num?)?.toInt() ??
              (DateTime.now().millisecondsSinceEpoch ~/ 1000);
          if (st == 'offline') {
            _peerOnlineUntilMs.remove(peerId);
            _peerExplicitOffline.add(peerId);
          } else {
            _peerExplicitOffline.remove(peerId);
            _peerOnlineUntilMs[peerId] = DateTime.now().millisecondsSinceEpoch + 22000;
          }
          store.updateContactLastSeen(peerId, ts);
          onPeerStatusChanged?.call(peerId);
          break;
        case 'grp_msg':
          final gid = (obj['gid'] as String?) ?? '';
          final gname = (obj['gname'] as String?) ?? '';
          final mid = (obj['id'] as String?) ?? _generateUuid();
          final body = (obj['body'] as String?) ?? '';
          final ts = (obj['ts'] as num?)?.toInt() ??
              (DateTime.now().millisecondsSinceEpoch ~/ 1000);
          if (gid.isNotEmpty && body.isNotEmpty && messageDedup.markIfNew(mid)) {
            var grp = store.findContact(gid);
            if (grp == null) {
              grp = ContactRecord(
                id: gid,
                name: gname.isNotEmpty ? gname : 'Group',
                pubHex: gid.replaceFirst('grp_', ''),
                chatType: 'group',
                groupMemberPubHexes: [if (store.me != null) store.me!.pubHex, peerId],
                lastSeen: ts,
              );
              store.contacts.add(grp);
              onContactAdded?.call(grp);
            }
            final grpMsg = MessageRecord(
              id: mid,
              peerId: gid,
              fromMe: false,
              kind: 'text',
              body: body,
              timestamp: ts,
              delivered: true,
              acked: true,
              read: activeChatPeerId == gid,
            );
            store.addMessage(grpMsg);
            if (activeChatPeerId != gid) {
              grp.unread++;
              store.save();
            }
            onMessageReceived?.call(grpMsg);
          }
          break;
        case 'read':
          var changed = false;
          final ids = obj['ids'];
          if (ids is List) {
            for (final x in ids) {
              final s = '$x';
              if (s.isNotEmpty) {
                store.markRead(s);
                changed = true;
              }
            }
          }
          if (obj['all'] == true) {
            store.markAllSentReadForPeer(peerId);
            changed = true;
          }
          if (changed) onMessageUpdated?.call(peerId);
          break;
        case 'typing':
          _peerTypingUntilMs[peerId] = DateTime.now().millisecondsSinceEpoch + 4500;
          onPeerStatusChanged?.call(peerId);
          break;
        case 'react':
          final mid = (obj['id'] as String?) ?? '';
          if (mid.isNotEmpty) {
            store.setMessageReaction(mid, (obj['em'] as String?) ?? '');
            onMessageUpdated?.call(peerId);
          }
          break;
        case 'edit':
          final mid = (obj['id'] as String?) ?? '';
          if (mid.isNotEmpty) {
            store.editMessageBody(mid, (obj['body'] as String?) ?? '');
            onMessageUpdated?.call(peerId);
          }
          break;
        case 'del':
          final mid = (obj['id'] as String?) ?? '';
          if (mid.isNotEmpty) {
            store.markMessageDeletedForEveryone(mid);
            onMessageUpdated?.call(peerId);
          }
          break;
        case 'profile':
          store.updateContactProfile(
            peerId,
            obj['name'] as String?,
            obj.containsKey('bio') ? (obj['bio'] as String?) : null,
            (obj['avatar'] as String?)?.isNotEmpty == true ? obj['avatar'] as String : null,
          );
          onPeerStatusChanged?.call(peerId);
          break;
        case 'pq_sync':
          final c = store.findContact(peerId) ?? store.upsertContact(senderPub, '', 48291, []);
          _tryApplyPeerPqEk(c, obj);
          if (obj['reply'] != true) _sendPqSyncAsync(senderPub, true);
          onPeerStatusChanged?.call(peerId);
          break;
        case 'hello':
          final eps = remoteIp.isNotEmpty
              ? [remoteIp.contains(':') ? '[$remoteIp]' : remoteIp]
              : <String>[];
          final hName = (obj['name'] as String?) ?? '';
          final c = store.upsertContact(
            senderPub,
            hName,
            (obj['port'] as num?)?.toInt() ?? 48291,
            eps,
          );
          if (obj.containsKey('bio') || obj.containsKey('avatar')) {
            store.updateContactProfile(
              peerId,
              hName.isNotEmpty ? hName : null,
              obj.containsKey('bio') ? (obj['bio'] as String?) : null,
              (obj['avatar'] as String?)?.isNotEmpty == true ? obj['avatar'] as String : null,
            );
          }
          final hadPq = c.pc4.hasPeerPqEk;
          _tryApplyPeerPqEk(c, obj);
          if (!hadPq && c.pc4.hasPeerPqEk) _sendPqSyncAsync(senderPub, true);
          if (obj['wantProfile'] == true && store.me != null) {
            _sendMyProfileTo(c);
          }
          onPeerStatusChanged?.call(peerId);
          break;
        case 'hs':
          final ot = (obj['ot'] as String?) ?? '';
          final isReply = obj['reply'] == true;
          if (!isReply && ot.isNotEmpty && !store.consumeOneTimeToken(ot)) return;
          final hEps = ((obj['eps'] as String?) ?? '')
              .split(',')
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .toList();
          if (remoteIp.isNotEmpty) {
            final epStr = remoteIp.contains(':') ? '[$remoteIp]' : remoteIp;
            if (!hEps.contains(epStr)) hEps.insert(0, epStr);
          }
          final existed = store.findContact(peerId) != null;
          final hsName = (obj['name'] as String?) ?? '';
          final c = store.upsertContact(
            senderPub,
            hsName,
            (obj['port'] as num?)?.toInt() ?? 48291,
            hEps,
          );
          if (obj.containsKey('bio') || obj.containsKey('avatar')) {
            store.updateContactProfile(
              c.id,
              hsName.isNotEmpty ? hsName : null,
              obj.containsKey('bio') ? (obj['bio'] as String?) : null,
              (obj['avatar'] as String?)?.isNotEmpty == true ? obj['avatar'] as String : null,
            );
          }
          _tryApplyPeerPqEk(c, obj);
          final waiter = _hsWaiter;
          final matchedKey = SottoId.matchesExpectedKey(
            senderPub,
            _hsExpectedPubHex,
            _hsExpectedKeyHashHex,
          );
          if (waiter != null && !waiter.isCompleted && matchedKey) {
            waiter.complete(c);
          }
          if (!isReply && store.me != null) {
            final me = store.me!;
            final rep = jsonEncode({
              't': 'hs',
              'name': me.displayName,
              'bio': store.prefs.bio,
              'avatar': store.prefs.avatarB64,
              'port': listenPort,
              'eps': buildMyEndpoints().join(','),
              'ot': '',
              'pqek': _getMyPqEkB64(),
              'reply': true,
            });
            final repWire = _sealSmart(
              senderPub,
              5,
              Uint8List.fromList(utf8.encode(rep)),
              forcePqRekey: true,
            );
            unawaited(_deliverMultiPath(c, framePersian, Uint8List.fromList(utf8.encode(repWire))));
          }
          if (!existed) onContactAdded?.call(c);
          onPeerStatusChanged?.call(c.id);
          if (LocalStore.isPlaceholderName(c.name)) {
            _scheduleFastProfileSync(c);
          }
          _sendSyncHaveAsync(c.id, force: true);
          break;
        case 'sync_have':
          final remoteIds = <String>{};
          final ids = obj['ids'];
          if (ids is List) {
            for (final x in ids) {
              final s = '$x';
              if (s.isNotEmpty) remoteIds.add(s);
            }
          }
          final c = store.findContact(peerId);
          if (c != null && !c.isSelf) {
            _tryApplyPeerPqEk(c, obj);
            final missing = store.getSentMessagesMissingFrom(peerId, remoteIds, maxCount: 25);
            final me = store.me;
            if (missing.isNotEmpty && me != null) {
              final pPub = Pc3Engine.fromHex(c.pubHex);
              for (final m in missing) {
                final w = m.kind == 'text'
                    ? _sealSmart(
                        pPub,
                        2,
                        Uint8List.fromList(
                          utf8.encode(
                            jsonEncode({
                              't': 'msg',
                              'id': m.id,
                              'name': me.displayName,
                              'port': listenPort,
                              'body': m.body,
                              'ts': m.timestamp,
                            }),
                          ),
                        ),
                      )
                    : m.wireText;
                if (w.isEmpty) continue;
                unawaited(
                  _deliverMultiPath(
                    c,
                    framePersian,
                    Uint8List.fromList(utf8.encode(w)),
                    ackMsgId: m.id,
                  ),
                );
              }
            }
            _sendSyncHaveAsync(peerId);
          }
          break;
        case 'ack':
          final ackId = (obj['id'] as String?) ?? '';
          if (ackId.isNotEmpty) {
            final c = _ackWaiters[ackId];
            if (c != null && !c.isCompleted) c.complete(true);
            store.markAcked(ackId);
            transferEngine.markReceiverAcked(ackId);
            onMessageUpdated?.call(peerId);
          }
          break;
        case 'msg':
          final eps = remoteIp.isNotEmpty
              ? [remoteIp.contains(':') ? '[$remoteIp]' : remoteIp]
              : <String>[];
          final existed = store.findContact(peerId) != null;
          final c = store.upsertContact(
            senderPub,
            (obj['name'] as String?) ?? '',
            (obj['port'] as num?)?.toInt() ?? 48291,
            eps,
          );
          _tryApplyPeerPqEk(c, obj);
          _peerTypingUntilMs.remove(peerId);
          if (viaRelay) _tcpFailUntilMs[peerId] = DateTime.now().millisecondsSinceEpoch + 30000;
          final m = MessageRecord(
            id: (obj['id'] as String?) ?? _generateUuid(),
            peerId: peerId,
            fromMe: false,
            kind: 'text',
            body: (obj['body'] as String?) ?? '',
            replyToId: (obj['rid'] as String?) ?? '',
            replyToSender: (obj['rsnd'] as String?) ?? '',
            replyToBody: (obj['rbdy'] as String?) ?? '',
            wireText: wireText,
            timestamp: (obj['ts'] as num?)?.toInt() ??
                (DateTime.now().millisecondsSinceEpoch ~/ 1000),
            delivered: true,
          );
          final isNew = store.addMessage(m);
          if (!existed) onContactAdded?.call(c);
          _sendDeliveryAckAsync(peerId, senderPub, m.id, viaRelay);
          if (isNew) {
            if (activeChatPeerId == peerId) {
              store.markRead(m.id);
              store.clearUnread(peerId);
              sendReadReceipt(peerId, all: true, ids: [m.id]);
            } else {
              store.incrementUnread(peerId);
            }
            onMessageReceived?.call(m);
          }
          break;
        case 'file':
          unawaited(
            _handleIncomingFileAsync(
              peerId: peerId,
              senderPub: Uint8List.fromList(senderPub),
              remoteIp: remoteIp,
              obj: obj,
              viaRelay: viaRelay,
            ),
          );
          break;
        case 'intro':
          final fname = (obj['fname'] as String?) ?? 'Contact';
          final m = MessageRecord(
            id: (obj['id'] as String?) ?? _generateUuid(),
            peerId: peerId,
            fromMe: false,
            kind: 'intro',
            body: 'Contact card: $fname',
            introPubHex: (obj['fpub'] as String?) ?? '',
            introName: fname,
            introPort: (obj['fport'] as num?)?.toInt() ?? 48291,
            introEndpoints: (obj['feps'] as String?) ?? '',
            wireText: wireText,
            timestamp: (obj['ts'] as num?)?.toInt() ??
                (DateTime.now().millisecondsSinceEpoch ~/ 1000),
            delivered: true,
          );
          final isNew = store.addMessage(m);
          _sendDeliveryAckAsync(peerId, senderPub, m.id, viaRelay);
          if (isNew) {
            store.incrementUnread(peerId);
            onMessageReceived?.call(m);
          }
          break;
        case 'call':
          final c = store.findContact(peerId);
          onCallSignal?.call(
            CallSignal(
              peerId: peerId,
              peerName: (obj['name'] as String?) ?? c?.name ?? 'Contact',
              callId: (obj['callId'] as String?) ?? '',
              action: (obj['act'] as String?) ?? '',
            ),
          );
          break;
      }
    } catch (_) {}
  }

  /// Crash-proof, non-blocking incoming file/photo/voice handler:
  /// - Upserts contact just like `case 'msg'` so new senders appear immediately
  /// - Decodes base64 in a background Isolate (zero UI freeze / OOM spike)
  /// - Saves encrypted `.senc` media asynchronously
  /// - NEVER stores multi-MB wireText inside vault.pc3
  /// - Sends real device-level delivery ACK ONLY AFTER media is safely saved & added to store!
  Future<void> _handleIncomingFileAsync({
    required String peerId,
    required Uint8List senderPub,
    required String remoteIp,
    required Map<String, dynamic> obj,
    required bool viaRelay,
  }) async {
    try {
      final eps = remoteIp.isNotEmpty
          ? [remoteIp.contains(':') ? '[$remoteIp]' : remoteIp]
          : <String>[];
      final existed = store.findContact(peerId) != null;
      final c = store.upsertContact(
        senderPub,
        (obj['name'] as String?) ?? '',
        (obj['port'] as num?)?.toInt() ?? 48291,
        eps,
      );
      _tryApplyPeerPqEk(c, obj);
      if (viaRelay) {
        _tcpFailUntilMs[peerId] = DateTime.now().millisecondsSinceEpoch + 30000;
      }

      final fname = (obj['fname'] as String?) ?? 'file.bin';
      final rawB64 = (obj['data'] as String?) ?? '';
      if (rawB64.isEmpty) {
        _log('Dropped empty incoming file payload from ${peerId.substring(0, 8)}');
        return;
      }
      final data = await _decodeBase64InIsolate(rawB64);
      if (data.isEmpty) return;

      final saved = await store.saveMediaFileAsync(fname, data);
      if (saved.isEmpty) {
        _log('Failed saving incoming media $fname from ${peerId.substring(0, 8)}');
        return;
      }

      final m = MessageRecord(
        id: (obj['id'] as String?) ?? _generateUuid(),
        peerId: peerId,
        fromMe: false,
        kind: (obj['kind'] as String?) ?? 'file',
        body: (obj['body'] as String?) ?? '',
        fileName: fname,
        mime: (obj['mime'] as String?) ?? 'application/octet-stream',
        localPath: saved,
        fileSize: data.length,
        durationSec: (obj['dur'] as num?)?.toInt() ?? 0,
        replyToId: (obj['rid'] as String?) ?? '',
        replyToSender: (obj['rsnd'] as String?) ?? '',
        replyToBody: (obj['rbdy'] as String?) ?? '',
        wireText: '', // NEVER store multi-MB wireText inside vault.pc3!
        timestamp: (obj['ts'] as num?)?.toInt() ??
            (DateTime.now().millisecondsSinceEpoch ~/ 1000),
        delivered: true,
      );
      final isNew = store.addMessage(m);
      if (!existed) onContactAdded?.call(c);

      // Send device-level ACK ONLY AFTER file is safely persisted to disk & store!
      _sendDeliveryAckAsync(peerId, senderPub, m.id, viaRelay);

      if (isNew) {
        if (activeChatPeerId == peerId) {
          store.markRead(m.id);
          store.clearUnread(peerId);
          sendReadReceipt(peerId, all: false, ids: [m.id]);
        } else {
          store.incrementUnread(peerId);
        }
        onMessageReceived?.call(m);
        onMessageUpdated?.call(peerId);
      }
    } catch (e) {
      _log('Incoming file error from ${peerId.substring(0, 8)}: $e');
    }
  }

  /* ==================== DELIVERY & OUTBOX ==================== */

  Future<bool> _deliverMultiPath(
    ContactRecord contact,
    int frameKind,
    Uint8List payload, {
    String? ackMsgId,
    void Function(int sentChunks, int totalChunks)? onChunkProgress,
  }) async {
    if (contact.isSelf) return false;
    final sock = _peers[contact.id];
    if (sock != null) {
      Completer<bool>? ackWaiter;
      if (ackMsgId != null && frameKind == framePersian) {
        ackWaiter = Completer<bool>();
        _ackWaiters[ackMsgId] = ackWaiter;
      }
      _writeFrame(sock, frameKind, payload);
      if (ackWaiter == null) return true;
      final waitMs = payload.length > 65536 ? 8000 : 1200;
      final ok = await ackWaiter.future.timeout(
        Duration(milliseconds: waitMs),
        onTimeout: () => false,
      );
      _ackWaiters.remove(ackMsgId);
      if (ok) {
        onChunkProgress?.call(1, 1);
        return true;
      }
    }

    // Tier 2a: Cached live UDP peer (fast path)
    if (store.prefs.dhtEnabled) {
      final cached = _udpPeers[contact.id];
      if (cached != null &&
          await dht.sendReliableFrame(cached, frameKind, payload, timeoutMs: 1200)) {
        onChunkProgress?.call(1, 1);
        return true;
      }
    }

    // Tier 3: Personal Bridge
    if (isBridgeConnected && _sendViaBridge(contact.id, frameKind, payload)) {
      onChunkProgress?.call(1, 1);
      return true;
    }

    // Tier 4: Zero-Knowledge Decentralized Blind Relays (TCP 443 WSS)
    if (frameKind == framePersian && store.prefs.blindRelaysEnabled) {
      final peerPub = Pc3Engine.fromHex(contact.pubHex);
      final wireTxt = utf8.decode(payload, allowMalformed: true);
      if (await relay.publishBlindContent(
        peerPub,
        wireTxt,
        timeoutMs: 4500,
        onChunkProgress: onChunkProgress,
      )) {
        return true;
      }
    }

    // Tier 2b: Full Mainline DHT lookup + Knock-Box hole-punching
    if (store.prefs.dhtEnabled) {
      try {
        final h20 = DhtP2p.computePeerDhtHash(Pc3Engine.fromHex(contact.pubHex));
        final cands = await dht.lookupPeersByPrefix(h20, timeoutMs: 2400);
        if (cands.isNotEmpty) {
          final live = await dht.knockAndSendReliable(
            h20,
            cands,
            frameKind,
            payload,
            timeoutMs: 5500,
          );
          if (live != null) {
            _udpPeers[contact.id] = live;
            return true;
          }
        }
      } catch (_) {}
    }
    return false;
  }

  Future<void> _flushPendingOutbox(String? peerId) async {
    final pending = store.getPendingOutbox(peerId: peerId);
    for (final m in pending) {
      if (_canceledMsgIds.contains(m.id)) continue;
      final c = store.findContact(m.peerId);
      if (c == null || c.isSelf) continue;
      final ok = await _deliverMultiPath(
        c,
        framePersian,
        Uint8List.fromList(utf8.encode(m.wireText)),
        ackMsgId: m.id,
      );
      if (ok) {
        store.markDelivered(m.id);
        onMessageUpdated?.call(c.id);
      }
    }
  }

  void _sendPqSyncAsync(Uint8List peerPub, bool replyOnly) {
    final me = store.me;
    if (me == null || peerPub.length != 32) return;
    final pid = Pc3Engine.toHex(peerPub);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - (_lastPqSyncSentMs[pid] ?? 0) < 4000) return;
    _lastPqSyncSentMs[pid] = now;
    final c = store.findContact(pid);
    if (c == null || c.isSelf) return;
    final pt = Uint8List.fromList(
      utf8.encode(jsonEncode({'t': 'pq_sync', 'pqek': _getMyPqEkB64(), 'reply': replyOnly})),
    );
    final wire = c.pc4.hasPeerPqEk
        ? _sealSmart(peerPub, 1, pt, forcePqRekey: true)
        : Pc3Engine.sealForPeer(me, peerPub, 1, pt);
    unawaited(_deliverMultiPath(c, framePersian, Uint8List.fromList(utf8.encode(wire))));
  }

  void _sendSyncHaveAsync(String peerId, {bool force = false}) {
    final c = store.findContact(peerId);
    if (c == null || c.isSelf || store.me == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (!force && now - (_lastSyncSentMs[peerId] ?? 0) < 15000) return;
    _lastSyncSentMs[peerId] = now;
    final ids = store.getRecentMessageIds(peerId, maxCount: 80);
    final wire = _sealSmart(
      Pc3Engine.fromHex(c.pubHex),
      1,
      Uint8List.fromList(
        utf8.encode(jsonEncode({'t': 'sync_have', 'ids': ids, 'pqek': _getMyPqEkB64()})),
      ),
    );
    unawaited(_deliverMultiPath(c, framePersian, Uint8List.fromList(utf8.encode(wire))));
  }

  void _sendDeliveryAckAsync(
    String peerId,
    Uint8List peerPub,
    String msgId,
    bool viaRelay,
  ) {
    if (store.me == null || msgId.isEmpty) return;
    final wireStr = _sealSmart(
      peerPub,
      1,
      Uint8List.fromList(utf8.encode(jsonEncode({'t': 'ack', 'id': msgId}))),
    );
    final bytes = Uint8List.fromList(utf8.encode(wireStr));
    final sock = _peers[peerId];
    if (!viaRelay && sock != null) {
      _writeFrame(sock, framePersian, bytes);
      return;
    }
    if (isBridgeConnected) {
      _sendViaBridge(peerId, framePersian, bytes);
      return;
    }
    if (store.prefs.blindRelaysEnabled && relay.connectedCount > 0) {
      unawaited(relay.publishBlindContent(peerPub, wireStr, timeoutMs: 2500));
    }
  }

  static Future<Uint8List> _decodeBase64InIsolate(String rawB64) =>
      Isolate.run(() => base64.decode(rawB64));

  static Future<Uint8List> _encodeFilePayloadInIsolate({
    required String msgId,
    required String senderName,
    required int senderPort,
    required String fileName,
    required String mime,
    required String kind,
    required String caption,
    required int durSec,
    required Uint8List dataBytes,
    required int ts,
  }) =>
      Isolate.run(() {
        final payload = <String, dynamic>{
          't': 'file',
          'id': msgId,
          'name': senderName,
          'port': senderPort,
          'fname': fileName,
          'mime': mime,
          'kind': kind,
          'body': caption,
          'dur': durSec,
          'data': base64.encode(dataBytes),
          'ts': ts,
        };
        return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
      });

  /* ==================== PUBLIC MESSAGING API ==================== */

  void sendReadReceipt(String peerId, {bool all = false, List<String> ids = const []}) {
    final c = store.findContact(peerId);
    if (c == null || c.isSelf || c.chatType != 'dm' || store.me == null) return;
    final pub = Pc3Engine.fromHex(c.pubHex);
    if (pub.length != 32) return;
    final wire = _sealSmart(
      pub,
      1,
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            't': 'read',
            'all': all,
            'ids': ids,
            'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
          }),
        ),
      ),
    );
    unawaited(_deliverMultiPath(c, framePersian, Uint8List.fromList(utf8.encode(wire))));
  }

  void sendTypingPulse(ContactRecord contact) {
    if (store.me == null || contact.isSelf || contact.chatType != 'dm') return;
    final pub = Pc3Engine.fromHex(contact.pubHex);
    if (pub.length != 32) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - (_lastTypingSentMs[contact.id] ?? 0) < 3000) return;
    _lastTypingSentMs[contact.id] = now;
    final wire = _sealSmart(
      pub,
      1,
      Uint8List.fromList(utf8.encode(jsonEncode({'t': 'typing'}))),
    );
    final sock = _peers[contact.id];
    if (sock != null) {
      _writeFrame(sock, framePersian, Uint8List.fromList(utf8.encode(wire)));
    } else if (isBridgeConnected) {
      _sendViaBridge(contact.id, framePersian, Uint8List.fromList(utf8.encode(wire)));
    }
  }

  void sendReaction(ContactRecord contact, String msgId, String emoji) {
    if (store.me == null || msgId.isEmpty) return;
    store.setMessageReaction(msgId, emoji);
    onMessageUpdated?.call(contact.id);
    if (contact.isSelf || contact.chatType != 'dm') return;
    final pub = Pc3Engine.fromHex(contact.pubHex);
    if (pub.length != 32) return;
    final wire = _sealSmart(
      pub,
      1,
      Uint8List.fromList(
        utf8.encode(jsonEncode({'t': 'react', 'id': msgId, 'em': emoji})),
      ),
    );
    unawaited(_deliverMultiPath(contact, framePersian, Uint8List.fromList(utf8.encode(wire))));
  }

  void editSentMessage(ContactRecord contact, String msgId, String newBody) {
    if (store.me == null || msgId.isEmpty || newBody.trim().isEmpty) return;
    final clean = newBody.trim();
    store.editMessageBody(msgId, clean);
    onMessageUpdated?.call(contact.id);
    if (contact.isSelf || contact.chatType != 'dm') return;
    final pub = Pc3Engine.fromHex(contact.pubHex);
    if (pub.length != 32) return;
    final wire = _sealSmart(
      pub,
      1,
      Uint8List.fromList(
        utf8.encode(jsonEncode({'t': 'edit', 'id': msgId, 'body': clean})),
      ),
    );
    unawaited(_deliverMultiPath(contact, framePersian, Uint8List.fromList(utf8.encode(wire))));
  }

  /// Unified Telegram-style message deletion.
  /// CRITICAL: If the message is currently being uploaded/transferred, FIRST
  /// cancels all active transfer workers/timers so the app never freezes or
  /// resurrects the message, then removes it locally, and optionally sends
  /// a remote delete command when [forEveryone] is true.
  void deleteMessageUnified(
    ContactRecord contact,
    String msgId, {
    required bool forEveryone,
  }) {
    if (msgId.isEmpty) return;
    _canceledMsgIds.add(msgId);
    transferEngine.cancelTransfer(msgId, removeState: true);
    if (forEveryone) {
      store.markMessageDeletedForEveryone(msgId);
    } else {
      store.removeMessage(msgId);
    }
    onMessageUpdated?.call(contact.id);
    if (!forEveryone || contact.isSelf || store.me == null) return;
    if (contact.chatType != 'dm') return;
    final wire = _sealSmart(
      Pc3Engine.fromHex(contact.pubHex),
      1,
      Uint8List.fromList(utf8.encode(jsonEncode({'t': 'del', 'id': msgId}))),
    );
    unawaited(_deliverMultiPath(contact, framePersian, Uint8List.fromList(utf8.encode(wire))));
  }

  void deleteMessageForEveryone(ContactRecord contact, String msgId) =>
      deleteMessageUnified(contact, msgId, forEveryone: true);

  void cancelFileTransfer(String peerId, String msgId) {
    _canceledMsgIds.add(msgId);
    transferEngine.cancelTransfer(msgId, removeState: false);
    onMessageUpdated?.call(peerId);
  }

  void cancelPendingMessage(String peerId, String msgId) {
    _canceledMsgIds.add(msgId);
    transferEngine.cancelTransfer(msgId, removeState: true);
    store.removeMessage(msgId);
    onMessageUpdated?.call(peerId);
  }

  MessageRecord? sendTextFast(
    ContactRecord contact,
    String text, {
    MessageRecord? replyTo,
  }) {
    if (contact.keyChangedWarning) return null;
    final me = store.me;
    if (me == null) return null;
    final id = _generateUuid();
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final payload = <String, dynamic>{
      't': 'msg',
      'id': id,
      'name': me.displayName,
      'port': listenPort,
      'body': text,
      'ts': ts,
    };
    var rId = '', rSnd = '', rBody = '';
    if (replyTo != null) {
      rId = replyTo.id;
      rSnd = replyTo.fromMe ? me.displayName : contact.name;
      rBody = replyTo.body.isNotEmpty
          ? replyTo.body
          : (replyTo.kind == 'image'
              ? 'Photo'
              : replyTo.kind == 'voice'
                  ? 'Voice message'
                  : replyTo.fileName);
      if (rBody.length > 120) rBody = rBody.substring(0, 120);
      payload['rid'] = rId;
      payload['rsnd'] = rSnd;
      payload['rbdy'] = rBody;
    }
    if (!contact.pc4.isPostQuantumActive) {
      payload['pqek'] = _getMyPqEkB64();
    }
    // Group chat path: never pass 20-byte group pubHex to 1-to-1 X25519 _sealSmart!
    if (contact.chatType == 'group') {
      final grpRec = MessageRecord(
        id: id,
        peerId: contact.id,
        fromMe: true,
        kind: 'text',
        body: text,
        wireText: '',
        timestamp: ts,
        delivered: true,
        acked: true,
        read: false,
        replyToId: rId,
        replyToSender: rSnd,
        replyToBody: rBody,
      );
      store.addMessage(grpRec);
      onMessageUpdated?.call(contact.id);
      // Fan-out encrypted group message to all members with valid 32-byte keys over relays/direct
      final grpPayload = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            't': 'grp_msg',
            'gid': contact.id,
            'gname': contact.name,
            'id': id,
            'name': me.displayName,
            'body': text,
            'ts': ts,
          }),
        ),
      );
      for (final mPubHex in contact.groupMemberPubHexes) {
        if (mPubHex == me.pubHex || mPubHex.length != 64) continue;
        final memberContact = store.findContact(mPubHex) ??
            ContactRecord(id: mPubHex, name: '', pubHex: mPubHex);
        try {
          final wire = _sealSmart(Pc3Engine.fromHex(mPubHex), 2, grpPayload);
          unawaited(
            _deliverMultiPath(
              memberContact,
              framePersian,
              Uint8List.fromList(utf8.encode(wire)),
              ackMsgId: id,
            ),
          );
        } catch (_) {}
      }
      return grpRec;
    }

    final peerPub = Pc3Engine.fromHex(contact.pubHex);
    if (!contact.isSelf && peerPub.length != 32) return null;
    final wire = contact.isSelf
        ? ''
        : _sealSmart(
            peerPub,
            2,
            Uint8List.fromList(utf8.encode(jsonEncode(payload))),
          );
    final rec = MessageRecord(
      id: id,
      peerId: contact.id,
      fromMe: true,
      kind: 'text',
      body: text,
      replyToId: rId,
      replyToSender: rSnd,
      replyToBody: rBody,
      wireText: wire,
      timestamp: ts,
      delivered: contact.isSelf,
      acked: contact.isSelf,
      read: contact.isSelf,
    );
    store.addMessage(rec);
    onMessageUpdated?.call(contact.id);
    if (!contact.isSelf) {
      unawaited(
        _deliverMultiPath(
          contact,
          framePersian,
          Uint8List.fromList(utf8.encode(wire)),
          ackMsgId: id,
        ).then((ok) {
          if (_canceledMsgIds.contains(id)) return;
          if (ok) store.markDelivered(id);
          onMessageUpdated?.call(contact.id);
        }),
      );
    }
    return rec;
  }

  /// Non-blocking, streaming, progress-tracked file/photo sender:
  /// - Compresses images in a background Isolate per [imageQuality] preset
  /// - Encrypts and saves media asynchronously (zero UI thread freeze)
  /// - Never stores multi-MB wireText inside vault.pc3
  /// - Tracks exact byte progress via [transferEngine.progressFor(id)]
  /// - Instantly cancellable via [cancelFileTransfer] or [deleteMessageUnified]
  MessageRecord? sendBytesAsFileFast(
    ContactRecord contact,
    String fileName,
    String mime,
    String kind,
    Uint8List bytes, {
    String caption = '',
    int durSec = 0,
    MessageRecord? replyTo,
    ImageQualityPreset imageQuality = ImageQualityPreset.balanced,
  }) {
    if (contact.keyChangedWarning) return null;
    final me = store.me;
    if (me == null) return null;
    final id = _generateUuid();
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    var rId = '', rSnd = '', rBody = '';
    if (replyTo != null) {
      rId = replyTo.id;
      rSnd = replyTo.fromMe ? me.displayName : contact.name;
      rBody = replyTo.body.isNotEmpty ? replyTo.body : replyTo.fileName;
    }

    // Immediately register upload progress notifier so the bubble shows circular progress right away
    if (!contact.isSelf) {
      transferEngine.updateUploadProgress(
        msgId: id,
        bytesSent: 0,
        totalBytes: bytes.length,
        completedChunks: 0,
        totalChunks: 1,
        state: TransferState.queued,
      );
    }

    final rec = MessageRecord(
      id: id,
      peerId: contact.id,
      fromMe: true,
      kind: kind,
      body: caption,
      fileName: fileName,
      mime: mime,
      localPath: '',
      fileSize: bytes.length,
      durationSec: durSec,
      wireText: '', // Never bloat vault.pc3 with multi-MB wire strings
      timestamp: ts,
      delivered: contact.isSelf,
      acked: contact.isSelf,
      read: contact.isSelf,
      replyToId: rId,
      replyToSender: rSnd,
      replyToBody: rBody,
    );
    store.addMessage(rec);
    onMessageUpdated?.call(contact.id);

    unawaited(
      _runBackgroundFileSend(
        contact: contact,
        msgId: id,
        fileName: fileName,
        mime: mime,
        kind: kind,
        rawBytes: bytes,
        caption: caption,
        durSec: durSec,
        ts: ts,
        imageQuality: imageQuality,
      ),
    );
    return rec;
  }

  Future<void> _runBackgroundFileSend({
    required ContactRecord contact,
    required String msgId,
    required String fileName,
    required String mime,
    required String kind,
    required Uint8List rawBytes,
    required String caption,
    required int durSec,
    required int ts,
    required ImageQualityPreset imageQuality,
  }) async {
    final me = store.me;
    if (me == null || _canceledMsgIds.contains(msgId)) return;

    final dataBytes = kind == 'image'
        ? await ImageCompressor.compressBytes(rawBytes, imageQuality)
        : rawBytes;
    if (_canceledMsgIds.contains(msgId)) return;

    final savedPath = await store.saveMediaFileAsync(fileName, dataBytes);
    if (_canceledMsgIds.contains(msgId)) return;

    // Update record localPath & final size cleanly
    final idx = store.messages.indexWhere((m) => m.id == msgId);
    if (idx >= 0) {
      final old = store.messages[idx];
      store.messages[idx] = MessageRecord(
        id: old.id,
        peerId: old.peerId,
        fromMe: old.fromMe,
        kind: old.kind,
        body: old.body,
        fileName: old.fileName,
        mime: old.mime,
        localPath: savedPath,
        fileSize: dataBytes.length,
        durationSec: old.durationSec,
        wireText: '',
        timestamp: old.timestamp,
        delivered: old.delivered,
        acked: old.acked,
        read: old.read,
        replyToId: old.replyToId,
        replyToSender: old.replyToSender,
        replyToBody: old.replyToBody,
      );
      store.save();
      onMessageUpdated?.call(contact.id);
    }

    if (contact.isSelf || contact.chatType != 'dm') return;

    final totalBytes = dataBytes.length;
    final hasDirect = _peers.containsKey(contact.id) || _udpPeers.containsKey(contact.id);
    final routeLabel = hasDirect ? 'Direct' : 'Blind Relay';

    transferEngine.updateUploadProgress(
      msgId: msgId,
      bytesSent: (totalBytes * 0.15).floor(),
      totalBytes: totalBytes,
      completedChunks: 0,
      totalChunks: 1,
      routeLabel: routeLabel,
      state: TransferState.running,
    );

    try {
      // Encode JSON + base64 on background Isolate (static helper: zero `this` capture!)
      final ptBytes = await _encodeFilePayloadInIsolate(
        msgId: msgId,
        senderName: me.displayName,
        senderPort: listenPort,
        fileName: fileName,
        mime: mime,
        kind: kind,
        caption: caption,
        durSec: durSec,
        dataBytes: dataBytes,
        ts: ts,
      );
      if (_canceledMsgIds.contains(msgId)) return;

      transferEngine.updateUploadProgress(
        msgId: msgId,
        bytesSent: (totalBytes * 0.25).floor(),
        totalBytes: totalBytes,
        completedChunks: 0,
        totalChunks: 1,
        routeLabel: routeLabel,
        state: TransferState.running,
      );

      final wire = _sealSmart(
        Pc3Engine.fromHex(contact.pubHex),
        3,
        ptBytes,
      );
      if (_canceledMsgIds.contains(msgId)) return;

      final ok = await _deliverMultiPath(
        contact,
        framePersian,
        Uint8List.fromList(utf8.encode(wire)),
        ackMsgId: msgId,
        onChunkProgress: (sentChunks, totalChunks) {
          if (_canceledMsgIds.contains(msgId)) return;
          // Real network upload maps 25% -> 90%; 100% is ONLY reached on real receiver ACK!
          final frac = totalChunks <= 0 ? 0.90 : (0.25 + 0.65 * (sentChunks / totalChunks));
          transferEngine.updateUploadProgress(
            msgId: msgId,
            bytesSent: (totalBytes * frac).floor().clamp(0, totalBytes),
            totalBytes: totalBytes,
            completedChunks: sentChunks,
            totalChunks: totalChunks,
            routeLabel: routeLabel,
            state: TransferState.running,
          );
        },
      );
      if (_canceledMsgIds.contains(msgId)) return;

      if (ok) {
        // Clear the clock icon (sent to peer/relay -> 1 tick ✓).
        // Double ticks (✓✓) and 100% progress ONLY happen when receiver device ACKs!
        store.markDelivered(msgId);
        final msgIdx = store.messages.indexWhere((m) => m.id == msgId);
        final alreadyAcked = msgIdx >= 0 && store.messages[msgIdx].acked;
        if (alreadyAcked) {
          transferEngine.markReceiverAcked(msgId);
        } else {
          transferEngine.markWaitingForPeer(msgId, routeLabel: routeLabel);
        }
      } else {
        transferEngine.markFailed(
          msgId,
          error: store.prefs.language == 'fa'
              ? 'ارسال ناموفق؛ دوباره تلاش کنید'
              : 'Delivery failed; tap to retry',
        );
      }
      onMessageUpdated?.call(contact.id);
    } catch (e) {
      if (!_canceledMsgIds.contains(msgId)) {
        transferEngine.markFailed(msgId, error: '$e');
        onMessageUpdated?.call(contact.id);
      }
    }
  }

  MessageRecord? sendIntro(ContactRecord recipient, ContactRecord friend) {
    final me = store.me;
    if (me == null) return null;
    final id = _generateUuid();
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final feps = friend.endpoints.join(',');
    final payload = {
      't': 'intro',
      'id': id,
      'name': me.displayName,
      'port': listenPort,
      'fpub': friend.pubHex,
      'fname': friend.name,
      'fport': friend.port,
      'feps': feps,
      'ts': ts,
    };
    final wire = recipient.isSelf
        ? ''
        : _sealSmart(
            Pc3Engine.fromHex(recipient.pubHex),
            2,
            Uint8List.fromList(utf8.encode(jsonEncode(payload))),
          );
    final rec = MessageRecord(
      id: id,
      peerId: recipient.id,
      fromMe: true,
      kind: 'intro',
      body: 'Contact card: ${friend.name}',
      introPubHex: friend.pubHex,
      introName: friend.name,
      introPort: friend.port,
      introEndpoints: feps,
      wireText: wire,
      timestamp: ts,
      delivered: recipient.isSelf,
    );
    store.addMessage(rec);
    onMessageUpdated?.call(recipient.id);
    if (!recipient.isSelf) {
      unawaited(
        _deliverMultiPath(
          recipient,
          framePersian,
          Uint8List.fromList(utf8.encode(wire)),
          ackMsgId: id,
        ).then((ok) {
          if (ok) store.markDelivered(id);
          onMessageUpdated?.call(recipient.id);
        }),
      );
    }
    return rec;
  }

  Future<bool> sendCallSignal(ContactRecord contact, String action, String callId) async {
    if (contact.keyChangedWarning || contact.isSelf || store.me == null) return false;
    final wire = _sealSmart(
      Pc3Engine.fromHex(contact.pubHex),
      4,
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            't': 'call',
            'act': action,
            'callId': callId,
            'name': store.me!.displayName,
          }),
        ),
      ),
    );
    return _deliverMultiPath(contact, framePersian, Uint8List.fromList(utf8.encode(wire)));
  }

  void _sendMyProfileTo(ContactRecord c) {
    final me = store.me;
    if (me == null || c.isSelf) return;
    try {
      final pPub = Pc3Engine.fromHex(c.pubHex);
      final js = jsonEncode({
        't': 'profile',
        'name': me.displayName,
        'bio': store.prefs.bio,
        'avatar': store.prefs.avatarB64,
      });
      final wire = _sealSmart(pPub, 5, Uint8List.fromList(utf8.encode(js)));
      unawaited(_deliverMultiPath(c, framePersian, Uint8List.fromList(utf8.encode(wire))));
    } catch (_) {}
  }

  /// Actively requests a peer's real profile immediately after adding if the
  /// contact still has a placeholder name (`Contact xxxxxx`), stopping the
  /// moment the real name arrives.
  void _scheduleFastProfileSync(ContactRecord c) {
    final me = store.me;
    if (me == null || c.isSelf) return;
    const delaysMs = [1200, 3500, 8000, 18000];
    unawaited(() async {
      for (final d in delaysMs) {
        await Future<void>.delayed(Duration(milliseconds: d));
        final cur = store.findContact(c.id);
        if (cur == null || !LocalStore.isPlaceholderName(cur.name)) return;
        try {
          final pPub = Pc3Engine.fromHex(cur.pubHex);
          final js = jsonEncode({
            't': 'hello',
            'name': me.displayName,
            'bio': store.prefs.bio,
            'port': listenPort,
            'pqek': _getMyPqEkB64(),
            'wantProfile': true,
          });
          final wire = _sealSmart(pPub, 5, Uint8List.fromList(utf8.encode(js)));
          await _deliverMultiPath(cur, framePersian, Uint8List.fromList(utf8.encode(wire)));
        } catch (_) {}
      }
    }());
  }

  void broadcastProfileUpdate() {
    final me = store.me;
    if (me == null) return;
    for (final c in List<ContactRecord>.from(store.contacts)) {
      if (c.isSelf || c.chatType != 'dm') continue;
      final pub = Pc3Engine.fromHex(c.pubHex);
      if (pub.length != 32) continue;
      final wire = _sealSmart(
        pub,
        1,
        Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              't': 'profile',
              'name': me.displayName,
              'bio': store.prefs.bio,
              'avatar': store.prefs.avatarB64,
            }),
          ),
        ),
      );
      unawaited(_deliverMultiPath(c, framePersian, Uint8List.fromList(utf8.encode(wire))));
    }
  }

  (String host, int port) _parseHostPort(String raw, int defPort) {
    final t = raw.trim();
    if (t.startsWith('[')) {
      final end = t.indexOf(']');
      if (end > 1) {
        final h = t.substring(1, end);
        final p = (end + 2 < t.length && t[end + 1] == ':')
            ? (int.tryParse(t.substring(end + 2)) ?? defPort)
            : defPort;
        return (h, p);
      }
    }
    final colon = t.lastIndexOf(':');
    if (colon > 0 && t.indexOf(':') == colon) {
      final p = int.tryParse(t.substring(colon + 1));
      if (p != null) return (t.substring(0, colon), p);
    }
    return (t, defPort);
  }

  void stop() {
    _running = false;
    _discoveryTimer?.cancel();
    _keepaliveTimer?.cancel();
    if (dht.dhtNodeCount > 0) {
      store.peerCache
        ..clear()
        ..addAll(dht.exportPeerCache(maxCount: 64));
      store.save();
    }
    dht.stop();
    try {
      _serverSock?.close();
    } catch (_) {}
    try {
      _discSock?.close();
    } catch (_) {}
    final peerSocks = List<Socket>.from(_peers.values);
    _peers.clear();
    for (final s in peerSocks) {
      try {
        s.destroy();
      } catch (_) {}
    }
    _udpPeers.clear();
    try {
      _bridgeSock?.destroy();
    } catch (_) {}
    relay.stop();
    transferEngine.disposeAll();
  }
}
