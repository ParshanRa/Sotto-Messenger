import 'dart:convert';
import 'dart:typed_data';
import 'aes_gcm.dart';
import 'ml_kem_768.dart';
import 'pc3_engine.dart';
import 'sha.dart';
import 'wire_codec.dart';
import 'x25519.dart';

class Pc4DhEntry {
  final String tag;
  final String privHex;
  final String pubHex;
  final String baseRkHex;
  final String pqSsHex;

  const Pc4DhEntry({
    required this.tag,
    required this.privHex,
    required this.pubHex,
    required this.baseRkHex,
    required this.pqSsHex,
  });

  Map<String, dynamic> toJson() => {
        't': tag,
        'pr': privHex,
        'pu': pubHex,
        'rk': baseRkHex,
        'pq': pqSsHex,
      };

  factory Pc4DhEntry.fromJson(Map<String, dynamic> j) => Pc4DhEntry(
        tag: (j['t'] as String?) ?? '',
        privHex: (j['pr'] as String?) ?? '',
        pubHex: (j['pu'] as String?) ?? '',
        baseRkHex: (j['rk'] as String?) ?? '',
        pqSsHex: (j['pq'] as String?) ?? '',
      );
}

class Pc4RecvChain {
  final String peerDhHex;
  String ckHex;
  int nextN;
  String rkHex;
  String pqSsHex;
  Map<String, String> skipped;

  Pc4RecvChain({
    required this.peerDhHex,
    this.ckHex = '',
    this.nextN = 0,
    this.rkHex = '',
    this.pqSsHex = '',
    Map<String, String>? skipped,
  }) : skipped = skipped ?? {};

  Map<String, dynamic> toJson() => {
        'dh': peerDhHex,
        'ck': ckHex,
        'n': nextN,
        'rk': rkHex,
        'pq': pqSsHex,
        'sk': skipped,
      };

  factory Pc4RecvChain.fromJson(Map<String, dynamic> j) => Pc4RecvChain(
        peerDhHex: (j['dh'] as String?) ?? '',
        ckHex: (j['ck'] as String?) ?? '',
        nextN: (j['n'] as num?)?.toInt() ?? 0,
        rkHex: (j['rk'] as String?) ?? '',
        pqSsHex: (j['pq'] as String?) ?? '',
        skipped: (j['sk'] as Map<String, dynamic>?)
                ?.map((k, v) => MapEntry(k, '$v')) ??
            {},
      );
}

class Pc4SessionState {
  String peerPqEkHex;
  String pqSecretHex;
  int pqEpoch;
  String callPqSecretHex;
  int callPqEpoch;
  int msgsSincePq;
  String sendDhPubHex;
  String sendRefTagHex;
  String sendCkHex;
  int sendN;
  String activePeerDhHex;
  String activeRkHex;
  bool needDhRatchetOnSend;
  bool peerConfirmedPc4;
  List<Pc4DhEntry> myDhRing;
  List<Pc4RecvChain> recvChains;
  List<String> seenNonces;

  Pc4SessionState({
    this.peerPqEkHex = '',
    this.pqSecretHex = '',
    this.pqEpoch = 0,
    this.callPqSecretHex = '',
    this.callPqEpoch = 0,
    this.msgsSincePq = 0,
    this.sendDhPubHex = '',
    this.sendRefTagHex = '0000000000000000',
    this.sendCkHex = '',
    this.sendN = 0,
    this.activePeerDhHex = '',
    this.activeRkHex = '',
    this.needDhRatchetOnSend = false,
    this.peerConfirmedPc4 = false,
    List<Pc4DhEntry>? myDhRing,
    List<Pc4RecvChain>? recvChains,
    List<String>? seenNonces,
  })  : myDhRing = myDhRing ?? [],
        recvChains = recvChains ?? [],
        seenNonces = seenNonces ?? [];

  bool get hasPeerPqEk => peerPqEkHex.length == MlKem768.ekSize * 2;
  bool get isPostQuantumActive => pqSecretHex.length == 64;

  Map<String, dynamic> toJson() => {
        'peerPqEk': peerPqEkHex,
        'pqSec': pqSecretHex,
        'pqEp': pqEpoch,
        'cPqSec': callPqSecretHex,
        'cPqEp': callPqEpoch,
        'msPq': msgsSincePq,
        'sDh': sendDhPubHex,
        'sRef': sendRefTagHex,
        'sCk': sendCkHex,
        'sN': sendN,
        'aPeerDh': activePeerDhHex,
        'aRk': activeRkHex,
        'needDh': needDhRatchetOnSend,
        'pConfPc4': peerConfirmedPc4,
        'myDh': myDhRing.map((e) => e.toJson()).toList(),
        'rc': recvChains.map((c) => c.toJson()).toList(),
        'sn': seenNonces,
      };

  factory Pc4SessionState.fromJson(Map<String, dynamic>? o) {
    if (o == null) return Pc4SessionState();
    return Pc4SessionState(
      peerPqEkHex: (o['peerPqEk'] as String?) ?? '',
      pqSecretHex: (o['pqSec'] as String?) ?? '',
      pqEpoch: (o['pqEp'] as num?)?.toInt() ?? 0,
      callPqSecretHex: (o['cPqSec'] as String?) ?? '',
      callPqEpoch: (o['cPqEp'] as num?)?.toInt() ?? 0,
      msgsSincePq: (o['msPq'] as num?)?.toInt() ?? 0,
      sendDhPubHex: (o['sDh'] as String?) ?? '',
      sendRefTagHex: (o['sRef'] as String?) ?? '0000000000000000',
      sendCkHex: (o['sCk'] as String?) ?? '',
      sendN: (o['sN'] as num?)?.toInt() ?? 0,
      activePeerDhHex: (o['aPeerDh'] as String?) ?? '',
      activeRkHex: (o['aRk'] as String?) ?? '',
      needDhRatchetOnSend: (o['needDh'] as bool?) ?? false,
      peerConfirmedPc4: (o['pConfPc4'] as bool?) ?? false,
      myDhRing: (o['myDh'] as List<dynamic>?)
              ?.whereType<Map<String, dynamic>>()
              .map(Pc4DhEntry.fromJson)
              .toList() ??
          [],
      recvChains: (o['rc'] as List<dynamic>?)
              ?.whereType<Map<String, dynamic>>()
              .map(Pc4RecvChain.fromJson)
              .toList() ??
          [],
      seenNonces: (o['sn'] as List<dynamic>?)?.map((e) => '$e').toList() ?? [],
    );
  }
}

class Pc4OpenResult {
  final bool ok;
  final bool usedPc4;
  final bool isReplay;
  final bool needPqSync;
  final Uint8List senderPub;
  final int kind;
  final Uint8List plaintext;

  Pc4OpenResult({
    this.ok = false,
    this.usedPc4 = false,
    this.isReplay = false,
    this.needPqSync = false,
    Uint8List? senderPub,
    this.kind = 0,
    Uint8List? plaintext,
  })  : senderPub = senderPub ?? Uint8List(0),
        plaintext = plaintext ?? Uint8List(0);
}

class CallReplayGuard {
  bool _init = false;
  int _maxSeq = 0;
  int _mask = 0;

  void reset() {
    _init = false;
    _maxSeq = 0;
    _mask = 0;
  }

  bool accept(int seqInt) {
    final seq = seqInt & 0xFFFFFFFF;
    if (!_init) {
      _init = true;
      _maxSeq = seq;
      _mask = 1;
      return true;
    }
    if (seq > _maxSeq) {
      final diff = seq - _maxSeq;
      _mask = diff >= 64 ? 1 : ((_mask << diff) | 1);
      _maxSeq = seq;
      return true;
    }
    final delta = _maxSeq - seq;
    if (delta >= 64) return false;
    final bit = 1 << delta;
    if ((_mask & bit) != 0) return false;
    _mask |= bit;
    return true;
  }
}

/// Sotto PC4 Post-Quantum Hybrid Protocol Engine:
/// - NIST FIPS 203 ML-KEM-768 + X25519 Hybrid Key Agreement
/// - Double Ratchet + Periodic ML-KEM-768 Re-Encapsulation (every 20 msgs)
/// - Sliding-Window Replay Guard
/// - 100% byte-for-byte compatible with Android Pc4Engine.kt & Windows Pc4Engine.cs.
class Pc4Engine {
  static const int magicPc4 = 0xC4;
  static const int flagHasPqCt = 0x01;
  static const int flagHasRatchet = 0x02;
  static const int pqRekeyInterval = 20;
  static const int _maxSkip = 64;
  static const int _maxRing = 6;
  static const int _maxSeenNonces = 256;
  static const int _headerBaseLen = 95;

  static final Uint8List _adPc4Env = Uint8List.fromList(utf8.encode('PC4-OBS-ENV'));
  static final Uint8List _tagEpoch = Uint8List.fromList(utf8.encode('PC4-EPOCH-V1'));
  static final Uint8List _infoEpochRk = Uint8List.fromList(utf8.encode('PC4-EPOCH-RK'));
  static final Uint8List _infoRkStep = Uint8List.fromList(utf8.encode('PC4-RK-V1'));
  static final Uint8List _tagCall = Uint8List.fromList(utf8.encode('PC4-CALL-V1'));
  static final Uint8List _infoCall = Uint8List.fromList(utf8.encode('PC4 call'));
  static final Uint8List _oneByte = Uint8List.fromList([0x01]);
  static final Uint8List _twoByte = Uint8List.fromList([0x02]);

  static (Uint8List rk, Uint8List ck) _kdfRoot(
    Uint8List rk32,
    Uint8List dhOut32,
    Uint8List? pqSs32,
  ) {
    final ikm = (pqSs32 != null && pqSs32.length == 32)
        ? CryptoPrimitives.concat([dhOut32, pqSs32])
        : dhOut32;
    final out64 = CryptoPrimitives.hkdfSha256(ikm, rk32, _infoRkStep, 64);
    return (
      Uint8List.fromList(Uint8List.sublistView(out64, 0, 32)),
      Uint8List.fromList(Uint8List.sublistView(out64, 32, 64)),
    );
  }

  static (Uint8List nextCk, Uint8List msgKey) _kdfChain(Uint8List ck32) {
    final msgKey = CryptoPrimitives.hmacSha256(ck32, _oneByte);
    final nextCk = CryptoPrimitives.hmacSha256(ck32, _twoByte);
    return (nextCk, msgKey);
  }

  static Uint8List _deriveEpochSeed(
    Uint8List myPub,
    Uint8List peerPub,
    Uint8List dhStatic,
    Uint8List dhEph,
    Uint8List pqSs,
    int pqEpoch,
  ) {
    final first = CryptoPrimitives.compareBytes(myPub, peerPub) <= 0 ? myPub : peerPub;
    final second = identical(first, myPub) ? peerPub : myPub;
    final salt = CryptoPrimitives.sha3_256Parts([
      _tagEpoch,
      first,
      second,
      CryptoPrimitives.uint32Be(pqEpoch),
    ]);
    return CryptoPrimitives.hkdfSha256(
      CryptoPrimitives.concat([dhStatic, dhEph, pqSs]),
      salt,
      _infoEpochRk,
      32,
    );
  }

  static bool setPeerPqEk(Pc4SessionState? state, Uint8List? peerPqEk) {
    if (state == null || peerPqEk == null || !MlKem768.validateEk(peerPqEk)) {
      return false;
    }
    final hex = Pc3Engine.toHex(peerPqEk);
    if (state.peerPqEkHex.toLowerCase() == hex.toLowerCase()) return false;
    state.peerPqEkHex = hex;
    state.sendDhPubHex = '';
    state.sendCkHex = '';
    return true;
  }

  static String pqKeyFingerprint(Uint8List? pqEk) {
    if (pqEk == null || pqEk.length != MlKem768.ekSize) return '';
    return Pc3Engine.toHex(CryptoPrimitives.sha3_256(pqEk))
        .substring(0, 12)
        .toUpperCase();
  }

  static String sealForPeerSmart(
    Identity me,
    Uint8List peerPub,
    Pc4SessionState? state,
    int kind,
    Uint8List plaintext, {
    bool forcePqRekey = false,
    bool forceCompact = false,
  }) {
    if (state == null || !state.hasPeerPqEk) {
      return Pc3Engine.sealForPeer(me, peerPub, kind, plaintext, forceCompact: forceCompact);
    }

    me.ensurePqKeys();
    final needPqEpoch = forcePqRekey ||
        state.sendDhPubHex.isEmpty ||
        state.sendCkHex.isEmpty ||
        !state.isPostQuantumActive ||
        state.msgsSincePq >= pqRekeyInterval;

    var flags = flagHasRatchet;
    Uint8List? pqCt;
    Uint8List dhPub;
    Uint8List refTag8;
    int epoch;
    int msgNum;
    Uint8List msgKey;

    if (needPqEpoch) {
      final peerEk = Pc3Engine.fromHex(state.peerPqEkHex);
      final enc = MlKem768.encaps(peerEk);
      if (enc == null) {
        return Pc3Engine.sealForPeer(me, peerPub, kind, plaintext);
      }
      final (pqSs, ctBytes) = enc;
      pqCt = ctBytes;
      flags |= flagHasPqCt;
      state.pqEpoch = (state.pqEpoch + 1) & 0xFFFFFFFF;
      epoch = state.pqEpoch;
      state.pqSecretHex = Pc3Engine.toHex(pqSs);
      _updateCallPqSecret(state, epoch, pqSs, me.pubKey, peerPub);
      state.msgsSincePq = 0;

      final (newDhPriv, newDhPub) = X25519.generateKeyPair();
      final dhStatic = X25519.sharedSecret(me.privKey, peerPub);
      final dhEph = X25519.sharedSecret(newDhPriv, peerPub);
      final epochSeed = _deriveEpochSeed(me.pubKey, peerPub, dhStatic, dhEph, pqSs, epoch);
      final (newRk, sendCk) = _kdfRoot(epochSeed, dhEph, pqSs);

      _addMyDhEntry(state, newDhPriv, newDhPub, newRk, pqSs);
      state.sendDhPubHex = Pc3Engine.toHex(newDhPub);
      state.sendRefTagHex = '0000000000000000';
      state.needDhRatchetOnSend = false;

      final (nextCk, mk) = _kdfChain(sendCk);
      state.sendCkHex = Pc3Engine.toHex(nextCk);
      msgNum = 0;
      state.sendN = 1;
      state.msgsSincePq = 1;
      msgKey = mk;
      dhPub = newDhPub;
      refTag8 = Uint8List(8);
    } else if (state.needDhRatchetOnSend &&
        state.activePeerDhHex.length == 64 &&
        state.activeRkHex.length == 64) {
      final peerDh = Pc3Engine.fromHex(state.activePeerDhHex);
      final baseRk = Pc3Engine.fromHex(state.activeRkHex);
      final pqSs = Pc3Engine.fromHex(state.pqSecretHex);
      final (newDhPriv, newDhPub) = X25519.generateKeyPair();
      final dhOut = X25519.sharedSecret(newDhPriv, peerDh);
      final (newRk, sendCk) = _kdfRoot(baseRk, dhOut, pqSs);

      _addMyDhEntry(state, newDhPriv, newDhPub, newRk, pqSs);
      state.sendDhPubHex = Pc3Engine.toHex(newDhPub);
      refTag8 = Uint8List.fromList(Uint8List.sublistView(peerDh, 0, 8));
      state.sendRefTagHex = Pc3Engine.toHex(refTag8);
      state.needDhRatchetOnSend = false;

      final (nextCk, mk) = _kdfChain(sendCk);
      state.sendCkHex = Pc3Engine.toHex(nextCk);
      msgNum = 0;
      state.sendN = 1;
      state.msgsSincePq++;
      msgKey = mk;
      dhPub = newDhPub;
      epoch = state.pqEpoch;
    } else {
      final (nextCk, mk) = _kdfChain(Pc3Engine.fromHex(state.sendCkHex));
      state.sendCkHex = Pc3Engine.toHex(nextCk);
      msgNum = state.sendN;
      state.sendN = msgNum + 1;
      state.msgsSincePq++;
      msgKey = mk;
      dhPub = Pc3Engine.fromHex(state.sendDhPubHex);
      final rt = Pc3Engine.fromHex(state.sendRefTagHex);
      refTag8 = rt.length == 8 ? rt : Uint8List(8);
      epoch = state.pqEpoch;
    }

    final nonce = CryptoPrimitives.randomBytes(12);
    final hdrLen = _headerBaseLen + (pqCt != null ? MlKem768.ctSize : 0);
    final header = Uint8List(hdrLen);
    var p = 0;
    header[p++] = magicPc4;
    header[p++] = flags;
    header[p++] = kind & 0xFF;
    header.setRange(p, p + 32, me.pubKey);
    p += 32;
    header.setRange(p, p + 32, dhPub);
    p += 32;
    header.setRange(p, p + 8, refTag8);
    p += 8;
    header.setRange(p, p + 4, CryptoPrimitives.uint32Be(epoch));
    p += 4;
    header.setRange(p, p + 4, CryptoPrimitives.uint32Be(msgNum));
    p += 4;
    header.setRange(p, p + 12, nonce);
    p += 12;
    if (pqCt != null) {
      header.setRange(p, p + MlKem768.ctSize, pqCt);
    }

    final aad = CryptoPrimitives.concat([_adPc4Env, header]);
    final ct = AesGcm.seal(msgKey, nonce, plaintext, aad);
    final env = CryptoPrimitives.concat([header, ct]);
    return WireCodec.dress(env, forceCompact: forceCompact || kind == 3 || env.length > 4500);
  }

  static Pc4OpenResult openFromWireSmart(
    Identity me,
    String wireText,
    Pc4SessionState? Function(String senderHex) getStateForSender,
  ) {
    try {
      final env = WireCodec.undress(wireText);
      if (env.length < 4) return Pc4OpenResult();

      if (env[0] == Pc3Engine.magic) {
        final opened = Pc3Engine.openFromRawBytes(me, env);
        if (opened == null) return Pc4OpenResult();
        return Pc4OpenResult(
          ok: true,
          usedPc4: false,
          senderPub: opened.senderPub,
          kind: opened.kind,
          plaintext: opened.plaintext,
        );
      }

      if (env[0] != magicPc4 || env.length < _headerBaseLen + 16) {
        return Pc4OpenResult();
      }
      me.ensurePqKeys();

      final flags = env[1] & 0xFF;
      final kind = env[2];
      final hasPqCt = (flags & flagHasPqCt) != 0;
      final hdrLen = _headerBaseLen + (hasPqCt ? MlKem768.ctSize : 0);
      if (env.length < hdrLen + 16) return Pc4OpenResult();

      final senderPub = Uint8List.fromList(Uint8List.sublistView(env, 3, 35));
      final dhPub = Uint8List.fromList(Uint8List.sublistView(env, 35, 67));
      final refTag8 = Uint8List.sublistView(env, 67, 75);
      final pqEpoch = CryptoPrimitives.readUint32Be(env, 75);
      final msgNum = CryptoPrimitives.readUint32Be(env, 79);
      final nonce = Uint8List.fromList(Uint8List.sublistView(env, 83, 95));
      final pqCt = hasPqCt
          ? Uint8List.fromList(Uint8List.sublistView(env, _headerBaseLen, hdrLen))
          : null;
      final header = Uint8List.sublistView(env, 0, hdrLen);
      final ct = Uint8List.sublistView(env, hdrLen);

      final sid = Pc3Engine.toHex(senderPub);
      final state = getStateForSender(sid) ?? Pc4SessionState();
      final dhPubHex = Pc3Engine.toHex(dhPub);
      final refTagHex = Pc3Engine.toHex(Uint8List.fromList(refTag8));
      final nonceHex = Pc3Engine.toHex(nonce);

      if (state.seenNonces.contains(nonceHex)) {
        return Pc4OpenResult(isReplay: true, senderPub: senderPub);
      }

      Pc4RecvChain? existingChain;
      for (var i = state.recvChains.length - 1; i >= 0; i--) {
        if (state.recvChains[i].peerDhHex.toLowerCase() == dhPubHex.toLowerCase()) {
          existingChain = state.recvChains[i];
          break;
        }
      }

      Uint8List candCk;
      int candNextN;
      Uint8List candRk;
      Uint8List candPqSs;
      Map<String, String> candSkipped;
      var usedSkipped = false;
      Uint8List? msgKey;

      if (existingChain != null) {
        candCk = Pc3Engine.fromHex(existingChain.ckHex);
        candNextN = existingChain.nextN;
        candRk = Pc3Engine.fromHex(existingChain.rkHex);
        candPqSs = Pc3Engine.fromHex(existingChain.pqSsHex);
        candSkipped = Map<String, String>.from(existingChain.skipped);
        final skHex = candSkipped.remove('$msgNum');
        if (skHex != null) {
          msgKey = Pc3Engine.fromHex(skHex);
          usedSkipped = true;
        }
      } else if (hasPqCt && pqCt != null) {
        candPqSs = MlKem768.decaps(me.pqDk, pqCt);
        final dhStatic = X25519.sharedSecret(me.privKey, senderPub);
        final dhEph = X25519.sharedSecret(me.privKey, dhPub);
        final epochSeed =
            _deriveEpochSeed(me.pubKey, senderPub, dhStatic, dhEph, candPqSs, pqEpoch);
        final (rk, ck) = _kdfRoot(epochSeed, dhEph, candPqSs);
        candRk = rk;
        candCk = ck;
        candNextN = 0;
        candSkipped = {};
      } else {
        Pc4DhEntry? myDh;
        for (var i = state.myDhRing.length - 1; i >= 0; i--) {
          if (state.myDhRing[i].tag.toLowerCase() == refTagHex.toLowerCase()) {
            myDh = state.myDhRing[i];
            break;
          }
        }
        if (myDh == null) {
          return Pc4OpenResult(needPqSync: true, senderPub: senderPub);
        }
        final dhOut = X25519.sharedSecret(Pc3Engine.fromHex(myDh.privHex), dhPub);
        candPqSs = Pc3Engine.fromHex(myDh.pqSsHex);
        final (rk, ck) = _kdfRoot(Pc3Engine.fromHex(myDh.baseRkHex), dhOut, candPqSs);
        candRk = rk;
        candCk = ck;
        candNextN = 0;
        candSkipped = {};
      }

      if (!usedSkipped) {
        if (msgNum < candNextN || msgNum - candNextN > _maxSkip) {
          return Pc4OpenResult(needPqSync: true, senderPub: senderPub);
        }
        while (candNextN < msgNum) {
          final (nxt, skipMk) = _kdfChain(candCk);
          candCk = nxt;
          candSkipped['$candNextN'] = Pc3Engine.toHex(skipMk);
          candNextN++;
        }
        final (finalNextCk, mk) = _kdfChain(candCk);
        candCk = finalNextCk;
        candNextN = msgNum + 1;
        msgKey = mk;
      }

      final pt = AesGcm.open(
        msgKey!,
        nonce,
        ct,
        CryptoPrimitives.concat([_adPc4Env, header]),
      );
      if (pt == null) return Pc4OpenResult();

      if (existingChain == null) {
        existingChain = Pc4RecvChain(peerDhHex: dhPubHex);
        state.recvChains.add(existingChain);
        while (state.recvChains.length > _maxRing) {
          state.recvChains.removeAt(0);
        }
      }
      existingChain.ckHex = Pc3Engine.toHex(candCk);
      existingChain.nextN = candNextN;
      existingChain.rkHex = Pc3Engine.toHex(candRk);
      existingChain.pqSsHex = Pc3Engine.toHex(candPqSs);
      existingChain.skipped = candSkipped;

      if (candPqSs.length == 32) {
        state.pqSecretHex = Pc3Engine.toHex(candPqSs);
        if (pqEpoch > state.pqEpoch) state.pqEpoch = pqEpoch;
        _updateCallPqSecret(state, pqEpoch, candPqSs, senderPub, me.pubKey);
      }
      state.activePeerDhHex = dhPubHex;
      state.activeRkHex = Pc3Engine.toHex(candRk);
      state.needDhRatchetOnSend = true;
      state.peerConfirmedPc4 = true;

      state.seenNonces.add(nonceHex);
      while (state.seenNonces.length > _maxSeenNonces) {
        state.seenNonces.removeAt(0);
      }

      return Pc4OpenResult(
        ok: true,
        usedPc4: true,
        senderPub: senderPub,
        kind: kind,
        plaintext: pt,
      );
    } catch (_) {
      return Pc4OpenResult();
    }
  }

  static void _updateCallPqSecret(
    Pc4SessionState state,
    int epoch,
    Uint8List pqSs,
    Uint8List encapsPub,
    Uint8List otherPub,
  ) {
    if (pqSs.length != 32) return;
    if (state.callPqSecretHex.isEmpty ||
        epoch > state.callPqEpoch ||
        (epoch == state.callPqEpoch &&
            CryptoPrimitives.compareBytes(encapsPub, otherPub) < 0)) {
      state.callPqSecretHex = Pc3Engine.toHex(pqSs);
      state.callPqEpoch = epoch;
    }
  }

  static Uint8List deriveCallKeySmart(
    Identity me,
    Uint8List peerPub,
    Pc4SessionState? state,
    String callId,
  ) {
    if (state == null || !state.isPostQuantumActive) {
      return Pc3Engine.deriveCallKey(me, peerPub, callId);
    }
    final secHex =
        state.callPqSecretHex.length == 64 ? state.callPqSecretHex : state.pqSecretHex;
    final dhStatic = X25519.sharedSecret(me.privKey, peerPub);
    final pqSs = Pc3Engine.fromHex(secHex);
    final salt = CryptoPrimitives.sha3_256Parts([
      _tagCall,
      Uint8List.fromList(utf8.encode(callId)),
    ]);
    return CryptoPrimitives.hkdfSha256(
      CryptoPrimitives.concat([dhStatic, pqSs]),
      salt,
      _infoCall,
      32,
    );
  }

  static void _addMyDhEntry(
    Pc4SessionState state,
    Uint8List priv,
    Uint8List pub,
    Uint8List rk,
    Uint8List pqSs,
  ) {
    state.myDhRing.add(
      Pc4DhEntry(
        tag: Pc3Engine.toHex(Uint8List.fromList(Uint8List.sublistView(pub, 0, 8))),
        privHex: Pc3Engine.toHex(priv),
        pubHex: Pc3Engine.toHex(pub),
        baseRkHex: Pc3Engine.toHex(rk),
        pqSsHex: Pc3Engine.toHex(pqSs),
      ),
    );
    while (state.myDhRing.length > _maxRing) {
      state.myDhRing.removeAt(0);
    }
  }
}
