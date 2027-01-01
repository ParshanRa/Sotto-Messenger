import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:sotto/crypto/group_engine.dart';
import 'package:sotto/crypto/pc3_engine.dart';
import 'package:sotto/crypto/pc4_engine.dart';
import 'package:sotto/crypto/sha.dart';
import 'package:sotto/crypto/sotto_id.dart';
import 'package:sotto/data/local_store.dart';
import 'package:sotto/net/file_transfer_engine.dart';
import 'package:sotto/net/peer_node.dart';

void main() {
  group('Streaming File Transfer Engine (Chunking, Progress, Cancel, Resume, Failover)', () {
    test('Large 2.5 MB file streams in chunks in background Isolate with exact byte & % progress', () async {
      final tmp = Directory.systemTemp.createTempSync('sotto_xfer_large_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final totalBytes = 2560 * 1024; // 2.5 MB
      final raw = Uint8List(totalBytes);
      for (var i = 0; i < totalBytes; i++) {
        raw[i] = i & 0xFF;
      }
      final f = File('${tmp.path}${Platform.pathSeparator}large.bin')..writeAsBytesSync(raw);

      final engine = StreamingFileTransferEngine();
      final key = CryptoPrimitives.randomBytes(32);
      final receivedChunks = <int, Uint8List>{};
      final observedPercents = <int>[];
      var lastBytes = -1;

      final ok = await engine.sendFileStreaming(
        msgId: 'msg_large_1',
        file: f,
        fileKey32: key,
        routeCount: 3,
        preferDirectRoute: true,
        chunkSize: 128 * 1024,
        concurrency: 4,
        uploadChunk: (enc, routeIdx) async {
          final plain = await decryptChunkInIsolate(chunk: enc, key32: key);
          expect(plain, isNotNull);
          receivedChunks[enc.index] = plain!;
          final p = engine.progressFor('msg_large_1')!.value;
          expect(p.bytesTransferred >= lastBytes, isTrue);
          lastBytes = p.bytesTransferred;
          observedPercents.add(p.percent);
          return true;
        },
      );

      expect(ok, isTrue);
      final finalProg = engine.progressFor('msg_large_1')!.value;
      expect(finalProg.state, TransferState.completed);
      expect(finalProg.bytesTransferred, totalBytes);
      expect(finalProg.percent, 100);
      expect(finalProg.formatProgressText(isFa: false), '2.5 / 2.5 MB');
      expect(finalProg.formatProgressText(isFa: true), '2.5 از 2.5 مگابایت');
      expect(observedPercents.isNotEmpty, isTrue);

      // Reassemble & verify every single byte matches original 2.5 MB file
      final reassembled = BytesBuilder(copy: false);
      for (var i = 0; i < finalProg.totalChunks; i++) {
        reassembled.add(receivedChunks[i]!);
      }
      expect(reassembled.toBytes(), raw);
      engine.disposeAll();
    });

    test('Cancel mid-transfer stops immediately, notifies abort, and leaves zero completed upload', () async {
      final tmp = Directory.systemTemp.createTempSync('sotto_xfer_cancel_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final f = File('${tmp.path}${Platform.pathSeparator}cancel.bin')
        ..writeAsBytesSync(Uint8List(1024 * 1024)); // 1 MB = 16 chunks of 64 KB

      final engine = StreamingFileTransferEngine();
      final key = CryptoPrimitives.randomBytes(32);
      var uploaded = 0;
      var abortNotified = false;

      final ok = await engine.sendFileStreaming(
        msgId: 'msg_cancel_1',
        file: f,
        fileKey32: key,
        routeCount: 2,
        preferDirectRoute: false,
        chunkSize: 64 * 1024,
        concurrency: 2,
        onAbortNotifyPeer: (_) async => abortNotified = true,
        uploadChunk: (enc, _) async {
          uploaded++;
          if (uploaded >= 3) {
            engine.cancelTransfer('msg_cancel_1');
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
          return true;
        },
      );

      expect(ok, isFalse);
      expect(abortNotified, isTrue);
      expect(uploaded < 16, isTrue);
      expect(engine.progressFor('msg_cancel_1')!.value.state, TransferState.cancelled);
      engine.disposeAll();
    });

    test('Disconnect & Resume continues from remaining chunks without restarting from 0', () async {
      final tmp = Directory.systemTemp.createTempSync('sotto_xfer_resume_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final f = File('${tmp.path}${Platform.pathSeparator}resume.bin')
        ..writeAsBytesSync(Uint8List(512 * 1024)); // 8 chunks of 64 KB

      final engine = StreamingFileTransferEngine();
      final key = CryptoPrimitives.randomBytes(32);
      final firstPassChunks = <int>[];

      // Pass 1: connection drops after 3 chunks
      final ok1 = await engine.sendFileStreaming(
        msgId: 'msg_resume_1',
        file: f,
        fileKey32: key,
        routeCount: 1,
        preferDirectRoute: true,
        chunkSize: 64 * 1024,
        concurrency: 1,
        uploadChunk: (enc, _) async {
          if (firstPassChunks.length >= 3) return false; // Simulate disconnect
          firstPassChunks.add(enc.index);
          return true;
        },
      );

      expect(ok1, isFalse);
      expect(engine.progressFor('msg_resume_1')!.value.state, TransferState.paused);
      expect(engine.completedChunkCount('msg_resume_1'), 3);

      // Pass 2: connection restored -> resumes ONLY the remaining 5 chunks (never re-sends 0, 1, 2!)
      final secondPassChunks = <int>[];
      final ok2 = await engine.sendFileStreaming(
        msgId: 'msg_resume_1',
        file: f,
        fileKey32: key,
        routeCount: 1,
        preferDirectRoute: true,
        chunkSize: 64 * 1024,
        concurrency: 2,
        uploadChunk: (enc, _) async {
          secondPassChunks.add(enc.index);
          return true;
        },
      );

      expect(ok2, isTrue);
      expect(secondPassChunks.length, 5);
      for (final alreadySent in firstPassChunks) {
        expect(secondPassChunks.contains(alreadySent), isFalse);
      }
      expect(engine.progressFor('msg_resume_1')!.value.state, TransferState.completed);
      engine.disposeAll();
    });

    test('Multi-relay failover moves chunks off dead route onto healthy routes', () async {
      final tmp = Directory.systemTemp.createTempSync('sotto_xfer_failover_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final f = File('${tmp.path}${Platform.pathSeparator}multi.bin')
        ..writeAsBytesSync(Uint8List(256 * 1024)); // 4 chunks

      final engine = StreamingFileTransferEngine();
      final key = CryptoPrimitives.randomBytes(32);
      final usedRoutes = <int>{};

      final ok = await engine.sendFileStreaming(
        msgId: 'msg_failover_1',
        file: f,
        fileKey32: key,
        routeCount: 3,
        preferDirectRoute: false,
        chunkSize: 64 * 1024,
        concurrency: 3,
        uploadChunk: (enc, routeIdx) async {
          if (routeIdx == 0) return false; // Route 0 is dead
          usedRoutes.add(routeIdx);
          return true;
        },
      );

      expect(ok, isTrue);
      expect(usedRoutes.contains(0), isFalse);
      expect(usedRoutes.isNotEmpty, isTrue);
      engine.disposeAll();
    });

    test('Delete for everyone mid-upload cancels active transfer first and removes message cleanly', () async {
      final tmp = Directory.systemTemp.createTempSync('sotto_del_inflight_');
      addTearDown(() {
        if (tmp.existsSync()) tmp.deleteSync(recursive: true);
      });
      final store = LocalStore(baseDir: tmp);
      store.prefs.dhtEnabled = false;
      store.prefs.blindRelaysEnabled = false;
      store.initIdentity('Kasra');
      final peer = store.upsertContact(
        Pc3Engine.createIdentity('Omid').pubKey,
        'Omid',
        48291,
        [],
      );
      final node = PeerNode(store);
      addTearDown(node.stop);

      final rec = node.sendBytesAsFileFast(
        peer,
        'heavy_photo.jpg',
        'image/jpeg',
        'image',
        Uint8List(256 * 1024),
      );
      expect(rec, isNotNull);
      expect(store.getMessages(peer.id).any((m) => m.id == rec!.id), isTrue);

      // Immediately delete for everyone while upload is in-flight!
      node.deleteMessageUnified(peer, rec!.id, forEveryone: true);

      expect(node.transferEngine.isTransferActive(rec.id), isFalse);
      expect(store.getMessages(peer.id).any((m) => m.id == rec.id), isFalse);
    });

    test('Image compression supports fast, balanced, and original presets', () async {
      // Build a synthetic JPEG with 16 KB of EXIF/APP1 metadata + minimal SOS scan
      final exifPayload = Uint8List(16 * 1024);
      final jpeg = BytesBuilder()
        ..add([0xFF, 0xD8]) // SOI
        ..add([0xFF, 0xE1, (exifPayload.length + 2) >> 8, (exifPayload.length + 2) & 0xFF])
        ..add(exifPayload)
        ..add([0xFF, 0xDA, 0x00, 0x08, 1, 2, 3, 4, 5, 6, 0xFF, 0xD9]);
      final rawJpeg = jpeg.toBytes();

      final orig = await ImageCompressor.compressBytes(rawJpeg, ImageQualityPreset.original);
      final bal = await ImageCompressor.compressBytes(rawJpeg, ImageQualityPreset.balanced);
      final fast = await ImageCompressor.compressBytes(rawJpeg, ImageQualityPreset.fast);

      expect(orig, rawJpeg); // Original untouched byte-for-byte
      expect(bal.length < rawJpeg.length, isTrue); // Balanced strips bloat
      expect(fast.length < rawJpeg.length, isTrue); // Fast strips bloat
      expect(bal[0] == 0xFF && bal[1] == 0xD8, isTrue); // Valid JPEG SOI preserved
    });
  });

  group('Group Admin Permissions & Adding Member by Sotto ID', () {
    test('Only admins can rename, add/remove members, or promote/demote; creator cannot be demoted or removed', () {
      final creator = Pc3Engine.createIdentity('Creator');
      final bob = Pc3Engine.createIdentity('Bob');
      final charlie = Pc3Engine.createIdentity('Charlie');
      final outsider = Pc3Engine.createIdentity('Outsider');

      final group = SottoGroupEngine.create(
        name: 'Sotto Devs',
        creator: creator,
        initialMemberPqEks: {
          bob.pubHex: bob.pqEk,
          charlie.pubHex: charlie.pqEk,
        },
      );
      final sessions = <String, Pc4SessionState>{};

      // Non-admin Bob CANNOT rename, add, remove, or promote
      expect(() => group.renameGroup(actor: bob, newName: 'Hacked'), throwsStateError);
      expect(
        () => group.removeMember(removedPubHex: charlie.pubHex, admin: bob, memberPc4Sessions: sessions),
        throwsStateError,
      );
      expect(() => group.promoteAdmin(actor: bob, targetPubHex: charlie.pubHex), throwsStateError);

      // Creator promotes Bob to Admin -> Bob CAN now rename & add outsider by Sotto ID v2!
      group.promoteAdmin(actor: creator, targetPubHex: bob.pubHex);
      expect(group.isAdmin(bob.pubHex), isTrue);
      group.renameGroup(actor: bob, newName: 'Sotto Core');
      expect(group.name, 'Sotto Core');

      // Add outsider by Sotto ID v2 even though outsider is NOT in contacts!
      final outsiderFp20 = SottoId.computeFingerprint20(outsider.pubKey, pqEk: outsider.pqEk);
      final outsiderSottoId = SottoId.encodeV2(outsiderFp20);
      group.addMemberBySottoId(
        rawSottoId: outsiderSottoId,
        admin: bob,
        memberPc4Sessions: sessions,
        resolvedPub32: outsider.pubKey,
        resolvedPqEk: outsider.pqEk,
      );
      expect(group.memberPubHexes.contains(outsider.pubHex), isTrue);

      // Promoted admin Bob CANNOT demote or remove the Creator!
      expect(() => group.demoteAdmin(actor: bob, targetPubHex: creator.pubHex), throwsStateError);
      expect(
        () => group.removeMember(removedPubHex: creator.pubHex, admin: bob, memberPc4Sessions: sessions),
        throwsStateError,
      );

      // Creator CAN demote Bob and CAN voluntarily leave the group
      group.demoteAdmin(actor: creator, targetPubHex: bob.pubHex);
      expect(group.isAdmin(bob.pubHex), isFalse);
      group.leaveGroup(creator.pubHex);
      expect(group.memberPubHexes.contains(creator.pubHex), isFalse);
    });
  });
}
