import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '../crypto/secp256k1_schnorr.dart';
import '../crypto/sha.dart';

class _RelaySlot {
  final String url;
  WebSocket? socket;
  bool connected = false;
  bool disposed = false;
  _RelaySlot(this.url);
}

class _ChunkGroup {
  final int total;
  final int createdMs;
  final List<String?> parts;
  int received = 0;

  _ChunkGroup(this.total, this.createdMs) : parts = List<String?>.filled(total, null);
}

/// Zero-Knowledge Decentralized Blind Relay Engine (WSS TCP 443, NIP-59 kind 1059 Gift Wrap).
/// 100% wire-compatible with Android BlindRelay.kt & Windows BlindRelay.cs.
class BlindRelay {
  static const List<String> defaultRelays = [
    'wss://nostr.mom',
    'wss://nos.lol',
    'wss://relay.primal.net',
    'wss://relay.snort.social',
    'wss://relay.damus.io',
  ];

  static const int _relayEventKind = 1059;
  static const int _chunkMaxChars = 32000;
  static const int _maxRelayChunks = 512;

  final List<_RelaySlot> _slots = [];
  final Set<String> _seenEvents = {};
  final Map<String, Completer<bool>> _okWaiters = {};
  final Map<String, _ChunkGroup> _chunks = {};

  bool _running = false;
  bool enabled = true;
  bool backgroundMode = false;
  String _myMailboxTag = '';
  List<String> _relayUrls = List<String>.from(defaultRelays);

  void Function(String opaqueWireText)? onBlindContentReceived;
  void Function()? onStatusChanged;
  void Function(String msg)? onLog;

  void _log(String msg) => onLog?.call('[Relay] $msg');

  int get connectedCount => _slots.where((s) => s.connected).length;
  int get totalCount => _relayUrls.length;

  static String computeBlindMailboxTag(Uint8List peerPub32) {
    if (peerPub32.length != 32) return '';
    return CryptoPrimitives.toHex(
      CryptoPrimitives.sha256Parts([
        Uint8List.fromList(ascii.encode('OBS-MBX-V1:')),
        peerPub32,
      ]),
    );
  }

  static String _padContentBucket(String content) {
    const buckets = [512, 1024, 2048, 4096, 8192, 16384];
    var target = content.length;
    for (final b in buckets) {
      if (content.length <= b) {
        target = b;
        break;
      }
    }
    return target <= content.length ? content : content + (' ' * (target - content.length));
  }

  static (String evId, String evJson) buildSignedBlindEvent(
    String blindTagHex64,
    String content,
  ) {
    final sk = CryptoPrimitives.randomBytes(32);
    final pubX = Secp256k1Schnorr.getPublicKeyX(sk);
    final pubHex = CryptoPrimitives.toHex(pubX);
    final jb = CryptoPrimitives.randomBytes(2);
    final jitter = ((jb[0] << 8) | jb[1]) % 900;
    final createdAt = (DateTime.now().millisecondsSinceEpoch ~/ 1000) - jitter;
    final padded = _padContentBucket(content);

    final canonical = jsonEncode([
      0,
      pubHex,
      createdAt,
      _relayEventKind,
      [
        ['p', blindTagHex64],
      ],
      padded,
    ]);
    final idBytes = CryptoPrimitives.sha256(Uint8List.fromList(utf8.encode(canonical)));
    final idHex = CryptoPrimitives.toHex(idBytes);
    final sigHex = CryptoPrimitives.toHex(Secp256k1Schnorr.signBip340(sk, idBytes));

    final evJson = jsonEncode([
      'EVENT',
      {
        'id': idHex,
        'pubkey': pubHex,
        'created_at': createdAt,
        'kind': _relayEventKind,
        'tags': [
          ['p', blindTagHex64],
        ],
        'content': padded,
        'sig': sigHex,
      },
    ]);
    return (idHex, evJson);
  }

  void start(Uint8List? myPub32, bool enable, String customCsv) {
    enabled = enable;
    if (myPub32 != null && myPub32.length == 32) {
      _myMailboxTag = computeBlindMailboxTag(myPub32);
    }
    _updateRelayList(customCsv);
    if (_running) return;
    _running = true;
    if (enabled && _myMailboxTag.length == 64) {
      _spawnSlots();
    }
  }

  void reconfigure(Uint8List? myPub32, bool enable, String customCsv) {
    if (myPub32 != null && myPub32.length == 32) {
      _myMailboxTag = computeBlindMailboxTag(myPub32);
    }
    enabled = enable;
    _updateRelayList(customCsv);
    _closeAllSlots();
    if (!_running && enabled && _myMailboxTag.length == 64) {
      _running = true;
    }
    if (_running && enabled && _myMailboxTag.length == 64) {
      _spawnSlots();
    }
    onStatusChanged?.call();
  }

  void _updateRelayList(String customCsv) {
    final urls = <String>[];
    if (customCsv.trim().isNotEmpty) {
      for (final part in customCsv.split(RegExp(r'[,\s;]+'))) {
        final u = part.trim();
        final ul = u.toLowerCase();
        if ((ul.startsWith('wss://') || ul.startsWith('ws://')) && !urls.contains(u)) {
          urls.add(u);
        }
      }
    }
    for (final u in defaultRelays) {
      if (urls.length >= 6) break;
      if (!urls.contains(u)) urls.add(u);
    }
    _relayUrls = urls;
  }

  void _spawnSlots() {
    for (final url in _relayUrls) {
      final slot = _RelaySlot(url);
      _slots.add(slot);
      unawaited(_workerLoop(slot));
    }
  }

  void _closeAllSlots() {
    for (final s in _slots) {
      s.disposed = true;
      s.connected = false;
      try {
        s.socket?.close();
      } catch (_) {}
      s.socket = null;
    }
    _slots.clear();
  }

  Future<void> _workerLoop(_RelaySlot slot) async {
    while (_running && enabled && !slot.disposed) {
      try {
        final uri = Uri.parse(slot.url);
        if (uri.scheme.toLowerCase() == 'ws' &&
            uri.host != '127.0.0.1' &&
            uri.host.toLowerCase() != 'localhost') {
          return;
        }
        final ws = await WebSocket.connect(slot.url).timeout(
          const Duration(milliseconds: 4500),
        );
        if (!_running || !enabled || slot.disposed) {
          await ws.close();
          return;
        }
        ws.pingInterval = const Duration(seconds: 25);
        slot.socket = ws;
        slot.connected = true;
        _log('Connected to ${slot.url} ($connectedCount/$totalCount)');
        onStatusChanged?.call();

        final since = (DateTime.now().millisecondsSinceEpoch ~/ 1000) - 7 * 86400;
        final sub = jsonEncode([
          'REQ',
          's1',
          {
            'kinds': [_relayEventKind],
            '#p': [_myMailboxTag],
            'since': since,
            'limit': 400,
          },
        ]);
        ws.add(sub);

        await for (final raw in ws) {
          if (!_running || !enabled || slot.disposed) break;
          if (raw is String) _handleRelayMessage(raw);
        }
      } catch (_) {
      } finally {
        final was = slot.connected;
        slot.connected = false;
        try {
          await slot.socket?.close();
        } catch (_) {}
        slot.socket = null;
        if (was) onStatusChanged?.call();
      }

      if (!_running || !enabled || slot.disposed) return;
      final waitSec = backgroundMode ? 20 : 4;
      await Future<void>.delayed(Duration(seconds: waitSec));
    }
  }

  void _handleRelayMessage(String raw) {
    if (raw.isEmpty) return;
    try {
      final arr = jsonDecode(raw);
      if (arr is! List || arr.length < 2) return;
      final type = '${arr[0]}';
      if (type == 'OK' && arr.length >= 3) {
        final evId = '${arr[1]}';
        if (arr[2] == true) {
          final c = _okWaiters[evId];
          if (c != null && !c.isCompleted) c.complete(true);
        }
      } else if (type == 'EVENT' && arr.length >= 3 && arr[2] is Map<String, dynamic>) {
        final ev = arr[2] as Map<String, dynamic>;
        final evId = (ev['id'] as String?) ?? '';
        final content = (ev['content'] as String?) ?? '';
        if (evId.isEmpty || content.isEmpty) return;
        if (_seenEvents.length > 4000) _seenEvents.clear();
        if (!_seenEvents.add(evId)) return;
        final assembled = _reassembleChunkIfNeeded(content);
        if (assembled == null) return;
        final clean = assembled.trimRight();
        _log('Received blind event (${clean.length} chars)');
        onBlindContentReceived?.call(clean);
      }
    } catch (_) {}
  }

  String? _reassembleChunkIfNeeded(String content) {
    if (!content.startsWith('~C4:')) return content;
    final c1 = content.indexOf(':', 4);
    if (c1 < 5) return null;
    final c2 = content.indexOf(':', c1 + 1);
    if (c2 < 0) return null;
    final c3 = content.indexOf(':', c2 + 1);
    if (c3 < 0) return null;
    final cid = content.substring(4, c1);
    final idx = int.tryParse(content.substring(c1 + 1, c2));
    final total = int.tryParse(content.substring(c2 + 1, c3));
    if (idx == null || total == null || total < 1 || total > _maxRelayChunks || idx < 0 || idx >= total) {
      return null;
    }
    final slice = content.substring(c3 + 1);
    final now = DateTime.now().millisecondsSinceEpoch;
    if (_chunks.length > 128) {
      _chunks.removeWhere((_, g) => now - g.createdMs > 300000);
    }
    final g = _chunks.putIfAbsent(cid, () => _ChunkGroup(total, now));
    if (g.total != total) return null;
    if (g.parts[idx] == null) {
      g.parts[idx] = slice;
      g.received++;
    }
    if (g.received < g.total) return null;
    _chunks.remove(cid);
    return g.parts.map((p) => p ?? '').join();
  }

  Future<bool> publishBlindContent(
    Uint8List targetPub32,
    String opaqueWireText, {
    int timeoutMs = 3500,
    void Function(int sentChunks, int totalChunks)? onChunkProgress,
  }) {
    if (!enabled || !_running || targetPub32.length != 32 || opaqueWireText.isEmpty) {
      return Future.value(false);
    }
    return publishBlindByTag(
      computeBlindMailboxTag(targetPub32),
      opaqueWireText,
      timeoutMs: timeoutMs,
      onChunkProgress: onChunkProgress,
    );
  }

  Future<bool> publishBlindByTag(
    String blindTagHex64,
    String opaqueWireText, {
    int timeoutMs = 3500,
    void Function(int sentChunks, int totalChunks)? onChunkProgress,
  }) async {
    if (!enabled || !_running || blindTagHex64.length != 64 || opaqueWireText.isEmpty) {
      return false;
    }
    var live = _slots.where((s) => s.connected && s.socket != null).toList();
    final waitEnd = DateTime.now().millisecondsSinceEpoch + (timeoutMs < 2000 ? timeoutMs : 2000);
    while (live.isEmpty && _running && enabled && DateTime.now().millisecondsSinceEpoch < waitEnd) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      live = _slots.where((s) => s.connected && s.socket != null).toList();
    }
    if (live.isEmpty) return false;

    if (opaqueWireText.length <= _chunkMaxChars) {
      final ok = await _publishSingleEvent(live, blindTagHex64, opaqueWireText, timeoutMs);
      if (ok) onChunkProgress?.call(1, 1);
      return ok;
    }
    final total = (opaqueWireText.length + _chunkMaxChars - 1) ~/ _chunkMaxChars;
    if (total > _maxRelayChunks) return false;
    final cid = CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(4));
    var completed = 0;
    const batchSize = 4;
    for (var base = 0; base < total; base += batchSize) {
      final endIdx = (base + batchSize < total) ? base + batchSize : total;
      final futures = <Future<bool>>[];
      for (var idx = base; idx < endIdx; idx++) {
        final start = idx * _chunkMaxChars;
        final end = (start + _chunkMaxChars < opaqueWireText.length)
            ? start + _chunkMaxChars
            : opaqueWireText.length;
        final chunkStr = '~C4:$cid:$idx:$total:${opaqueWireText.substring(start, end)}';
        futures.add(() async {
          var ok = await _publishSingleEvent(live, blindTagHex64, chunkStr, timeoutMs);
          if (!ok) {
            live = _slots.where((s) => s.connected && s.socket != null).toList();
            if (live.isNotEmpty) {
              ok = await _publishSingleEvent(live, blindTagHex64, chunkStr, timeoutMs);
            }
          }
          if (ok) {
            completed++;
            onChunkProgress?.call(completed, total);
          }
          return ok;
        }());
      }
      final results = await Future.wait(futures);
      if (results.any((r) => !r)) return false;
    }
    return true;
  }

  Future<bool> _publishSingleEvent(
    List<_RelaySlot> live,
    String blindTagHex64,
    String content,
    int timeoutMs,
  ) async {
    final (evId, evJson) = buildSignedBlindEvent(blindTagHex64, content);
    final c = Completer<bool>();
    _okWaiters[evId] = c;
    try {
      var sent = 0;
      for (final s in live) {
        try {
          s.socket?.add(evJson);
          sent++;
        } catch (_) {}
      }
      if (sent == 0) return false;
      final ok = await c.future.timeout(
        Duration(milliseconds: timeoutMs),
        onTimeout: () => false,
      );
      _log('Publish ${evId.substring(0, 8)} to $sent relay(s): ok=$ok');
      return ok;
    } finally {
      _okWaiters.remove(evId);
    }
  }

  void stop() {
    _running = false;
    _closeAllSlots();
  }
}
