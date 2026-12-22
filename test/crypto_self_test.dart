import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:sotto/crypto/pc3_engine.dart';
import 'package:sotto/crypto/self_tests.dart';
import 'package:sotto/data/local_store.dart';
import 'package:sotto/data/models.dart';

void main() {
  group('Sotto Cryptographic Self-Tests', () {
    final results = SottoSelfTests.runAll();
    for (final item in results) {
      test(item.name, () {
        expect(item.passed, isTrue, reason: item.detail);
      });
    }
  });

  group('LocalStore Vault & Security', () {
    late Directory tmpDir;

    setUp(() {
      tmpDir = Directory.systemTemp.createTempSync('sotto_test_');
    });

    tearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });

    test('persists identity, contacts, messages, and encrypted media across reload', () {
      final s1 = LocalStore(baseDir: tmpDir);
      s1.initIdentity('Alice');
      final bob = Pc3Engine.createIdentity('Bob');
      final bobRec = s1.upsertContact(bob.pubKey, 'Bob', 48291, ['192.168.1.9']);
      final mediaBytes = Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9, 10]);
      final path = s1.saveMediaFile('sample.bin', mediaBytes);
      s1.addMessage(
        MessageRecord(
          id: 'm1',
          peerId: bobRec.id,
          fromMe: true,
          kind: 'file',
          body: 'hello',
          fileName: 'sample.bin',
          localPath: path,
          fileSize: mediaBytes.length,
          timestamp: 1700000000,
          delivered: true,
        ),
      );

      final s2 = LocalStore(baseDir: tmpDir);
      expect(s2.hasIdentity, isTrue);
      expect(s2.me!.displayName, 'Alice');
      expect(s2.findContact(bobRec.id)?.name, 'Bob');
      expect(s2.getMessages(bobRec.id).length, 1);
      expect(s2.readMediaBytes(path), equals(mediaBytes));

      // Hard delete removes record AND wipes media file
      expect(s2.removeMessage('m1'), isTrue);
      expect(File(path).existsSync(), isFalse);
    });

    test('PIN, Duress Wipe PIN & plausible deniability 64-byte opaque field', () {
      final s = LocalStore(baseDir: tmpDir);
      s.initIdentity('Alice');
      expect(s.prefs.lockAuxHex.length, 128);

      s.setPin('1234');
      expect(s.checkPinOrWipe('1234'), 1);
      expect(s.checkPinOrWipe('0000'), 0);

      final err = s.setWipePin('1234', '9999');
      expect(err, isNull);
      expect(s.prefs.lockAuxHex.length, 128);
      expect(s.checkPinOrWipe('1234'), 1);
      expect(s.checkPinOrWipe('9999'), 2);

      s.executeEmergencyWipe();
      expect(s.hasIdentity, isFalse);
      expect(s.contacts, isEmpty);
      expect(s.messages, isEmpty);
      expect(s.hasLockPin, isFalse);
    });

    test('128-bit one-time burn tokens work once only', () {
      final s = LocalStore(baseDir: tmpDir);
      s.initIdentity('Alice');
      final tok = s.createOneTimeToken();
      expect(tok.length, 32);
      expect(s.consumeOneTimeToken(tok.substring(0, 8)), isFalse);
      expect(s.consumeOneTimeToken(tok), isTrue);
      expect(s.consumeOneTimeToken(tok), isFalse);
    });
  });
}
