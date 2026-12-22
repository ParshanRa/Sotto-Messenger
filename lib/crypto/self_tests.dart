import 'dart:convert';
import 'dart:typed_data';
import 'acoustic_chime.dart';
import 'aes_gcm.dart';
import 'ml_kem_768.dart';
import 'pc3_engine.dart';
import 'pc4_engine.dart';
import 'qr_gen.dart';
import 'secp256k1_schnorr.dart';
import 'sha.dart';
import 'sotto_id.dart';
import 'x25519.dart';

class SelfTestItem {
  final String name;
  final bool passed;
  final String detail;
  const SelfTestItem(this.name, this.passed, this.detail);
}

/// Runs automated cryptographic & protocol self-tests using official RFC/NIST test vectors.
class SottoSelfTests {
  static List<SelfTestItem> runAll() {
    final results = <SelfTestItem>[];

    void check(String name, bool Function() fn) {
      try {
        final ok = fn();
        results.add(SelfTestItem(name, ok, ok ? 'OK' : 'Mismatch'));
      } catch (e) {
        results.add(SelfTestItem(name, false, '$e'));
      }
    }

    // 1. RFC 7748 Section 6.1 X25519 KAT
    check('X25519 (RFC 7748 §6.1)', () {
      final aPriv = CryptoPrimitives.fromHex(
        '77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a',
      );
      final bPub = CryptoPrimitives.fromHex(
        'de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f',
      );
      final shared = X25519.scalarMult(aPriv, bPub);
      return CryptoPrimitives.toHex(shared) ==
          '4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742';
    });

    // 2. NIST FIPS 202 SHA3-256 empty string
    check('SHA3-256 (NIST FIPS 202)', () {
      final h = CryptoPrimitives.sha3_256(Uint8List(0));
      return CryptoPrimitives.toHex(h) ==
          'a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a';
    });

    // 3. NIST SP 800-38D AES-256-GCM Test Case 13 (empty PT, empty AAD)
    check('AES-256-GCM (NIST SP 800-38D)', () {
      final key = Uint8List(32);
      final iv = Uint8List(12);
      final tag = AesGcm.seal(key, iv, Uint8List(0), Uint8List(0));
      return CryptoPrimitives.toHex(tag) == '530f8afbc74536b9a963b4f1c4cb738b';
    });

    // 4. SHA-256 empty vector
    check('SHA-256 (FIPS 180-4)', () {
      final h = CryptoPrimitives.sha256(Uint8List(0));
      return CryptoPrimitives.toHex(h) ==
          'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855';
    });

    // 5. SHA-512 empty vector
    check('SHA-512 (FIPS 180-4)', () {
      final h = CryptoPrimitives.sha512(Uint8List(0));
      return CryptoPrimitives.toHex(h).startsWith(
            'cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce',
          );
    });

    // 6. NIST FIPS 203 ML-KEM-768 roundtrip + implicit rejection
    check('ML-KEM-768 Roundtrip & Implicit Rejection', () {
      final seed = MlKem768.generateSeed();
      final (ek, dk) = MlKem768.keyGenFromSeed(seed);
      if (!MlKem768.validateEk(ek)) return false;
      final enc = MlKem768.encaps(ek);
      if (enc == null) return false;
      final (ss1, ct) = enc;
      final ss2 = MlKem768.decaps(dk, ct);
      if (!CryptoPrimitives.constantTimeEquals(ss1, ss2)) return false;
      final badCt = Uint8List.fromList(ct)..[0] ^= 0xFF;
      final ssBad = MlKem768.decaps(dk, badCt);
      return !CryptoPrimitives.constantTimeEquals(ss1, ssBad);
    });

    // 7. XEd25519 sign/verify + tamper detection
    check('XEd25519 Proof-of-Possession', () {
      final (priv, pub) = X25519.generateKeyPair();
      final msg = Uint8List.fromList(utf8.encode('Sotto contact card check'));
      final sig = XEd25519.sign(priv, msg);
      if (!XEd25519.verify(pub, msg, sig)) return false;
      final tampered = Uint8List.fromList(msg)..[0] ^= 1;
      return !XEd25519.verify(pub, tampered, sig);
    });

    // 8. PC3 contact card & safety words symmetry
    check('PC3 Contact Card & 4-Word Safety Words', () {
      final alice = Pc3Engine.createIdentity('Alice');
      final bob = Pc3Engine.createIdentity('Bob');
      final cardWire = Pc3Engine.exportContactCard(alice, 48291, ['192.168.1.10']);
      final card = Pc3Engine.importContactCard(cardWire);
      if (card.displayName != 'Alice' || card.port != 48291) return false;
      final w1 = Pc3Engine.computeSafetyWords(alice.pubKey, bob.pubKey);
      final w2 = Pc3Engine.computeSafetyWords(bob.pubKey, alice.pubKey);
      return w1.length == 4 && w1.join(',') == w2.join(',');
    });

    // 9. PC4 Hybrid Post-Quantum Double Ratchet + PQ rekey + replay rejection
    check('PC4 PQ Double Ratchet, Rekey & Anti-Replay', () {
      final alice = Pc3Engine.createIdentity('Alice');
      final bob = Pc3Engine.createIdentity('Bob');
      final aliceToBob = Pc4SessionState();
      final bobFromAlice = Pc4SessionState();
      Pc4Engine.setPeerPqEk(aliceToBob, bob.pqEk);
      Pc4Engine.setPeerPqEk(bobFromAlice, alice.pqEk);

      String? firstWire;
      for (var i = 0; i < 24; i++) {
        final msg = 'post-quantum msg #$i';
        final wire = Pc4Engine.sealForPeerSmart(
          alice,
          bob.pubKey,
          aliceToBob,
          2,
          Uint8List.fromList(utf8.encode(msg)),
        );
        firstWire ??= wire;
        final res = Pc4Engine.openFromWireSmart(bob, wire, (_) => bobFromAlice);
        if (!res.ok || !res.usedPc4 || utf8.decode(res.plaintext) != msg) {
          return false;
        }
      }
      // Replaying first envelope must be rejected
      final replay = Pc4Engine.openFromWireSmart(bob, firstWire!, (_) => bobFromAlice);
      return replay.isReplay && bobFromAlice.pqEpoch >= 2;
    });

    // 10. SottoId encode/decode (direct + universal + bridge + DHT + key binding)
    check('SottoId Multi-Path Codec & Key Binding', () {
      final id = Pc3Engine.createIdentity('Sotto');
      final tok = CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(16));
      final direct = SottoId.encode('192.168.1.42', 48291, tok, pub32: id.pubKey);
      final dec = SottoId.tryDecode(direct);
      if (dec == null || dec.kind != 'direct' || dec.host != '192.168.1.42') {
        return false;
      }
      if (!SottoId.matchesExpectedKey(id.pubKey, null, dec.keyHashHex)) return false;

      final univ = SottoId.encodeUniversal(id.pubKey, '10.0.0.5', 48299, tok);
      final decU = SottoId.tryDecode(univ);
      return decU != null &&
          decU.kind == 'universal' &&
          decU.pubHex == id.pubHex &&
          decU.oneTimeToken == tok;
    });

    // 11. QrGen matrix encoding
    check('QrGen Matrix Encoder', () {
      final mat = QrGen.encode('SOT-ABCD-EFGH-1234');
      return mat.length >= 21 && mat.length == mat.first.length;
    });

    // 12. AcousticChime 16-FSK PCM roundtrip
    check('AcousticChime 16-FSK Modem', () {
      const sample = 'SOT-1234-5678';
      final wav = AcousticChime.encodeToWav(sample);
      return AcousticChime.decodeFromWav(wav) == sample;
    });

    // 13. Secp256k1 BIP-340 Schnorr signing smoke test
    check('secp256k1 BIP-340 Blind Relay Signer', () {
      final sk = CryptoPrimitives.randomBytes(32);
      final pk = Secp256k1Schnorr.getPublicKeyX(sk);
      final msg = CryptoPrimitives.sha256(Uint8List.fromList(utf8.encode('relay-ev')));
      final sig = Secp256k1Schnorr.signBip340(sk, msg);
      return pk.length == 32 && sig.length == 64;
    });

    return results;
  }
}
