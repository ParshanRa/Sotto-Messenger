import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:sotto/crypto/pc3_engine.dart';
import 'package:sotto/crypto/sotto_id.dart';
import 'package:sotto/net/dht_p2p.dart';

void main() {
  test('decodes real 0x0D DHT SOT-ID invite accurately', () {
    const id =
        'SOT-QP6P-ZMHJ-WDBB-0B8Y-Y43H-R8ET-F5TS-GSNM-QGR6-D87Y-NBA7-X0AF-ZGAH-PNWH-5QXQ-CDHK-86YN-S5GV-Q3EV-2GTH-9500';
    final dec = SottoId.tryDecode(id);
    expect(dec, isNotNull);
    expect(dec!.kind, 'dht');
    expect(dec.dhtHashHex, '8d6fd232e356b02d1ef1071c21da79759866b4bc');
    expect(dec.host, '48.102.160.254');
    expect(dec.port, 43732);
    expect(dec.oneTimeToken, '7e814ffc151b57912dfb76363341bd5c');
    expect(dec.keyHashHex, '961bb8ddb1435149');
  });

  test('14-bit PoW node ID verification works', () {
    final id = DhtP2p.generatePowNodeId();
    expect(id.length, 20);
    expect(DhtP2p.verifyPowNodeId(id), isTrue);
    expect(DhtP2p.verifyPowNodeId(Uint8List(20)), isFalse);

    final dht = DhtP2p();
    final ep1 = UdpEndpoint(InternetAddress('198.51.100.10'), 6881);
    final ep2 = UdpEndpoint(InternetAddress('198.51.100.11'), 6881);
    // Sotto peer with invalid PoW is rejected
    expect(dht.tryAddDhtNode(Uint8List(20), ep1, true), isFalse);
    // Public Mainline BEP-5 router without Sotto PoW is accepted
    expect(dht.tryAddDhtNode(Uint8List(20), ep2, false), isTrue);
    expect(dht.dhtNodeCount, 1);
  });

  test('XEd25519 signed presence records verify and reject tampering', () {
    final me = Pc3Engine.createIdentity('Alice');
    final rec = DhtP2p.buildSignedPresenceRecord(me, '203.0.113.5', 48291);
    final ok = DhtP2p.verifySignedPresenceRecord(rec);
    expect(ok, isNotNull);
    expect(ok!.ip, '203.0.113.5');
    expect(ok.port, 48291);
    expect(ok.pubHex, me.pubHex);

    final tampered = rec.replaceFirst('48291', '48292');
    expect(DhtP2p.verifySignedPresenceRecord(tampered), isNull);
  });

  test('bdecode parses BEP-5 dictionary, list, int, and raw bytes', () {
    final sample = Uint8List.fromList(
      ascii.encode('d1:rd2:id20:012345678901234567894:porti48291ee1:y1:re'),
    );
    final parsed = DhtP2p.bdecode(sample) as Map<String, Object>;
    expect(ascii.decode(parsed['y'] as Uint8List), 'r');
    final r = parsed['r'] as Map<String, Object>;
    expect(ascii.decode(r['id'] as Uint8List), '01234567890123456789');
    expect(r['port'], 48291);
  });

  test('/24 subnet quorum ranks multi-subnet consensus highest', () {
    final dht = DhtP2p();
    final candA = UdpEndpoint(InternetAddress('198.51.100.1'), 4000);
    final candB = UdpEndpoint(InternetAddress('198.51.100.2'), 4001);

    // Same /24 voting twice counts as 1 vote
    dht.recordPeerVote('abc123', UdpEndpoint(InternetAddress('10.0.1.1'), 6881), candA);
    dht.recordPeerVote('abc123', UdpEndpoint(InternetAddress('10.0.1.2'), 6881), candA);

    // Two distinct /24 subnets voting for candB counts as 2 votes
    dht.recordPeerVote('abc123', UdpEndpoint(InternetAddress('10.1.0.1'), 6881), candB);
    dht.recordPeerVote('abc123', UdpEndpoint(InternetAddress('10.2.0.1'), 6881), candB);

    final ranked = dht.getRankedLookupResults('abc123');
    expect(ranked.first, candB);
    expect(ranked.last, candA);
  });

  test('OBSU reliable chunked UDP roundtrip between two local DhtP2p nodes', () async {
    final a = DhtP2p();
    final b = DhtP2p();
    final received = Completer<(int, Uint8List)>();
    b.onFrameReceived = (remote, fk, payload) {
      if (!received.isCompleted) received.complete((fk, payload));
    };

    await a.start(enableDht: false);
    await b.start(enableDht: false);
    try {
      // > 2500 bytes forces multi-chunk OBSU reassembly!
      final big = Uint8List.fromList(List<int>.generate(2600, (i) => i & 0xFF));
      final ok = await a.sendReliableFrame(
        UdpEndpoint(InternetAddress.loopbackIPv4, b.localUdpPort),
        0x02,
        big,
        timeoutMs: 3000,
      );
      expect(ok, isTrue);
      final (fk, got) = await received.future.timeout(const Duration(seconds: 3));
      expect(fk, 0x02);
      expect(got, equals(big));
    } finally {
      a.stop();
      b.stop();
    }
  });
}
