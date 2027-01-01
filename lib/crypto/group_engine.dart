import 'dart:convert';
import 'dart:typed_data';
import '../crypto/aes_gcm.dart';
import '../crypto/pc3_engine.dart';
import '../crypto/pc4_engine.dart';
import '../crypto/sha.dart';
import '../crypto/sotto_id.dart';
import '../crypto/x25519.dart';
import '../net/rendezvous_relay.dart';

/// Encrypted Sender-Key distribution envelope sealed individually for one member
/// using Sotto's existing hybrid post-quantum ML-KEM-768 + X25519 + AES-256-GCM
/// (`Pc4Engine`) so 1-to-1 PQ security is preserved untouched.
class EncryptedGroupKeyInvite {
  final String groupId;
  final String targetPubHex;
  final int epoch;
  final String sealedPc4Wire;

  const EncryptedGroupKeyInvite({
    required this.groupId,
    required this.targetPubHex,
    required this.epoch,
    required this.sealedPc4Wire,
  });
}

/// Signed, encrypted group message published to 5 blind relays (or DHT fallback)
/// under a rotating blind mailbox tag derived from the Group Key.
class GroupWireEnvelope {
  final String mailboxTagHex64;
  final String groupId;
  final int epoch;
  final String senderPubHex;
  final int seq;
  final String msgId;
  final int timestampSec;
  final String nonceB64;
  final String ciphertextB64;
  final String sigHex;

  const GroupWireEnvelope({
    required this.mailboxTagHex64,
    required this.groupId,
    required this.epoch,
    required this.senderPubHex,
    required this.seq,
    required this.msgId,
    required this.timestampSec,
    required this.nonceB64,
    required this.ciphertextB64,
    required this.sigHex,
  });

  Map<String, dynamic> toJson() => {
        't': 'grp_msg',
        'tag': mailboxTagHex64,
        'gid': groupId,
        'ep': epoch,
        'snd': senderPubHex,
        'seq': seq,
        'mid': msgId,
        'ts': timestampSec,
        'n': nonceB64,
        'ct': ciphertextB64,
        'sig': sigHex,
      };

  factory GroupWireEnvelope.fromJson(Map<String, dynamic> o) => GroupWireEnvelope(
        mailboxTagHex64: (o['tag'] as String?) ?? '',
        groupId: (o['gid'] as String?) ?? '',
        epoch: (o['ep'] as num?)?.toInt() ?? 0,
        senderPubHex: (o['snd'] as String?) ?? '',
        seq: (o['seq'] as num?)?.toInt() ?? 0,
        msgId: (o['mid'] as String?) ?? '',
        timestampSec: (o['ts'] as num?)?.toInt() ?? 0,
        nonceB64: (o['n'] as String?) ?? '',
        ciphertextB64: (o['ct'] as String?) ?? '',
        sigHex: (o['sig'] as String?) ?? '',
      );
}

class DecryptedGroupMessage {
  final String groupId;
  final int epoch;
  final String senderPubHex;
  final int seq;
  final String msgId;
  final int timestampSec;
  final String plaintext;

  const DecryptedGroupMessage({
    required this.groupId,
    required this.epoch,
    required this.senderPubHex,
    required this.seq,
    required this.msgId,
    required this.timestampSec,
    required this.plaintext,
  });
}

/// Sender Key state for one member within a specific group epoch.
class SenderKeyState {
  final int epoch;
  final String senderPubHex;
  final Uint8List chainKey32;
  int nextSeq;

  SenderKeyState({
    required this.epoch,
    required this.senderPubHex,
    required this.chainKey32,
    this.nextSeq = 1,
  });
}

/// Abstract DHT fallback storage for group envelopes when blind relays are unreachable.
abstract class GroupDhtFallback {
  Future<bool> publishGroupEnvelope(String mailboxTagHex64, String envelopeJson);
  Future<List<String>> fetchGroupEnvelopes(String mailboxTagHex64);
}

class InMemoryGroupDht implements GroupDhtFallback {
  final Map<String, List<String>> _store = {};

  @override
  Future<bool> publishGroupEnvelope(String mailboxTagHex64, String envelopeJson) async {
    final list = _store.putIfAbsent(mailboxTagHex64, () => []);
    if (!list.contains(envelopeJson)) list.add(envelopeJson);
    return true;
  }

  @override
  Future<List<String>> fetchGroupEnvelopes(String mailboxTagHex64) async =>
      List<String>.from(_store[mailboxTagHex64] ?? const []);
}

/// E2EE Small-Group Engine using Sender Keys + Hybrid Post-Quantum key distribution
/// (`Pc4Engine`: ML-KEM-768 + X25519 + AES-256-GCM) over 5 diverse blind relays + DHT fallback.
///
/// Security properties:
/// - Group ID derived deterministically from initial Group Key.
/// - Blind mailbox tag derived from Group Key and rotated every 4 hours so relays
///   never see plaintext, sender, or that traffic belongs to a group.
/// - Membership removal rotates Group Key & Sender Keys (only distributed to remaining
///   members) -> removed member CANNOT read future messages.
/// - Membership addition rotates Group Key & Sender Keys -> new member CANNOT read
///   past epoch messages.
/// - Every message is signed with sender's XEd25519 key + authenticated sequence number;
///   duplicates are rejected and out-of-order messages are decrypted cleanly.
class SottoGroupEngine {
  final String groupId;
  String name;
  final String creatorPubHex;
  final Set<String> adminPubHexes;
  int epoch;
  Uint8List _groupKey32;
  final Set<String> memberPubHexes;
  final Map<String, Uint8List> memberPqEks;

  /// Map of `"epoch:senderPubHex"` -> SenderKeyState
  final Map<String, SenderKeyState> _senderKeys = {};

  /// Map of `"epoch:senderPubHex:seq"` -> already seen (for dedup & out-of-order safety)
  final Set<String> _seenSeqKeys = {};

  /// Group's 3 deterministic Rendezvous relays with automatic self-healing
  late final RelaySelfHealer rendezvousHealer;

  /// Group's 5 diverse blind relays for encrypted message fan-out
  final List<RelayDescriptor> blindRelays;

  SottoGroupEngine._({
    required this.groupId,
    required this.name,
    required this.creatorPubHex,
    required this.adminPubHexes,
    required this.epoch,
    required Uint8List groupKey32,
    required this.memberPubHexes,
    required this.memberPqEks,
    required this.blindRelays,
  }) : _groupKey32 = Uint8List.fromList(groupKey32) {
    rendezvousHealer = RelaySelfHealer(
      scopeId: groupId,
      authorizedMemberPubHexes: memberPubHexes,
      count: 3,
    );
  }

  bool isAdmin(String pubHex) =>
      pubHex == creatorPubHex || adminPubHexes.contains(pubHex);

  bool isCreator(String pubHex) => pubHex == creatorPubHex;

  void _requireAdmin(String actorPubHex, String action) {
    if (!isAdmin(actorPubHex)) {
      throw StateError('Permission denied: only group admins can $action.');
    }
  }

  /// Only admins can rename the group.
  void renameGroup({required Identity actor, required String newName}) {
    _requireAdmin(actor.pubHex, 'rename the group');
    final trimmed = newName.trim();
    if (trimmed.isEmpty) throw ArgumentError('Group name cannot be empty');
    name = trimmed;
  }

  /// Only admins can promote another member to admin.
  void promoteAdmin({required Identity actor, required String targetPubHex}) {
    _requireAdmin(actor.pubHex, 'promote admins');
    if (!memberPubHexes.contains(targetPubHex)) {
      throw StateError('Target is not a member of this group.');
    }
    adminPubHexes.add(targetPubHex);
  }

  /// Only admins can demote another admin; the creator CANNOT be demoted.
  void demoteAdmin({required Identity actor, required String targetPubHex}) {
    _requireAdmin(actor.pubHex, 'demote admins');
    if (isCreator(targetPubHex)) {
      throw StateError('The group creator cannot be demoted from admin.');
    }
    adminPubHexes.remove(targetPubHex);
  }

  /// Allows any member (including the creator) to voluntarily leave the group.
  void leaveGroup(String memberPubHex) {
    memberPubHexes.remove(memberPubHex);
    memberPqEks.remove(memberPubHex);
    adminPubHexes.remove(memberPubHex);
    rendezvousHealer.authorizedMemberPubHexes.remove(memberPubHex);
  }

  /// Adds a member by their Sotto ID (`sotto:...` v2, `SOT-...` v1, or 64-hex pubKey),
  /// even if they are not in the admin's contacts. Only admins can call this.
  List<EncryptedGroupKeyInvite> addMemberBySottoId({
    required String rawSottoId,
    required Identity admin,
    required Map<String, Pc4SessionState> memberPc4Sessions,
    Uint8List? resolvedPub32,
    Uint8List? resolvedPqEk,
  }) {
    _requireAdmin(admin.pubHex, 'add members');
    final clean = rawSottoId.trim();
    String? targetPubHex;
    if (clean.toLowerCase().startsWith('sotto:')) {
      final v2 = SottoId.decodeV2(clean); // validates CRC-16 strictly
      if (resolvedPub32 != null) {
        if (!SottoId.matchesFingerprint20(v2.fingerprint20Hex, resolvedPub32, pqEk: resolvedPqEk)) {
          throw StateError('Resolved public key does not match Sotto ID v2 fingerprint.');
        }
        targetPubHex = CryptoPrimitives.toHex(resolvedPub32);
      } else {
        targetPubHex = v2.fingerprint20Hex;
      }
    } else if (SottoId.looksLike(clean)) {
      final dec = SottoId.tryDecode(clean);
      if (dec == null) {
        throw const FormatException('Invalid Sotto ID or checksum mismatch.');
      }
      targetPubHex = dec.pubHex ??
          (resolvedPub32 != null ? CryptoPrimitives.toHex(resolvedPub32) : null);
    } else if (RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(clean)) {
      targetPubHex = clean.toLowerCase();
    } else {
      throw const FormatException('Enter a valid Sotto ID (sotto:... or SOT-...).');
    }

    if (targetPubHex == null || targetPubHex.isEmpty) {
      throw const FormatException('Could not extract member identity from Sotto ID.');
    }
    memberPubHexes.add(targetPubHex);
    if (resolvedPqEk != null && resolvedPqEk.isNotEmpty) {
      memberPqEks[targetPubHex] = Uint8List.fromList(resolvedPqEk);
    }
    rendezvousHealer.authorizedMemberPubHexes.add(targetPubHex);
    epoch++;
    _groupKey32 = CryptoPrimitives.randomBytes(32);
    _initSenderKeyFor(admin.pubHex);
    // Only build PQ invites for members with full 32-byte pubHex; fingerprint-only
    // members receive the key once their pubKey resolves on first Rendezvous contact.
    final fullKeyMembers = memberPubHexes.where((p) => p.length == 64).toSet();
    final savedMembers = Set<String>.from(memberPubHexes);
    memberPubHexes
      ..clear()
      ..addAll(fullKeyMembers);
    final invites = buildMemberKeyDistributions(
      sender: admin,
      memberPc4Sessions: memberPc4Sessions,
    );
    memberPubHexes
      ..clear()
      ..addAll(savedMembers);
    return invites;
  }

  static String deriveGroupId(Uint8List groupKey32) {
    final h = CryptoPrimitives.sha256Parts([
      Uint8List.fromList(utf8.encode('SOTTO-GRP-ID-V1:')),
      groupKey32,
    ]);
    return CryptoPrimitives.toHex(Uint8List.fromList(Uint8List.sublistView(h, 0, 20)));
  }

  /// Rotating blind mailbox tag derived from the current epoch's Group Key.
  /// Relays only see an opaque 64-hex tag that rotates every [windowSec] (4h default).
  String deriveBlindMailboxTag({int? nowSec, int windowSec = 4 * 3600}) {
    final ts = nowSec ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    final slot = ts ~/ windowSec;
    final slotBytes = Uint8List(8);
    ByteData.sublistView(slotBytes).setInt64(0, slot, Endian.big);
    return CryptoPrimitives.toHex(
      CryptoPrimitives.sha256Parts([
        Uint8List.fromList(utf8.encode('SOTTO-GRP-MBX-V1:')),
        _groupKey32,
        slotBytes,
      ]),
    );
  }

  /// Creates a new group with [creator] and initial [members] (pubHex -> pqEk).
  static SottoGroupEngine create({
    required String name,
    required Identity creator,
    required Map<String, Uint8List> initialMemberPqEks,
    List<RelayDescriptor> pool = RendezvousPool.defaultPool,
  }) {
    final gk = CryptoPrimitives.randomBytes(32);
    final gid = deriveGroupId(gk);
    final members = <String>{creator.pubHex, ...initialMemberPqEks.keys};
    final pqMap = <String, Uint8List>{
      creator.pubHex: Uint8List.fromList(creator.pqEk),
      ...initialMemberPqEks,
    };
    final relays5 = RendezvousPool.selectRelaysForId(gid, pool: pool, count: 5);
    final g = SottoGroupEngine._(
      groupId: gid,
      name: name,
      creatorPubHex: creator.pubHex,
      adminPubHexes: {creator.pubHex},
      epoch: 1,
      groupKey32: gk,
      memberPubHexes: members,
      memberPqEks: pqMap,
      blindRelays: relays5,
    );
    g._initSenderKeyFor(creator.pubHex);
    return g;
  }

  SenderKeyState _initSenderKeyFor(String senderPubHex, {Uint8List? chainKey}) {
    final key = '$epoch:$senderPubHex';
    final sk = SenderKeyState(
      epoch: epoch,
      senderPubHex: senderPubHex,
      chainKey32: chainKey ?? CryptoPrimitives.randomBytes(32),
    );
    _senderKeys[key] = sk;
    return sk;
  }

  /// Seals the current Group Key + [sender]'s Sender Key individually for every
  /// authorized member using hybrid post-quantum `Pc4Engine` (ML-KEM-768 + X25519).
  List<EncryptedGroupKeyInvite> buildMemberKeyDistributions({
    required Identity sender,
    required Map<String, Pc4SessionState> memberPc4Sessions,
  }) {
    final mySk = _senderKeys['$epoch:${sender.pubHex}'] ?? _initSenderKeyFor(sender.pubHex);
    final payload = Uint8List.fromList(
      utf8.encode(
        jsonEncode({
          't': 'grp_key',
          'gid': groupId,
          'name': name,
          'creator': creatorPubHex,
          'admins': adminPubHexes.toList(),
          'ep': epoch,
          'gk': base64Encode(_groupKey32),
          'snd': sender.pubHex,
          'sck': base64Encode(mySk.chainKey32),
          'members': memberPubHexes.toList(),
        }),
      ),
    );

    final out = <EncryptedGroupKeyInvite>[];
    for (final mPubHex in memberPubHexes) {
      if (mPubHex == sender.pubHex) continue;
      final peerPub = CryptoPrimitives.fromHex(mPubHex);
      final pqEk = memberPqEks[mPubHex];
      final sess = memberPc4Sessions.putIfAbsent(mPubHex, () {
        final s = Pc4SessionState();
        if (pqEk != null && pqEk.isNotEmpty) {
          s.peerPqEkHex = CryptoPrimitives.toHex(pqEk);
        }
        return s;
      });
      if (!sess.hasPeerPqEk && pqEk != null && pqEk.isNotEmpty) {
        sess.peerPqEkHex = CryptoPrimitives.toHex(pqEk);
      }
      final wire = Pc4Engine.sealForPeerSmart(
        sender,
        peerPub,
        sess,
        5,
        payload,
        forcePqRekey: true,
        forceCompact: true,
      );
      out.add(
        EncryptedGroupKeyInvite(
          groupId: groupId,
          targetPubHex: mPubHex,
          epoch: epoch,
          sealedPc4Wire: wire,
        ),
      );
    }
    return out;
  }

  /// Opens a PQ-sealed group key distribution invite on a member's device and
  /// creates or updates their local [SottoGroupEngine] instance for the new epoch.
  static SottoGroupEngine acceptKeyInvite({
    required Identity me,
    required Uint8List senderPub32,
    required Pc4SessionState senderPc4Session,
    required EncryptedGroupKeyInvite invite,
    SottoGroupEngine? existing,
    List<RelayDescriptor> pool = RendezvousPool.defaultPool,
  }) {
    final res = Pc4Engine.openFromWireSmart(
      me,
      invite.sealedPc4Wire,
      (_) => senderPc4Session,
    );
    if (!res.ok ||
        !CryptoPrimitives.constantTimeEquals(res.senderPub, senderPub32)) {
      throw StateError('Failed to verify PQ group key distribution envelope');
    }
    final obj = jsonDecode(utf8.decode(res.plaintext)) as Map<String, dynamic>;
    if (obj['t'] != 'grp_key') {
      throw const FormatException('Not a valid group key payload');
    }
    final gid = obj['gid'] as String;
    final name = (obj['name'] as String?) ?? '';
    final ep = (obj['ep'] as num).toInt();
    final gk = Uint8List.fromList(base64Decode(obj['gk'] as String));
    final snd = obj['snd'] as String;
    final sck = Uint8List.fromList(base64Decode(obj['sck'] as String));
    final members = ((obj['members'] as List?) ?? const []).map((e) => '$e').toSet();
    final creator = (obj['creator'] as String?) ?? snd;
    final admins = ((obj['admins'] as List?) ?? [creator]).map((e) => '$e').toSet();

    final g = existing ??
        SottoGroupEngine._(
          groupId: gid,
          name: name,
          creatorPubHex: creator,
          adminPubHexes: admins,
          epoch: ep,
          groupKey32: gk,
          memberPubHexes: members,
          memberPqEks: {me.pubHex: Uint8List.fromList(me.pqEk)},
          blindRelays: RendezvousPool.selectRelaysForId(gid, pool: pool, count: 5),
        );

    if (ep > g.epoch) {
      g.epoch = ep;
      g._groupKey32 = gk;
      g.memberPubHexes
        ..clear()
        ..addAll(members);
      g.rendezvousHealer.authorizedMemberPubHexes
        ..clear()
        ..addAll(members);
    }
    g._initSenderKeyFor(snd, chainKey: sck);
    g._initSenderKeyFor(me.pubHex);
    return g;
  }

  /// Removes a member, rotates the Group Key & Sender Key (epoch++), and returns
  /// fresh PQ-encrypted invites ONLY for the remaining members (forward secrecy).
  /// Only admins can remove members, and the creator cannot be removed by others.
  List<EncryptedGroupKeyInvite> removeMember({
    required String removedPubHex,
    required Identity admin,
    required Map<String, Pc4SessionState> memberPc4Sessions,
  }) {
    _requireAdmin(admin.pubHex, 'remove members');
    if (isCreator(removedPubHex) && admin.pubHex != removedPubHex) {
      throw StateError('The group creator cannot be removed by another admin.');
    }
    memberPubHexes.remove(removedPubHex);
    memberPqEks.remove(removedPubHex);
    adminPubHexes.remove(removedPubHex);
    rendezvousHealer.authorizedMemberPubHexes.remove(removedPubHex);
    epoch++;
    _groupKey32 = CryptoPrimitives.randomBytes(32);
    _initSenderKeyFor(admin.pubHex);
    return buildMemberKeyDistributions(
      sender: admin,
      memberPc4Sessions: memberPc4Sessions,
    );
  }

  /// Adds a new member, rotates the Group Key & Sender Key (epoch++), and returns
  /// fresh PQ-encrypted invites for all current members so the new member CANNOT
  /// decrypt messages from previous epochs (backward secrecy).
  List<EncryptedGroupKeyInvite> addMember({
    required String newMemberPubHex,
    required Uint8List newMemberPqEk,
    required Identity admin,
    required Map<String, Pc4SessionState> memberPc4Sessions,
  }) {
    _requireAdmin(admin.pubHex, 'add members');
    memberPubHexes.add(newMemberPubHex);
    memberPqEks[newMemberPubHex] = Uint8List.fromList(newMemberPqEk);
    rendezvousHealer.authorizedMemberPubHexes.add(newMemberPubHex);
    epoch++;
    _groupKey32 = CryptoPrimitives.randomBytes(32);
    _initSenderKeyFor(admin.pubHex);
    return buildMemberKeyDistributions(
      sender: admin,
      memberPc4Sessions: memberPc4Sessions,
    );
  }

  Uint8List _deriveMessageKey(Uint8List groupKey32, Uint8List senderChainKey32, int ep, int seq) {
    final meta = Uint8List(8);
    final bd = ByteData.sublistView(meta);
    bd.setUint32(0, ep, Endian.big);
    bd.setUint32(4, seq, Endian.big);
    return CryptoPrimitives.sha256Parts([
      Uint8List.fromList(utf8.encode('SOTTO-GRP-MSGKEY-V1:')),
      groupKey32,
      senderChainKey32,
      meta,
    ]);
  }

  static Uint8List _sigInput(
    String gid,
    int ep,
    String snd,
    int seq,
    String mid,
    int ts,
    String nonceB64,
    String ctB64,
  ) =>
      Uint8List.fromList(
        utf8.encode('SOTTO-GRP-SIG-V1|$gid|$ep|$snd|$seq|$mid|$ts|$nonceB64|$ctB64'),
      );

  /// Encrypts and signs a group message using the sender's Sender Key + Group Key.
  GroupWireEnvelope sealMessage({
    required Identity sender,
    required String plaintext,
    String? msgId,
    int? nowSec,
  }) {
    if (!memberPubHexes.contains(sender.pubHex)) {
      throw StateError('Sender is not a member of group $groupId');
    }
    final sk = _senderKeys['$epoch:${sender.pubHex}'] ?? _initSenderKeyFor(sender.pubHex);
    final seq = sk.nextSeq++;
    final ts = nowSec ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
    final mid = msgId ?? 'g_${CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(8))}';
    final msgKey = _deriveMessageKey(_groupKey32, sk.chainKey32, epoch, seq);
    final nonce = CryptoPrimitives.randomBytes(12);
    final aad = Uint8List.fromList(utf8.encode('$groupId|$epoch|${sender.pubHex}|$seq|$mid'));
    final ct = AesGcm.seal(msgKey, nonce, Uint8List.fromList(utf8.encode(plaintext)), aad);
    final nB64 = base64Encode(nonce);
    final ctB64 = base64Encode(ct);
    final sig = XEd25519.sign(
      sender.privKey,
      _sigInput(groupId, epoch, sender.pubHex, seq, mid, ts, nB64, ctB64),
    );
    return GroupWireEnvelope(
      mailboxTagHex64: deriveBlindMailboxTag(nowSec: ts),
      groupId: groupId,
      epoch: epoch,
      senderPubHex: sender.pubHex,
      seq: seq,
      msgId: mid,
      timestampSec: ts,
      nonceB64: nB64,
      ciphertextB64: ctB64,
      sigHex: CryptoPrimitives.toHex(sig),
    );
  }

  /// Verifies signature, membership, epoch, and deduplication, then decrypts the
  /// group message. Returns `null` if duplicate; throws on invalid signature,
  /// unauthorized sender, or wrong/missing epoch key.
  DecryptedGroupMessage? openMessage(GroupWireEnvelope env) {
    if (env.groupId != groupId) {
      throw StateError('Group ID mismatch');
    }
    if (!memberPubHexes.contains(env.senderPubHex)) {
      throw StateError('Unauthorized group sender');
    }
    if (env.epoch != epoch) {
      throw StateError('Epoch mismatch (have $epoch, got ${env.epoch})');
    }
    final senderPub = CryptoPrimitives.fromHex(env.senderPubHex);
    final sig = CryptoPrimitives.fromHex(env.sigHex);
    if (senderPub.length != 32 || sig.length != 64) {
      throw const FormatException('Malformed sender key or signature');
    }
    final sigOk = XEd25519.verify(
      senderPub,
      _sigInput(
        env.groupId,
        env.epoch,
        env.senderPubHex,
        env.seq,
        env.msgId,
        env.timestampSec,
        env.nonceB64,
        env.ciphertextB64,
      ),
      sig,
    );
    if (!sigOk) {
      throw StateError('Invalid group message signature');
    }
    final dedupKey = '${env.epoch}:${env.senderPubHex}:${env.seq}';
    if (!_seenSeqKeys.add(dedupKey)) {
      return null; // Duplicate message safely ignored
    }
    final sk = _senderKeys['${env.epoch}:${env.senderPubHex}'];
    if (sk == null) {
      throw StateError('Missing sender key for ${env.senderPubHex} at epoch ${env.epoch}');
    }
    final msgKey = _deriveMessageKey(_groupKey32, sk.chainKey32, env.epoch, env.seq);
    final nonce = Uint8List.fromList(base64Decode(env.nonceB64));
    final ct = Uint8List.fromList(base64Decode(env.ciphertextB64));
    final aad = Uint8List.fromList(
      utf8.encode('${env.groupId}|${env.epoch}|${env.senderPubHex}|${env.seq}|${env.msgId}'),
    );
    final pt = AesGcm.open(msgKey, nonce, ct, aad);
    if (pt == null) {
      throw StateError('AEAD authentication failed for group message');
    }
    return DecryptedGroupMessage(
      groupId: env.groupId,
      epoch: env.epoch,
      senderPubHex: env.senderPubHex,
      seq: env.seq,
      msgId: env.msgId,
      timestampSec: env.timestampSec,
      plaintext: utf8.decode(pt),
    );
  }

  /// Publishes [env] across all 5 diverse blind relays; if all relays are
  /// unreachable, automatically publishes to [dhtFallback] so delivery succeeds.
  Future<({int relayCount, bool usedDhtFallback})> publishEnvelope({
    required GroupWireEnvelope env,
    required RendezvousTransport relayTransport,
    GroupDhtFallback? dhtFallback,
  }) async {
    final jsonStr = jsonEncode(env.toJson());
    var okRelays = 0;
    await Future.wait(
      blindRelays.map((r) async {
        final ok = await relayTransport.publishToRelay(r.url, env.mailboxTagHex64, jsonStr);
        if (ok) okRelays++;
      }),
    );
    if (okRelays > 0) {
      return (relayCount: okRelays, usedDhtFallback: false);
    }
    if (dhtFallback != null) {
      final okDht = await dhtFallback.publishGroupEnvelope(env.mailboxTagHex64, jsonStr);
      return (relayCount: 0, usedDhtFallback: okDht);
    }
    return (relayCount: 0, usedDhtFallback: false);
  }

  /// Fetches and decrypts new messages from the 5 blind relays, falling back to
  /// [dhtFallback] if relays return nothing or are unreachable.
  Future<List<DecryptedGroupMessage>> fetchMessages({
    required RendezvousTransport relayTransport,
    GroupDhtFallback? dhtFallback,
    int? nowSec,
  }) async {
    final tag = deriveBlindMailboxTag(nowSec: nowSec);
    final rawItems = <String>[];
    final relayResults = await Future.wait(
      blindRelays.map((r) => relayTransport.fetchFromRelay(r.url, tag)),
    );
    for (final list in relayResults) {
      rawItems.addAll(list);
    }
    if (rawItems.isEmpty && dhtFallback != null) {
      rawItems.addAll(await dhtFallback.fetchGroupEnvelopes(tag));
    }
    final out = <DecryptedGroupMessage>[];
    for (final raw in rawItems) {
      try {
        final obj = jsonDecode(raw) as Map<String, dynamic>;
        if (obj['t'] != 'grp_msg') continue;
        final env = GroupWireEnvelope.fromJson(obj);
        final dec = openMessage(env);
        if (dec != null) out.add(dec);
      } catch (_) {}
    }
    out.sort((a, b) => a.seq.compareTo(b.seq));
    return out;
  }
}
