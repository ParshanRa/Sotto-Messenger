import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:sotto/crypto/group_engine.dart';
import 'package:sotto/crypto/pc3_engine.dart';
import 'package:sotto/crypto/pc4_engine.dart';
import 'package:sotto/crypto/sha.dart';
import 'package:sotto/crypto/sotto_id.dart';
import 'package:sotto/crypto/x25519.dart';
import 'package:sotto/net/app_updater.dart';
import 'package:sotto/net/parallel_connector.dart';
import 'package:sotto/net/rendezvous_relay.dart';

Identity _makeIdentity(String name) => Pc3Engine.createIdentity(name);

void main() {
  group('1 & 5) Rendezvous Relays, Diversity, Signed Presence & IP-Change Resilience', () {
    test('Deterministic 3 Rendezvous relays match on both sides and span distinct operator/country/network', () {
      const peerId = 'sotto:0482-abcd-ef01-2345-6789-abcd-ef01-2345-6789-abcd';
      final sideA = RendezvousPool.selectRelaysForId(peerId, count: 3);
      final sideB = RendezvousPool.selectRelaysForId(peerId, count: 3);

      expect(sideA.length, 3);
      expect(sideA.map((r) => r.url).toList(), sideB.map((r) => r.url).toList());
      // Strict diversity check: 3 distinct operators, 3 distinct countries, 3 distinct networks
      expect(sideA.map((r) => r.operator).toSet().length, 3);
      expect(sideA.map((r) => r.country).toSet().length, 3);
      expect(sideA.map((r) => r.network).toSet().length, 3);
    });

    test('Signed presence record verifies valid, rejects tampered, wrong-key, and expired records', () {
      final alice = _makeIdentity('Alice');
      final bob = _makeIdentity('Bob');
      const now = 1750000000;

      final valid = SignedPresenceRecord.createSigned(
        privKey32: alice.privKey,
        pubKey32: alice.pubKey,
        host: '203.0.113.10',
        port: 48291,
        timestampSec: now,
        ttlSec: 300,
      );
      expect(valid.verify(nowSec: now + 60, expectedPub32: alice.pubKey), isTrue);

      // Tampered IP -> rejected
      final tampered = SignedPresenceRecord(
        pubHex: valid.pubHex,
        host: '198.51.100.99',
        port: valid.port,
        timestampSec: valid.timestampSec,
        ttlSec: valid.ttlSec,
        sigHex: valid.sigHex,
      );
      expect(tampered.verify(nowSec: now + 60, expectedPub32: alice.pubKey), isFalse);

      // Wrong expected peer key -> rejected
      expect(valid.verify(nowSec: now + 60, expectedPub32: bob.pubKey), isFalse);

      // Expired TTL -> rejected
      expect(valid.verify(nowSec: now + 301, expectedPub32: alice.pubKey), isFalse);
    });

    test('Presence tag rotates per epoch and both peers derive identical tags', () {
      final alice = _makeIdentity('Alice');
      final bob = _makeIdentity('Bob');
      final sharedAB = X25519.sharedSecret(alice.privKey, bob.pubKey);
      final sharedBA = X25519.sharedSecret(bob.privKey, alice.pubKey);

      const t1 = 1750000000;
      const t2 = t1 + 4 * 3600; // Next 4-hour epoch

      final tagA1 = SignedPresenceRecord.deriveRotatingTag(sharedAB, nowSec: t1);
      final tagB1 = SignedPresenceRecord.deriveRotatingTag(sharedBA, nowSec: t1);
      final tagA2 = SignedPresenceRecord.deriveRotatingTag(sharedAB, nowSec: t2);

      expect(tagA1, tagB1);
      expect(tagA1.length, 64);
      expect(tagA1, isNot(tagA2));
    });

    test('IP change mid-send: sender discovers new IP from Rendezvous or falls back to Blind Relay without losing message', () async {
      final alice = _makeIdentity('Alice');
      final bob = _makeIdentity('Bob');
      final shared = X25519.sharedSecret(alice.privKey, bob.pubKey);
      final transport = InMemoryRendezvousTransport();
      final rdv = RendezvousManager(transport);
      const now = 1750000000;

      // Bob initially online at old IP 198.51.100.1
      await rdv.publishPresence(
        targetIdForRelays: bob.pubHex,
        sharedSecret32: shared,
        record: SignedPresenceRecord.createSigned(
          privKey32: bob.privKey,
          pubKey32: bob.pubKey,
          host: '198.51.100.1',
          port: 48291,
          timestampSec: now,
        ),
        nowSec: now,
      );

      // Mid-send: Bob's IP changes to 203.0.113.77:51000 and publishes fresh signed presence
      await rdv.publishPresence(
        targetIdForRelays: bob.pubHex,
        sharedSecret32: shared,
        record: SignedPresenceRecord.createSigned(
          privKey32: bob.privKey,
          pubKey32: bob.pubKey,
          host: '203.0.113.77',
          port: 51000,
          timestampSec: now + 5,
        ),
        nowSec: now + 5,
      );

      // Alice looks up latest verified presence -> gets the NEW IP immediately
      final latest = await rdv.lookupLatestPresence(
        targetIdForRelays: bob.pubHex,
        sharedSecret32: shared,
        expectedPeerPub32: bob.pubKey,
        nowSec: now + 10,
      );
      expect(latest, isNotNull);
      expect(latest!.host, '203.0.113.77');
      expect(latest.port, 51000);

      // If direct connection to new IP still fails (e.g. Bob temporarily offline),
      // ParallelPathRace falls back to Blind Relay so the message is NEVER lost!
      final blindInbox = <String>[];
      final res = await ParallelPathRace.race<String>(
        attempts: [
          PathAttempt(
            kind: TransportPathKind.rendezvousDirect,
            capabilityBit: SottoCapFlags.rendezvous,
            run: (_) async => null, // direct dial failed mid-handoff
          ),
        ],
        blindRelayFallback: () async {
          blindInbox.add('sealed-msg-1');
          return 'queued-on-blind-relay';
        },
      );
      expect(res, isNotNull);
      expect(res!.usedBlindRelayFallback, isTrue);
      expect(blindInbox, contains('sealed-msg-1'));
    });

    test('Relay self-healing: dead relay replaced by first valid member; concurrent & forged announcements rejected', () {
      final alice = _makeIdentity('Alice');
      final bob = _makeIdentity('Bob');
      final mallory = _makeIdentity('Mallory');
      final transport = InMemoryRendezvousTransport();

      final members = {alice.pubHex, bob.pubHex};
      const scopeId = 'group-self-heal-scope';
      final healerA = RelaySelfHealer(scopeId: scopeId, authorizedMemberPubHexes: members);
      final healerB = RelaySelfHealer(scopeId: scopeId, authorizedMemberPubHexes: members);

      final deadUrl = healerA.activeRelays.first.url;
      transport.markDead(deadUrl);

      // Forged announcement by non-member Mallory -> REJECTED
      final forged = SignedRelayReplacement.createSigned(
        scopeId: scopeId,
        deadRelayUrl: deadUrl,
        replacementUrl: 'wss://evil.example',
        proposerPriv32: mallory.privKey,
        proposerPub32: mallory.pubKey,
        timestampSec: 1750000001,
      );
      expect(healerA.applyReplacement(forged), isFalse);
      expect(healerB.applyReplacement(forged), isFalse);

      // Alice detects dead relay first (t=100) and proposes replacement
      final annAlice = healerA.proposeReplacement(
        deadRelayUrl: deadUrl,
        myPriv32: alice.privKey,
        myPub32: alice.pubKey,
        isAlive: transport.isRelayAlive,
        timestampSec: 1750000100,
      )!;
      // Bob also notices concurrently (t=102)
      final annBob = healerB.proposeReplacement(
        deadRelayUrl: deadUrl,
        myPriv32: bob.privKey,
        myPub32: bob.pubKey,
        isAlive: transport.isRelayAlive,
        timestampSec: 1750000102,
      )!;

      // Apply both announcements on both healers in opposite orders -> Alice (earliest) wins on BOTH!
      expect(healerA.applyReplacement(annAlice), isTrue);
      expect(healerA.applyReplacement(annBob), isFalse); // Later concurrent cancelled

      expect(healerB.applyReplacement(annBob), isTrue);
      expect(healerB.applyReplacement(annAlice), isTrue); // Earlier valid announcement supersedes!

      expect(healerA.winningReplacementFor(deadUrl)!.proposerPubHex, alice.pubHex);
      expect(healerB.winningReplacementFor(deadUrl)!.proposerPubHex, alice.pubHex);
      expect(healerA.activeRelays.any((r) => r.url == deadUrl), isFalse);
      expect(
        healerA.activeRelays.map((r) => r.url).toList(),
        healerB.activeRelays.map((r) => r.url).toList(),
      );
    });
  });

  group('2) Sotto Short ID v2 & Backward Compatibility', () {
    test('v2 encode/decode roundtrip, capability flags, bad checksum rejected, and v1 still works', () {
      final alice = _makeIdentity('Alice');
      final bob = _makeIdentity('Bob');

      final fp20 = SottoId.computeFingerprint20(alice.pubKey, pqEk: alice.pqEk);
      final caps = SottoCapFlags.lan | SottoCapFlags.dht | SottoCapFlags.rendezvous;
      final idV2 = SottoId.encodeV2(fp20, capabilities: caps);

      expect(idV2.startsWith('sotto:'), isTrue);
      expect(SottoId.looksLike(idV2), isTrue);

      final dec = SottoId.decodeV2(idV2);
      expect(dec.version, 2);
      expect(dec.capabilities, caps);
      expect(dec.supportsLan, isTrue);
      expect(dec.supportsDht, isTrue);
      expect(dec.supportsRendezvous, isTrue);
      expect(dec.supportsBluetooth, isFalse);
      expect(dec.supportsBridge, isFalse);

      // Fingerprint matches Alice's X25519 + ML-KEM-768 key, rejects Bob's (MITM / key change)
      expect(SottoId.matchesFingerprint20(dec.fingerprint20Hex, alice.pubKey, pqEk: alice.pqEk), isTrue);
      expect(SottoId.matchesFingerprint20(dec.fingerprint20Hex, bob.pubKey, pqEk: bob.pqEk), isFalse);

      // Corrupted checksum -> clear FormatException, never crashes or returns bogus peer
      // Mutate the second-to-last Base32 char (guaranteed inside CRC-16, not trailing pad bits)
      final idx = idV2.length - 2;
      final ch = idV2[idx];
      final flipped = ch == 'a' ? 'b' : 'a';
      final badId = idV2.substring(0, idx) + flipped + idV2.substring(idx + 1);
      expect(() => SottoId.decodeV2(badId), throwsA(isA<FormatException>()));
      expect(SottoId.tryDecodeV2(badId), isNull);

      // Backward compatibility: legacy v1 SOT-... ID still decodes cleanly
      final v1 = SottoId.encode('192.168.1.42', 48291, null, pub32: alice.pubKey)!;
      expect(SottoId.looksLike(v1), isTrue);
      final decV1 = SottoId.tryDecode(v1);
      expect(decV1, isNotNull);
      expect(decV1!.kind, 'direct');
      expect(decV1.host, '192.168.1.42');
    });
  });

  group('3) Parallel Multi-Path Race & Deduplication', () {
    test('First authenticated path wins, losers are cancelled, capability flags respected, dedup prevents double delivery', () async {
      var slowCancelled = false;
      var bluetoothRan = false;

      final res = await ParallelPathRace.race<String>(
        capabilities: SottoCapFlags.lan | SottoCapFlags.dht, // Bluetooth disabled
        attempts: [
          PathAttempt(
            kind: TransportPathKind.lan,
            capabilityBit: SottoCapFlags.lan,
            run: (tok) async {
              await Future<void>.delayed(const Duration(milliseconds: 10));
              return tok.isCancelled ? null : 'lan-auth-ok';
            },
          ),
          PathAttempt(
            kind: TransportPathKind.dht,
            capabilityBit: SottoCapFlags.dht,
            run: (tok) async {
              tok.onCancel(() => slowCancelled = true);
              await Future<void>.delayed(const Duration(milliseconds: 1500));
              return tok.isCancelled ? null : 'dht-late';
            },
          ),
          PathAttempt(
            kind: TransportPathKind.bluetooth,
            capabilityBit: SottoCapFlags.bluetooth,
            run: (_) async {
              bluetoothRan = true;
              return 'bt';
            },
          ),
        ],
      );

      expect(res, isNotNull);
      expect(res!.winnerPath, TransportPathKind.lan);
      expect(res.value, 'lan-auth-ok');
      expect(slowCancelled, isTrue);
      expect(bluetoothRan, isFalse);

      // Deduplication check
      final dedup = MessageDeduplicator();
      expect(dedup.markIfNew('msg-42'), isTrue);
      expect(dedup.markIfNew('msg-42'), isFalse); // Duplicate blocked
      expect(dedup.markIfNew('msg-43'), isTrue);
    });
  });

  group('4) E2EE Small-Group Engine over 5 Blind Relays + DHT Fallback', () {
    test('Create group, deliver to all members, rotate keys on remove & add, and deliver via DHT when relays are down', () async {
      final alice = _makeIdentity('Alice');
      final bob = _makeIdentity('Bob');
      final charlie = _makeIdentity('Charlie');
      final dave = _makeIdentity('Dave');

      final relays = InMemoryRendezvousTransport();
      final dhtFallback = InMemoryGroupDht();

      // Alice creates group with Bob & Charlie
      final groupAlice = SottoGroupEngine.create(
        name: 'Core Team',
        creator: alice,
        initialMemberPqEks: {
          bob.pubHex: bob.pqEk,
          charlie.pubHex: charlie.pqEk,
        },
      );
      expect(groupAlice.blindRelays.length, 5);
      expect(groupAlice.rendezvousHealer.activeRelays.length, 3);

      // Distribute Group Key + Sender Key via PQ hybrid Pc4Engine (ML-KEM-768 + X25519)
      final aliceSessions = <String, Pc4SessionState>{};
      final invites1 = groupAlice.buildMemberKeyDistributions(
        sender: alice,
        memberPc4Sessions: aliceSessions,
      );
      expect(invites1.length, 2);

      final bobSessFromAlice = Pc4SessionState();
      final charlieSessFromAlice = Pc4SessionState();
      final groupBob = SottoGroupEngine.acceptKeyInvite(
        me: bob,
        senderPub32: alice.pubKey,
        senderPc4Session: bobSessFromAlice,
        invite: invites1.firstWhere((i) => i.targetPubHex == bob.pubHex),
      );
      final groupCharlie = SottoGroupEngine.acceptKeyInvite(
        me: charlie,
        senderPub32: alice.pubKey,
        senderPc4Session: charlieSessFromAlice,
        invite: invites1.firstWhere((i) => i.targetPubHex == charlie.pubHex),
      );

      // Alice sends epoch-1 message -> published to 5 blind relays -> Bob & Charlie both decrypt
      final env1 = groupAlice.sealMessage(sender: alice, plaintext: 'Hello epoch 1!');
      final pub1 = await groupAlice.publishEnvelope(
        env: env1,
        relayTransport: relays,
        dhtFallback: dhtFallback,
      );
      expect(pub1.relayCount, 5);
      expect(pub1.usedDhtFallback, isFalse);

      final bobMsgs1 = await groupBob.fetchMessages(relayTransport: relays);
      final charlieMsgs1 = await groupCharlie.fetchMessages(relayTransport: relays);
      expect(bobMsgs1.single.plaintext, 'Hello epoch 1!');
      expect(charlieMsgs1.single.plaintext, 'Hello epoch 1!');
      // Duplicate fetch returns empty (deduped)
      expect(await groupBob.fetchMessages(relayTransport: relays), isEmpty);

      // REMOVE Charlie -> rotates to epoch 2, key only distributed to Bob!
      final invites2 = groupAlice.removeMember(
        removedPubHex: charlie.pubHex,
        admin: alice,
        memberPc4Sessions: aliceSessions,
      );
      expect(groupAlice.epoch, 2);
      expect(invites2.map((i) => i.targetPubHex), [bob.pubHex]);

      SottoGroupEngine.acceptKeyInvite(
        me: bob,
        senderPub32: alice.pubKey,
        senderPc4Session: bobSessFromAlice,
        invite: invites2.single,
        existing: groupBob,
      );

      final env2 = groupAlice.sealMessage(sender: alice, plaintext: 'Secret after Charlie removed');
      expect(groupBob.openMessage(env2)!.plaintext, 'Secret after Charlie removed');
      // Removed member Charlie CANNOT decrypt epoch-2 message!
      expect(() => groupCharlie.openMessage(env2), throwsStateError);

      // ADD Dave -> rotates to epoch 3!
      final invites3 = groupAlice.addMember(
        newMemberPubHex: dave.pubHex,
        newMemberPqEk: dave.pqEk,
        admin: alice,
        memberPc4Sessions: aliceSessions,
      );
      expect(groupAlice.epoch, 3);
      final daveSessFromAlice = Pc4SessionState();
      final groupDave = SottoGroupEngine.acceptKeyInvite(
        me: dave,
        senderPub32: alice.pubKey,
        senderPc4Session: daveSessFromAlice,
        invite: invites3.firstWhere((i) => i.targetPubHex == dave.pubHex),
      );
      SottoGroupEngine.acceptKeyInvite(
        me: bob,
        senderPub32: alice.pubKey,
        senderPc4Session: bobSessFromAlice,
        invite: invites3.firstWhere((i) => i.targetPubHex == bob.pubHex),
        existing: groupBob,
      );

      // New member Dave CANNOT decrypt epoch-1 or epoch-2 messages (backward secrecy)!
      expect(() => groupDave.openMessage(env1), throwsStateError);
      expect(() => groupDave.openMessage(env2), throwsStateError);

      // Kill ALL 5 blind relays -> message MUST still arrive via DHT fallback!
      for (final r in groupAlice.blindRelays) {
        relays.markDead(r.url);
      }
      final env3 = groupAlice.sealMessage(sender: alice, plaintext: 'Delivered over DHT fallback!');
      final pub3 = await groupAlice.publishEnvelope(
        env: env3,
        relayTransport: relays,
        dhtFallback: dhtFallback,
      );
      expect(pub3.relayCount, 0);
      expect(pub3.usedDhtFallback, isTrue);

      final daveMsgs3 = await groupDave.fetchMessages(
        relayTransport: relays,
        dhtFallback: dhtFallback,
      );
      expect(daveMsgs3.single.plaintext, 'Delivered over DHT fallback!');
    });
  });

  group('6) In-App Updater & SHA256SUMS Verification', () {
    test('Detects newer release, honors skip & remind-later, verifies SHA256SUMS, and blocks mismatched hash', () async {
      final fakeReleaseJson = <String, dynamic>{
        'tag_name': 'v1.4.0',
        'body': 'New Rendezvous & security fixes',
        'html_url': 'https://github.com/ParshanRa/Sotto-Messenger/releases/tag/v1.4.0',
        'assets': [
          {
            'name': 'Sotto-Setup-x64.exe',
            'browser_download_url': 'https://example.invalid/Sotto-Setup-x64.exe',
          },
          {
            'name': 'SHA256SUMS.txt',
            'browser_download_url': 'https://example.invalid/SHA256SUMS.txt',
          },
        ],
      };

      // Newer version detected
      final found = await AppUpdater.checkForUpdate(
        currentVer: '1.3.0',
        platformOverride: 'windows',
        fetchJsonOverride: () async => fakeReleaseJson,
      );
      expect(found, isNotNull);
      expect(found!.tagName, 'v1.4.0');
      expect(found.assetName, 'Sotto-Setup-x64.exe');

      // Dismissed / Skipped version suppressed on auto-check, still visible on manual check
      final skipped = await AppUpdater.checkForUpdate(
        currentVer: '1.3.0',
        dismissedTag: 'v1.4.0',
        manual: false,
        platformOverride: 'windows',
        fetchJsonOverride: () async => fakeReleaseJson,
      );
      expect(skipped, isNull);

      final manualOverride = await AppUpdater.checkForUpdate(
        currentVer: '1.3.0',
        dismissedTag: 'v1.4.0',
        manual: true,
        platformOverride: 'windows',
        fetchJsonOverride: () async => fakeReleaseJson,
      );
      expect(manualOverride, isNotNull);

      // Remind-later suppresses until timestamp passes
      const now = 1750000000;
      final snoozed = await AppUpdater.checkForUpdate(
        currentVer: '1.3.0',
        remindAfterSec: now + 3600,
        nowSec: now,
        manual: false,
        platformOverride: 'windows',
        fetchJsonOverride: () async => fakeReleaseJson,
      );
      expect(snoozed, isNull);

      // SHA256SUMS valid download succeeds
      final tmp = Directory.systemTemp.createTempSync('sotto_upd_test_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final goodBytes = Uint8List.fromList(utf8.encode('VALID-INSTALLER-PAYLOAD'));
      final goodHash = CryptoPrimitives.toHex(CryptoPrimitives.sha256(goodBytes));
      final sumsTxt = Uint8List.fromList(utf8.encode('$goodHash  Sotto-Setup-x64.exe\n'));

      final verified = await AppUpdater.downloadAndVerify(
        release: found,
        saveDir: tmp,
        downloadBytesOverride: (url) async =>
            url.endsWith('SHA256SUMS.txt') ? sumsTxt : goodBytes,
      );
      expect(verified.file.existsSync(), isTrue);
      expect(verified.sha256Hex, goodHash);

      // SHA256SUMS mismatch -> BLOCKED with UpdateIntegrityException!
      final tamperedBytes = Uint8List.fromList(utf8.encode('TAMPERED-MALICIOUS-BINARY'));
      await expectLater(
        () => AppUpdater.downloadAndVerify(
          release: found,
          saveDir: tmp,
          downloadBytesOverride: (url) async =>
              url.endsWith('SHA256SUMS.txt') ? sumsTxt : tamperedBytes,
        ),
        throwsA(isA<UpdateIntegrityException>()),
      );
    });
  });
}
