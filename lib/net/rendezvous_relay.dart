import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import '../crypto/sha.dart';
import '../crypto/x25519.dart';

/// Metadata for a public Rendezvous / Blind Relay node so selection can enforce
/// diversity across operators, countries, and hosting networks.
class RelayDescriptor {
  final String url;
  final String operator;
  final String country;
  final String network;

  const RelayDescriptor({
    required this.url,
    required this.operator,
    required this.country,
    required this.network,
  });

  @override
  bool operator ==(Object other) => other is RelayDescriptor && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// Curated diverse public relay pool (distinct operators, countries, and networks).
class RendezvousPool {
  static const List<RelayDescriptor> defaultPool = [
    RelayDescriptor(
      url: 'wss://nostr.mom',
      operator: 'nostr-mom',
      country: 'DE',
      network: 'hetzner',
    ),
    RelayDescriptor(
      url: 'wss://nos.lol',
      operator: 'nos-lol',
      country: 'US',
      network: 'digitalocean',
    ),
    RelayDescriptor(
      url: 'wss://relay.primal.net',
      operator: 'primal',
      country: 'CA',
      network: 'aws',
    ),
    RelayDescriptor(
      url: 'wss://relay.snort.social',
      operator: 'snort',
      country: 'NL',
      network: 'ovh',
    ),
    RelayDescriptor(
      url: 'wss://relay.damus.io',
      operator: 'damus',
      country: 'FI',
      network: 'linode',
    ),
    RelayDescriptor(
      url: 'wss://nostr.bitcoiner.social',
      operator: 'bitcoiner',
      country: 'CH',
      network: 'vultr',
    ),
    RelayDescriptor(
      url: 'wss://relay.nostr.band',
      operator: 'nostr-band',
      country: 'FR',
      network: 'scaleway',
    ),
    RelayDescriptor(
      url: 'wss://nostr.oxtr.dev',
      operator: 'oxtr',
      country: 'SG',
      network: 'cloudflare',
    ),
    RelayDescriptor(
      url: 'wss://relay.current.fyi',
      operator: 'current',
      country: 'JP',
      network: 'cherry',
    ),
  ];

  /// Deterministically selects [count] relays for [idKey] (a Sotto ID or Group ID)
  /// with NO central coordinator while enforcing distinct operator, country, and
  /// network whenever the pool permits.
  static List<RelayDescriptor> selectRelaysForId(
    String idKey, {
    List<RelayDescriptor> pool = defaultPool,
    int count = 3,
    Set<String> excludeUrls = const {},
  }) {
    final normalizedId = idKey.trim().toLowerCase();
    final candidates = pool.where((r) => !excludeUrls.contains(r.url)).toList();
    if (candidates.isEmpty || count <= 0) return const [];

    // Deterministic score: SHA-256("SOTTO-RDV-SEL-V1:" || id || ":" || url)
    final scored = candidates.map((r) {
      final h = CryptoPrimitives.sha256(
        Uint8List.fromList(utf8.encode('SOTTO-RDV-SEL-V1:$normalizedId:${r.url}')),
      );
      return (relay: r, scoreHex: CryptoPrimitives.toHex(h));
    }).toList()
      ..sort((a, b) => a.scoreHex.compareTo(b.scoreHex));

    final picked = <RelayDescriptor>[];
    final usedOps = <String>{};
    final usedCountries = <String>{};
    final usedNets = <String>{};

    // Pass 1: strict diversity across operator, country, AND network
    for (final entry in scored) {
      if (picked.length >= count) break;
      final r = entry.relay;
      if (usedOps.contains(r.operator) ||
          usedCountries.contains(r.country) ||
          usedNets.contains(r.network)) {
        continue;
      }
      picked.add(r);
      usedOps.add(r.operator);
      usedCountries.add(r.country);
      usedNets.add(r.network);
    }

    // Pass 2: relax only if pool had fewer than [count] fully disjoint entries
    if (picked.length < count) {
      for (final entry in scored) {
        if (picked.length >= count) break;
        if (!picked.contains(entry.relay)) {
          picked.add(entry.relay);
        }
      }
    }
    return picked;
  }
}

/// Signed, short-TTL Rendezvous Presence record published to the 3 Rendezvous
/// relays under a rotating pairwise tag (never the raw Sotto ID).
class SignedPresenceRecord {
  final String pubHex;
  final String host;
  final int port;
  final int timestampSec;
  final int ttlSec;
  final String sigHex;

  const SignedPresenceRecord({
    required this.pubHex,
    required this.host,
    required this.port,
    required this.timestampSec,
    required this.ttlSec,
    required this.sigHex,
  });

  static Uint8List _canonicalBytes(
    String pubHex,
    String host,
    int port,
    int timestampSec,
    int ttlSec,
  ) =>
      Uint8List.fromList(
        utf8.encode('SOTTO-RDV-PRES-V1|$pubHex|$host|$port|$timestampSec|$ttlSec'),
      );

  /// Derives a rotating pairwise presence tag from the 32-byte shared secret.
  /// Rotates every [windowSec] (default 4 hours) so relays cannot link epochs or
  /// tell which peer is looking up which peer.
  static String deriveRotatingTag(
    Uint8List sharedSecret32, {
    int? nowSec,
    int windowSec = 4 * 3600,
  }) {
    if (sharedSecret32.length != 32) {
      throw ArgumentError('sharedSecret32 must be 32 bytes');
    }
    final ts = nowSec ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    final epoch = ts ~/ windowSec;
    final epochBytes = Uint8List(8);
    ByteData.sublistView(epochBytes).setInt64(0, epoch, Endian.big);
    return CryptoPrimitives.toHex(
      CryptoPrimitives.sha256Parts([
        Uint8List.fromList(utf8.encode('SOTTO-RDV-TAG-V1:')),
        sharedSecret32,
        epochBytes,
      ]),
    );
  }

  /// Signs a fresh presence record using the device's X25519 identity key (XEd25519).
  static SignedPresenceRecord createSigned({
    required Uint8List privKey32,
    required Uint8List pubKey32,
    required String host,
    required int port,
    int? timestampSec,
    int ttlSec = 300,
  }) {
    final ts = timestampSec ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    final pubHex = CryptoPrimitives.toHex(pubKey32);
    final body = _canonicalBytes(pubHex, host.trim(), port, ts, ttlSec);
    final sig = XEd25519.sign(privKey32, body);
    return SignedPresenceRecord(
      pubHex: pubHex,
      host: host.trim(),
      port: port,
      timestampSec: ts,
      ttlSec: ttlSec,
      sigHex: CryptoPrimitives.toHex(sig),
    );
  }

  /// Verifies cryptographic signature, freshness (TTL), and optional expected identity key.
  bool verify({
    int? nowSec,
    Uint8List? expectedPub32,
    int maxClockSkewSec = 120,
  }) {
    if (host.trim().isEmpty || port <= 0 || port > 65535) return false;
    if (ttlSec <= 0 || ttlSec > 3600) return false;
    final now = nowSec ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    if (now > timestampSec + ttlSec) return false; // Expired
    if (timestampSec > now + maxClockSkewSec) return false; // Future-dated
    final pub = CryptoPrimitives.fromHex(pubHex);
    final sig = CryptoPrimitives.fromHex(sigHex);
    if (pub.length != 32 || sig.length != 64) return false;
    if (expectedPub32 != null && expectedPub32.length == 32) {
      if (!CryptoPrimitives.constantTimeEquals(pub, expectedPub32)) return false;
    }
    final body = _canonicalBytes(pubHex, host.trim(), port, timestampSec, ttlSec);
    return XEd25519.verify(pub, body, sig);
  }

  Map<String, dynamic> toJson() => {
        't': 'rdv_pres',
        'pub': pubHex,
        'host': host,
        'port': port,
        'ts': timestampSec,
        'ttl': ttlSec,
        'sig': sigHex,
      };

  factory SignedPresenceRecord.fromJson(Map<String, dynamic> o) => SignedPresenceRecord(
        pubHex: (o['pub'] as String?) ?? '',
        host: (o['host'] as String?) ?? '',
        port: (o['port'] as num?)?.toInt() ?? 0,
        timestampSec: (o['ts'] as num?)?.toInt() ?? 0,
        ttlSec: (o['ttl'] as num?)?.toInt() ?? 0,
        sigHex: (o['sig'] as String?) ?? '',
      );
}

/// Signed relay self-healing replacement announcement.
class SignedRelayReplacement {
  final String scopeId;
  final String deadRelayUrl;
  final String replacementUrl;
  final int timestampSec;
  final String proposerPubHex;
  final String sigHex;

  const SignedRelayReplacement({
    required this.scopeId,
    required this.deadRelayUrl,
    required this.replacementUrl,
    required this.timestampSec,
    required this.proposerPubHex,
    required this.sigHex,
  });

  static Uint8List _canonicalBytes(
    String scopeId,
    String deadUrl,
    String repUrl,
    int ts,
    String proposerHex,
  ) =>
      Uint8List.fromList(
        utf8.encode('SOTTO-RDV-HEAL-V1|$scopeId|$deadUrl|$repUrl|$ts|$proposerHex'),
      );

  static SignedRelayReplacement createSigned({
    required String scopeId,
    required String deadRelayUrl,
    required String replacementUrl,
    required Uint8List proposerPriv32,
    required Uint8List proposerPub32,
    int? timestampSec,
  }) {
    final ts = timestampSec ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    final proposerHex = CryptoPrimitives.toHex(proposerPub32);
    final body = _canonicalBytes(scopeId, deadRelayUrl, replacementUrl, ts, proposerHex);
    final sig = XEd25519.sign(proposerPriv32, body);
    return SignedRelayReplacement(
      scopeId: scopeId,
      deadRelayUrl: deadRelayUrl,
      replacementUrl: replacementUrl,
      timestampSec: ts,
      proposerPubHex: proposerHex,
      sigHex: CryptoPrimitives.toHex(sig),
    );
  }

  bool verify({required Set<String> authorizedMemberPubHexes}) {
    if (!authorizedMemberPubHexes.contains(proposerPubHex)) return false;
    if (deadRelayUrl.isEmpty || replacementUrl.isEmpty || deadRelayUrl == replacementUrl) {
      return false;
    }
    final pub = CryptoPrimitives.fromHex(proposerPubHex);
    final sig = CryptoPrimitives.fromHex(sigHex);
    if (pub.length != 32 || sig.length != 64) return false;
    final body = _canonicalBytes(
      scopeId,
      deadRelayUrl,
      replacementUrl,
      timestampSec,
      proposerPubHex,
    );
    return XEd25519.verify(pub, body, sig);
  }
}

/// Abstract bulletin-board transport for Rendezvous relays (allows live WSS relays
/// in production and deterministic in-memory relays in tests).
abstract class RendezvousTransport {
  Future<bool> publishToRelay(String relayUrl, String tagHex64, String payload);
  Future<List<String>> fetchFromRelay(String relayUrl, String tagHex64);
  bool isRelayAlive(String relayUrl);
}

/// In-memory multi-relay transport for deterministic testing of IP changes,
/// relay failures, self-healing, and group delivery.
class InMemoryRendezvousTransport implements RendezvousTransport {
  final Map<String, Map<String, List<String>>> _store = {};
  final Set<String> deadRelays = {};

  void markDead(String relayUrl) => deadRelays.add(relayUrl);
  void markAlive(String relayUrl) => deadRelays.remove(relayUrl);

  @override
  bool isRelayAlive(String relayUrl) => !deadRelays.contains(relayUrl);

  @override
  Future<bool> publishToRelay(String relayUrl, String tagHex64, String payload) async {
    if (deadRelays.contains(relayUrl)) return false;
    final byTag = _store.putIfAbsent(relayUrl, () => {});
    final list = byTag.putIfAbsent(tagHex64, () => []);
    if (!list.contains(payload)) list.add(payload);
    return true;
  }

  @override
  Future<List<String>> fetchFromRelay(String relayUrl, String tagHex64) async {
    if (deadRelays.contains(relayUrl)) return const [];
    return List<String>.from(_store[relayUrl]?[tagHex64] ?? const []);
  }
}

/// Manages a peer's or group's 3 Rendezvous relays with automatic self-healing:
/// when any relay goes down, the first member who notices proposes a signed
/// diverse replacement on the remaining live relays; the first valid signed
/// announcement wins and concurrent duplicate announcements are cancelled.
class RelaySelfHealer {
  final String scopeId;
  final List<RelayDescriptor> pool;
  final Set<String> authorizedMemberPubHexes;
  final List<RelayDescriptor> activeRelays;
  final Map<String, SignedRelayReplacement> _acceptedReplacements = {};

  RelaySelfHealer({
    required this.scopeId,
    required this.authorizedMemberPubHexes,
    this.pool = RendezvousPool.defaultPool,
    int count = 3,
  }) : activeRelays = List<RelayDescriptor>.from(
          RendezvousPool.selectRelaysForId(scopeId, pool: pool, count: count),
        );

  /// Finds a diverse replacement relay (different operator/country/network from
  /// the remaining active relays) and signs an announcement.
  SignedRelayReplacement? proposeReplacement({
    required String deadRelayUrl,
    required Uint8List myPriv32,
    required Uint8List myPub32,
    required bool Function(String url) isAlive,
    int? timestampSec,
  }) {
    if (_acceptedReplacements.containsKey(deadRelayUrl)) return null;
    if (!activeRelays.any((r) => r.url == deadRelayUrl)) return null;

    final remaining = activeRelays.where((r) => r.url != deadRelayUrl).toList();
    final usedUrls = activeRelays.map((r) => r.url).toSet();
    final usedOps = remaining.map((r) => r.operator).toSet();
    final usedCountries = remaining.map((r) => r.country).toSet();
    final usedNets = remaining.map((r) => r.network).toSet();

    RelayDescriptor? replacement;
    // Prefer strict diversity
    for (final cand in pool) {
      if (usedUrls.contains(cand.url) || !isAlive(cand.url)) continue;
      if (!usedOps.contains(cand.operator) &&
          !usedCountries.contains(cand.country) &&
          !usedNets.contains(cand.network)) {
        replacement = cand;
        break;
      }
    }
    // Fallback to any alive unused relay
    replacement ??= pool.where((c) => !usedUrls.contains(c.url) && isAlive(c.url)).firstOrNull;
    if (replacement == null) return null;

    return SignedRelayReplacement.createSigned(
      scopeId: scopeId,
      deadRelayUrl: deadRelayUrl,
      replacementUrl: replacement.url,
      proposerPriv32: myPriv32,
      proposerPub32: myPub32,
      timestampSec: timestampSec,
    );
  }

  /// Processes an incoming signed replacement announcement.
  /// Returns `true` if accepted as the winning announcement, `false` if invalid
  /// or superseded/cancelled by an earlier valid announcement.
  bool applyReplacement(SignedRelayReplacement ann) {
    if (ann.scopeId != scopeId) return false;
    if (!ann.verify(authorizedMemberPubHexes: authorizedMemberPubHexes)) return false;

    final existing = _acceptedReplacements[ann.deadRelayUrl];
    if (existing != null) {
      // Deterministic tie-breaker: earliest timestamp wins; on tie, lexicographically smaller pubHex wins.
      final annWins = ann.timestampSec < existing.timestampSec ||
          (ann.timestampSec == existing.timestampSec &&
              ann.proposerPubHex.compareTo(existing.proposerPubHex) < 0);
      if (!annWins) return false;
    }

    final repDesc = pool.where((r) => r.url == ann.replacementUrl).firstOrNull ??
        RelayDescriptor(
          url: ann.replacementUrl,
          operator: 'custom',
          country: 'XX',
          network: 'custom',
        );

    final idx = activeRelays.indexWhere(
      (r) => r.url == ann.deadRelayUrl || (existing != null && r.url == existing.replacementUrl),
    );
    if (idx < 0) return false;
    activeRelays[idx] = repDesc;
    _acceptedReplacements[ann.deadRelayUrl] = ann;
    return true;
  }

  SignedRelayReplacement? winningReplacementFor(String deadUrl) =>
      _acceptedReplacements[deadUrl];
}

/// High-level Rendezvous Presence Manager: publishes & fetches signed presence
/// records across the 3 deterministic Rendezvous relays with automatic rotation.
class RendezvousManager {
  final RendezvousTransport transport;

  RendezvousManager(this.transport);

  Future<int> publishPresence({
    required String targetIdForRelays,
    required Uint8List sharedSecret32,
    required SignedPresenceRecord record,
    List<RelayDescriptor>? relays,
    int? nowSec,
  }) async {
    final chosen = relays ?? RendezvousPool.selectRelaysForId(targetIdForRelays, count: 3);
    final tag = SignedPresenceRecord.deriveRotatingTag(sharedSecret32, nowSec: nowSec);
    final payload = jsonEncode(record.toJson());
    var okCount = 0;
    await Future.wait(
      chosen.map((r) async {
        final ok = await transport.publishToRelay(r.url, tag, payload);
        if (ok) okCount++;
      }),
    );
    return okCount;
  }

  /// Queries all 3 Rendezvous relays in parallel, verifies every presence record's
  /// signature and freshness, and returns the newest valid endpoint.
  Future<SignedPresenceRecord?> lookupLatestPresence({
    required String targetIdForRelays,
    required Uint8List sharedSecret32,
    required Uint8List expectedPeerPub32,
    List<RelayDescriptor>? relays,
    int? nowSec,
  }) async {
    final chosen = relays ?? RendezvousPool.selectRelaysForId(targetIdForRelays, count: 3);
    final tag = SignedPresenceRecord.deriveRotatingTag(sharedSecret32, nowSec: nowSec);
    final results = await Future.wait(
      chosen.map((r) => transport.fetchFromRelay(r.url, tag)),
    );
    SignedPresenceRecord? newest;
    for (final list in results) {
      for (final raw in list) {
        try {
          final obj = jsonDecode(raw) as Map<String, dynamic>;
          if (obj['t'] != 'rdv_pres') continue;
          final rec = SignedPresenceRecord.fromJson(obj);
          if (!rec.verify(nowSec: nowSec, expectedPub32: expectedPeerPub32)) continue;
          if (newest == null || rec.timestampSec > newest.timestampSec) {
            newest = rec;
          }
        } catch (_) {}
      }
    }
    return newest;
  }
}
