import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:sotto/crypto/pc3_engine.dart';
import 'package:sotto/data/local_store.dart';
import 'package:sotto/net/file_transfer_engine.dart';
import 'package:sotto/net/peer_node.dart';

Future<void> _waitUntil(
  bool Function() cond, {
  Duration timeout = const Duration(seconds: 8),
}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    if (cond()) return;
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
}

void main() {
  test('Offline receiver on blind relay: clears clock, caps progress at 95% waitingForPeer, NO fake 100% or double ticks', () async {
    final tmp = await Directory.systemTemp.createTemp('sotto_ack_offline_');
    HttpServer? relayServer;
    PeerNode? sender;
    try {
      // Local mock blind relay that accepts EVENT and replies ["OK", id, true, ""]
      relayServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      unawaited(() async {
        await for (final req in relayServer!) {
          if (WebSocketTransformer.isUpgradeRequest(req)) {
            final ws = await WebSocketTransformer.upgrade(req);
            ws.listen((raw) {
              try {
                final arr = jsonDecode(raw as String);
                if (arr is List && arr.isNotEmpty && arr[0] == 'EVENT' && arr[1] is Map) {
                  final id = arr[1]['id'];
                  ws.add(jsonEncode(['OK', id, true, '']));
                }
              } catch (_) {}
            });
          } else {
            req.response.statusCode = 404;
            await req.response.close();
          }
        }
      }());

      final storeA = LocalStore(baseDir: Directory('${tmp.path}/a'));
      storeA.initIdentity('Alice');
      storeA.prefs.dhtEnabled = false;
      storeA.prefs.blindRelaysEnabled = true;
      storeA.prefs.listenPort = 49201;
      storeA.prefs.customRelays = 'ws://127.0.0.1:${relayServer.port}';
      storeA.save();

      final storeB = LocalStore(baseDir: Directory('${tmp.path}/b'));
      storeB.initIdentity('BobOffline');

      sender = PeerNode(storeA);
      await sender.start();
      await _waitUntil(() => sender!.relay.connectedCount >= 1);

      final bobContact = storeA.upsertContact(
        storeB.me!.pubKey,
        'BobOffline',
        48291,
        const [],
      );

      final photoBytes = Uint8List.fromList(List<int>.generate(4000, (i) => i & 0xFF));
      final rec = sender.sendBytesAsFileFast(
        bobContact,
        'photo.jpg',
        'image/jpeg',
        'image',
        photoBytes,
        imageQuality: ImageQualityPreset.original,
      );
      expect(rec, isNotNull);

      // Wait until uploaded to blind relay (clock clears -> delivered == true)
      await _waitUntil(() {
        final m = storeA.messages.firstWhere((x) => x.id == rec!.id);
        final p = sender!.transferEngine.progressFor(rec!.id)?.value;
        return m.delivered || p?.state == TransferState.failed;
      }, timeout: const Duration(seconds: 15));

      final msg = storeA.messages.firstWhere((x) => x.id == rec!.id);
      final prog = sender.transferEngine.progressFor(rec!.id)!.value;

      // Clock is gone (delivered = true), but receiver NEVER ACKed -> NO double ticks, NO fake 100%!
      expect(msg.delivered, isTrue, reason: 'state=${prog.state} err=${prog.error} pct=${prog.percent}');
      expect(msg.acked, isFalse);
      expect(msg.read, isFalse);
      expect(prog.state, equals(TransferState.waitingForPeer));
      expect(prog.percent, equals(95));
      expect(prog.percent, lessThan(100));

      // Even if a bulk read receipt arrives for the peer, un-acked media must NOT get double ticks!
      storeA.markAllSentReadForPeer(bobContact.id);
      final msgAfterBulkRead = storeA.messages.firstWhere((x) => x.id == rec.id);
      expect(msgAfterBulkRead.acked, isFalse);
      expect(msgAfterBulkRead.read, isFalse);
    } finally {
      sender?.stop();
      await relayServer?.close(force: true);
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    }
  });

  test('Real two-node photo & voice delivery: receiver displays both without crash, empty wireText, sender gets 100% + double ticks ONLY on real ACK', () async {
    final tmp = await Directory.systemTemp.createTemp('sotto_ack_e2e_');
    PeerNode? alice;
    PeerNode? bob;
    try {
      final storeA = LocalStore(baseDir: Directory('${tmp.path}/alice'));
      storeA.initIdentity('Alice');
      storeA.prefs.dhtEnabled = false;
      storeA.prefs.blindRelaysEnabled = false;
      storeA.prefs.listenPort = 49211;
      storeA.save();

      final storeB = LocalStore(baseDir: Directory('${tmp.path}/bob'));
      storeB.initIdentity('Bob');
      storeB.prefs.dhtEnabled = false;
      storeB.prefs.blindRelaysEnabled = false;
      storeB.prefs.listenPort = 49212;
      storeB.save();

      alice = PeerNode(storeA);
      bob = PeerNode(storeB);
      await alice.start();
      await bob.start();

      final bobContactOnAlice = storeA.upsertContact(
        storeB.me!.pubKey,
        'Bob',
        bob.listenPort,
        const ['127.0.0.1'],
      );
      storeB.upsertContact(
        storeA.me!.pubKey,
        'Alice',
        alice.listenPort,
        const ['127.0.0.1'],
      );

      // Establish direct TCP connection
      final connected = await alice.connectByAddress('127.0.0.1:${bob.listenPort}');
      expect(connected.id, equals(storeB.me!.pubHex));
      await _waitUntil(() => alice!.isPeerOnline(bobContactOnAlice.id));

      // 1) Send a 120 KB photo
      final photoBytes = Uint8List.fromList(List<int>.generate(120 * 1024, (i) => (i * 31) & 0xFF));
      final photoRec = alice.sendBytesAsFileFast(
        bobContactOnAlice,
        'sunset.jpg',
        'image/jpeg',
        'image',
        photoBytes,
        imageQuality: ImageQualityPreset.original,
      );
      expect(photoRec, isNotNull);

      // 2) Send a 48 KB voice note
      final voiceBytes = Uint8List.fromList(List<int>.generate(48 * 1024, (i) => (i * 17) & 0xFF));
      final voiceRec = alice.sendBytesAsFileFast(
        bobContactOnAlice,
        'voice_test.m4a',
        'audio/mp4',
        'voice',
        voiceBytes,
        durSec: 4,
      );
      expect(voiceRec, isNotNull);

      // Wait until Bob receives BOTH and Alice receives real device ACKs for BOTH
      await _waitUntil(() {
        final bobMsgs = storeB.getMessages(storeA.me!.pubHex);
        final aPhoto = storeA.messages.firstWhere((m) => m.id == photoRec!.id);
        final aVoice = storeA.messages.firstWhere((m) => m.id == voiceRec!.id);
        return bobMsgs.any((m) => m.id == photoRec!.id) &&
            bobMsgs.any((m) => m.id == voiceRec!.id) &&
            aPhoto.acked &&
            aVoice.acked;
      });

      // Verify Bob received & saved BOTH media files cleanly with empty wireText
      final bobMsgs = storeB.getMessages(storeA.me!.pubHex);
      final bobPhoto = bobMsgs.firstWhere((m) => m.id == photoRec!.id);
      final bobVoice = bobMsgs.firstWhere((m) => m.id == voiceRec!.id);

      expect(bobPhoto.kind, equals('image'));
      expect(bobPhoto.localPath, isNotEmpty);
      expect(bobPhoto.wireText, isEmpty);
      expect(await storeB.readMediaBytesAsync(bobPhoto.localPath), equals(photoBytes));

      expect(bobVoice.kind, equals('voice'));
      expect(bobVoice.durationSec, equals(4));
      expect(bobVoice.localPath, isNotEmpty);
      expect(bobVoice.wireText, isEmpty);
      expect(await storeB.readMediaBytesAsync(bobVoice.localPath), equals(voiceBytes));

      // Verify Alice got real double ticks (acked == true) AND 100% completed progress
      final aPhoto = storeA.messages.firstWhere((m) => m.id == photoRec!.id);
      final aVoice = storeA.messages.firstWhere((m) => m.id == voiceRec!.id);
      expect(aPhoto.delivered, isTrue);
      expect(aPhoto.acked, isTrue);
      expect(alice.transferEngine.progressFor(photoRec!.id)!.value.state, equals(TransferState.completed));
      expect(alice.transferEngine.progressFor(photoRec.id)!.value.percent, equals(100));

      expect(aVoice.delivered, isTrue);
      expect(aVoice.acked, isTrue);
      expect(alice.transferEngine.progressFor(voiceRec!.id)!.value.state, equals(TransferState.completed));
      expect(alice.transferEngine.progressFor(voiceRec.id)!.value.percent, equals(100));
    } finally {
      alice?.stop();
      bob?.stop();
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    }
  });

  test('Failed file delivery transitions to TransferState.failed (retryable, never stuck at 100%)', () async {
    final tmp = await Directory.systemTemp.createTemp('sotto_ack_fail_');
    PeerNode? sender;
    try {
      final storeA = LocalStore(baseDir: Directory('${tmp.path}/a'));
      storeA.initIdentity('Alice');
      storeA.prefs.dhtEnabled = false;
      storeA.prefs.blindRelaysEnabled = false;
      storeA.prefs.listenPort = 49221;
      storeA.save();

      final storeB = LocalStore(baseDir: Directory('${tmp.path}/b'));
      storeB.initIdentity('BobUnreachable');

      sender = PeerNode(storeA);
      await sender.start();

      final bob = storeA.upsertContact(storeB.me!.pubKey, 'BobUnreachable', 48291, const []);
      final rec = sender.sendBytesAsFileFast(
        bob,
        'fail.jpg',
        'image/jpeg',
        'image',
        Uint8List.fromList([1, 2, 3, 4, 5]),
        imageQuality: ImageQualityPreset.original,
      );
      expect(rec, isNotNull);

      await _waitUntil(() {
        final p = sender!.transferEngine.progressFor(rec!.id)?.value;
        return p != null && p.state == TransferState.failed;
      });

      final msg = storeA.messages.firstWhere((m) => m.id == rec!.id);
      final prog = sender.transferEngine.progressFor(rec!.id)!.value;
      expect(msg.delivered, isFalse);
      expect(msg.acked, isFalse);
      expect(prog.state, equals(TransferState.failed));
    } finally {
      sender?.stop();
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    }
  });

  test('Corrupt incoming file payload is caught cleanly without crashing receiver or sending false ACK', () async {
    final tmp = await Directory.systemTemp.createTemp('sotto_corrupt_file_');
    PeerNode? alice;
    PeerNode? bob;
    try {
      final storeA = LocalStore(baseDir: Directory('${tmp.path}/a'));
      storeA.initIdentity('Alice');
      storeA.prefs.dhtEnabled = false;
      storeA.prefs.blindRelaysEnabled = false;
      storeA.prefs.listenPort = 49231;
      storeA.save();

      final storeB = LocalStore(baseDir: Directory('${tmp.path}/b'));
      storeB.initIdentity('Bob');
      storeB.prefs.dhtEnabled = false;
      storeB.prefs.blindRelaysEnabled = false;
      storeB.prefs.listenPort = 49232;
      storeB.save();

      alice = PeerNode(storeA);
      bob = PeerNode(storeB);
      await alice.start();
      await bob.start();

      storeA.upsertContact(storeB.me!.pubKey, 'Bob', bob.listenPort, const ['127.0.0.1']);
      storeB.upsertContact(storeA.me!.pubKey, 'Alice', alice.listenPort, const ['127.0.0.1']);

      // Seal a corrupt base64 file frame from Alice to Bob and feed it via BlindRelay handler
      final badPayload = Uint8List.fromList(utf8.encode(jsonEncode({
        't': 'file',
        'id': 'corrupt_msg_1',
        'name': 'Alice',
        'fname': 'broken.jpg',
        'mime': 'image/jpeg',
        'kind': 'image',
        'data': '%%%INVALID_BASE64%%%',
        'ts': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      })));
      final wire = Pc3Engine.sealForPeer(storeA.me!, storeB.me!.pubKey, 3, badPayload);
      bob.relay.onBlindContentReceived?.call(wire);

      // Give async Isolate handler time to catch the FormatException cleanly
      await Future<void>.delayed(const Duration(milliseconds: 250));

      // Bob must NOT crash and must NOT store a broken message
      expect(storeB.messages.any((m) => m.id == 'corrupt_msg_1'), isFalse);
    } finally {
      alice?.stop();
      bob?.stop();
      try {
        await tmp.delete(recursive: true);
      } catch (_) {}
    }
  });
}
