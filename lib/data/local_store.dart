import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import '../crypto/aes_gcm.dart';
import '../crypto/ml_kem_768.dart';
import '../crypto/pc3_engine.dart';
import '../crypto/pc4_engine.dart';
import '../crypto/sha.dart';
import '../crypto/sotto_id.dart';
import 'models.dart';

/// Encrypted local vault mirroring Android LocalStore.kt & Windows LocalStore.cs:
/// - AES-256-GCM vault (`vault.pc3`) with atomic tmp+rename writes
/// - Fail-closed key loading (corrupted key never overwrites vault)
/// - Salted PBKDF2-HMAC-SHA256 App Lock PIN (60,000 iterations)
/// - Indistinguishable 64-byte `kAux` Emergency Wipe / Duress PIN with plausible deniability
/// - True hard delete & zero-wipe for messages, contacts, and `.senc` media files
/// - 128-bit one-time burn tokens & persistent PC3 replay cache
class LocalStore {
  final Directory _dir;
  late final Directory mediaDir;
  late final File _vaultFile;
  late final File _keyFile;

  Uint8List? _vaultKey;
  String? vaultKeyError;

  Identity? me;
  UserPrefs prefs = UserPrefs();
  final List<ContactRecord> contacts = [];
  final List<MessageRecord> messages = [];
  final List<BlindDropRecord> blindDrops = [];
  final List<String> oneTimeTokens = [];
  final List<String> peerCache = [];
  final LinkedHashSet<String> _seenPc3Hashes = LinkedHashSet<String>();

  static final Uint8List _vaultAad = Uint8List.fromList(utf8.encode('OBSIDIAN-VAULT-V1'));
  static final Uint8List _mediaMagic = Uint8List.fromList([0x53, 0x45, 0x4E, 0x43]); // "SENC"
  static final Uint8List _mediaSalt = Uint8List.fromList(utf8.encode('SOTTO-MEDIA-V1'));
  static final Uint8List _mediaInfo = Uint8List.fromList(utf8.encode('file-enc'));

  LocalStore({Directory? baseDir}) : _dir = baseDir ?? _defaultVaultDir() {
    if (!_dir.existsSync()) _dir.createSync(recursive: true);
    mediaDir = Directory('${_dir.path}${Platform.pathSeparator}media');
    if (!mediaDir.existsSync()) mediaDir.createSync(recursive: true);
    _vaultFile = File('${_dir.path}${Platform.pathSeparator}vault.pc3');
    _keyFile = File('${_dir.path}${Platform.pathSeparator}vault.key');
    _vaultKey = _loadOrInitKey();
    load();
  }

  static Directory _defaultVaultDir() {
    final env = Platform.environment;
    if (Platform.isWindows) {
      final appData = env['APPDATA'] ?? env['USERPROFILE'] ?? '.';
      return Directory('$appData\\Sotto\\sotto_vault');
    }
    if (Platform.isMacOS) {
      final home = env['HOME'] ?? '.';
      return Directory('$home/Library/Application Support/Sotto/sotto_vault');
    }
    final home = env['HOME'];
    if (home != null && home.isNotEmpty) {
      return Directory('$home/.local/share/sotto/sotto_vault');
    }
    return Directory('${Directory.systemTemp.path}/sotto_vault');
  }

  bool get hasIdentity => me != null;
  bool get hasLockPin => prefs.lockPin.trim().isNotEmpty;

  Uint8List? _loadOrInitKey() {
    vaultKeyError = null;
    if (_keyFile.existsSync()) {
      final raw = _keyFile.readAsBytesSync();
      if (raw.length == 32) return raw;
      // Fail-closed: never overwrite existing vault when key is malformed
      vaultKeyError =
          'Vault key file is invalid; existing vault left untouched to prevent data loss.';
      return null;
    }
    if (_vaultFile.existsSync()) {
      vaultKeyError =
          'Vault key file missing; existing vault left untouched to prevent data loss.';
      return null;
    }
    final fresh = CryptoPrimitives.randomBytes(32);
    _writeAtomic(_keyFile, fresh);
    return fresh;
  }

  void _writeAtomic(File target, Uint8List bytes) {
    final tmp = File('${target.path}.tmp');
    tmp.writeAsBytesSync(bytes, flush: true);
    tmp.renameSync(target.path);
  }

  bool backupAndResetCorruptVault() {
    try {
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(RegExp(r'[:.]'), '-');
      if (_vaultFile.existsSync()) {
        _vaultFile.renameSync('${_vaultFile.path}.bak-$stamp');
      }
      if (_keyFile.existsSync()) {
        _keyFile.renameSync('${_keyFile.path}.bak-$stamp');
      }
      vaultKeyError = null;
      me = null;
      prefs = UserPrefs();
      contacts.clear();
      messages.clear();
      blindDrops.clear();
      oneTimeTokens.clear();
      peerCache.clear();
      _seenPc3Hashes.clear();
      final fresh = CryptoPrimitives.randomBytes(32);
      _writeAtomic(_keyFile, fresh);
      _vaultKey = fresh;
      return true;
    } catch (e) {
      vaultKeyError = '$e';
      return false;
    }
  }

  /* ==================== PIN & DURESS WIPE PIN ==================== */

  void setPin(String plainPin) {
    final trimmed = plainPin.trim();
    if (trimmed.isEmpty) {
      prefs.lockPin = '';
      prefs.lockAuxHex = CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(64));
    } else {
      final salt = CryptoPrimitives.randomBytes(16);
      final dk = CryptoPrimitives.pbkdf2HmacSha256(trimmed, salt, 60000, 32);
      prefs.lockPin =
          'pbkdf2\$v1\$${CryptoPrimitives.toHex(salt)}\$${CryptoPrimitives.toHex(dk)}';
      if (prefs.lockAuxHex.length != 128) {
        prefs.lockAuxHex =
            CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(64));
      }
    }
    save();
  }

  String? setWipePin(String currentNormalPin, String newWipePin) {
    if (!hasLockPin) return 'Set the primary App Lock PIN first.';
    if (!verifyPin(currentNormalPin)) return 'Primary PIN is incorrect.';
    final w = newWipePin.trim();
    if (w.length < 4) return 'Wipe PIN must be at least 4 characters.';
    if (verifyPin(w)) return 'Wipe PIN cannot match the primary PIN.';
    final salt = CryptoPrimitives.randomBytes(16);
    final dk = CryptoPrimitives.pbkdf2HmacSha256(w, salt, 60000, 32);
    final pad = CryptoPrimitives.randomBytes(16);
    final blob = Uint8List(64);
    blob.setRange(0, 16, salt);
    blob.setRange(16, 48, dk);
    blob.setRange(48, 64, pad);
    prefs.lockAuxHex = CryptoPrimitives.toHex(blob);
    save();
    return null;
  }

  String? clearWipePin(String currentNormalPin) {
    if (!hasLockPin) return 'Primary PIN is not configured.';
    if (!verifyPin(currentNormalPin)) return 'Primary PIN is incorrect.';
    prefs.lockAuxHex = CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(64));
    save();
    return null;
  }

  bool verifyPin(String candidate) {
    final stored = prefs.lockPin.trim();
    if (stored.isEmpty) return true;
    final cand = candidate.trim();
    if (stored.startsWith('pbkdf2\$v1\$')) {
      final parts = stored.split(r'$');
      if (parts.length != 4) return false;
      final salt = CryptoPrimitives.fromHex(parts[2]);
      final expected = CryptoPrimitives.fromHex(parts[3]);
      final actual = CryptoPrimitives.pbkdf2HmacSha256(
        cand,
        salt,
        60000,
        expected.length,
      );
      return CryptoPrimitives.constantTimeEquals(actual, expected);
    }
    if (cand == stored) {
      setPin(cand);
      return true;
    }
    return false;
  }

  /// Returns: 1 = Normal unlock, 2 = Emergency Wipe (silent duress!), 0 = Invalid.
  int checkPinOrWipe(String candidate) {
    if (verifyPin(candidate)) return 1;
    final aux = prefs.lockAuxHex.trim();
    final cand = candidate.trim();
    if (aux.length == 128 && cand.isNotEmpty) {
      final raw = CryptoPrimitives.fromHex(aux);
      if (raw.length == 64) {
        final salt = Uint8List.sublistView(raw, 0, 16);
        final expected = Uint8List.sublistView(raw, 16, 48);
        final actual = CryptoPrimitives.pbkdf2HmacSha256(cand, salt, 60000, 32);
        if (CryptoPrimitives.constantTimeEquals(actual, expected)) return 2;
      }
    }
    return 0;
  }

  void _secureWipeFile(File f) {
    try {
      if (!f.existsSync()) return;
      final len = f.lengthSync();
      if (len > 0 && len <= 128 * 1024 * 1024) {
        final raf = f.openSync(mode: FileMode.writeOnlyAppend);
        try {
          raf.setPositionSync(0);
          final chunkSize = len < 65536 ? len : 65536;
          final zeros = Uint8List(chunkSize);
          var rem = len;
          while (rem > 0) {
            final take = rem < chunkSize ? rem : chunkSize;
            raf.writeFromSync(zeros, 0, take);
            rem -= take;
          }
          raf.flushSync();
        } finally {
          raf.closeSync();
        }
      }
      f.deleteSync();
    } catch (_) {
      try {
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }

  void executeEmergencyWipe() {
    try {
      if (mediaDir.existsSync()) {
        for (final entity in mediaDir.listSync()) {
          if (entity is File) _secureWipeFile(entity);
        }
      }
      for (final entity in _dir.listSync()) {
        if (entity is File) {
          final name = entity.uri.pathSegments.last;
          if (name.startsWith('vault') ||
              name.endsWith('.tmp') ||
              name.endsWith('.bak')) {
            _secureWipeFile(entity);
          }
        }
      }
    } catch (_) {}
    me = null;
    prefs = UserPrefs();
    contacts.clear();
    messages.clear();
    blindDrops.clear();
    oneTimeTokens.clear();
    peerCache.clear();
    _seenPc3Hashes.clear();
    vaultKeyError = null;
    if (!mediaDir.existsSync()) mediaDir.createSync(recursive: true);
    final fresh = CryptoPrimitives.randomBytes(32);
    _writeAtomic(_keyFile, fresh);
    _vaultKey = fresh;
  }

  /* ==================== IDENTITY & CONTACTS ==================== */

  void initIdentity(String name) {
    me = Pc3Engine.createIdentity(name);
    ensureSelfContact();
    save();
  }

  void updateDisplayName(String name) {
    final trimmed = name.trim();
    if (trimmed.isNotEmpty && me != null) {
      me!.displayName = trimmed;
      save();
    }
  }

  void updateProfile(String name, String? bio, String? avatarB64) {
    if (name.trim().isNotEmpty && me != null) me!.displayName = name.trim();
    if (bio != null) prefs.bio = bio.trim();
    if (avatarB64 != null) prefs.avatarB64 = avatarB64;
    save();
  }

  void updateContactProfile(
    String peerId,
    String? name,
    String? bio,
    String? avatarB64,
  ) {
    final c = findContact(peerId);
    if (c == null) return;
    var changed = false;
    if (name != null && name.trim().isNotEmpty && !c.isSelf && c.name != name.trim()) {
      c.name = name.trim();
      changed = true;
    }
    if (bio != null && c.bio != bio) {
      c.bio = bio;
      changed = true;
    }
    if (avatarB64 != null && avatarB64.isNotEmpty && c.avatarB64 != avatarB64) {
      c.avatarB64 = avatarB64;
      changed = true;
    }
    if (changed) save();
  }

  void ensureSelfContact() {
    final m = me;
    if (m == null) return;
    final myId = Pc3Engine.toHex(m.pubKey);
    if (!contacts.any((c) => c.isSelf || c.id == myId)) {
      contacts.insert(
        0,
        ContactRecord(
          id: myId,
          name: prefs.language == 'fa' ? 'یادداشت‌های امن من' : 'Saved Notes',
          pubHex: myId,
          isSelf: true,
          verified: true,
          lastSeen: DateTime.now().millisecondsSinceEpoch ~/ 1000,
        ),
      );
    }
  }

  static bool isPlaceholderName(String name) {
    final t = name.trim();
    if (t.isEmpty) return true;
    return RegExp(r'^(Contact|مخاطب)\s+[0-9a-fA-F]{4,}$').hasMatch(t);
  }

  ContactRecord upsertContact(
    Uint8List pubKey,
    String name,
    int port,
    List<String> eps,
  ) {
    final id = Pc3Engine.toHex(pubKey);
    final cleanName = name.trim();
    var c = findContact(id);
    if (c == null) {
      final fallbackName = prefs.language == 'fa'
          ? 'مخاطب ${id.substring(0, 6)}'
          : 'Contact ${id.substring(0, 6)}';
      c = ContactRecord(
        id: id,
        name: cleanName.isNotEmpty ? cleanName : fallbackName,
        pubHex: id,
        port: port > 0 ? port : 48291,
        isSelf: me != null && Pc3Engine.toHex(me!.pubKey) == id,
      );
      contacts.add(c);
    } else {
      if (cleanName.isNotEmpty &&
          !c.isSelf &&
          (!isPlaceholderName(cleanName) || isPlaceholderName(c.name))) {
        c.name = cleanName;
      }
      if (port > 0) c.port = port;
    }
    for (final ep in eps) {
      final clean = ep.trim();
      if (clean.isNotEmpty && !c.endpoints.contains(clean)) {
        c.endpoints.add(clean);
      }
    }
    c.lastSeen = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    save();
    return c;
  }

  ContactRecord? findContact(String? peerId) {
    if (peerId == null) return null;
    for (final c in contacts) {
      if (c.id == peerId) return c;
    }
    return null;
  }

  Pc4SessionState? getOrCreatePc4State(String? peerId) =>
      findContact(peerId)?.pc4;

  bool deleteContact(String peerId) {
    final idx = contacts.indexWhere((c) => c.id == peerId);
    if (idx < 0 || contacts[idx].isSelf) return false;
    final oldPaths = messages
        .where((m) => m.peerId == peerId && m.localPath.isNotEmpty)
        .map((m) => m.localPath)
        .toList();
    contacts.removeAt(idx);
    messages.removeWhere((m) => m.peerId == peerId);
    for (final p in oldPaths) {
      _tryDeleteMediaFile(p);
    }
    save();
    return true;
  }

  ContactRecord createGroupWithMembers(String name, List<String> memberIds) {
    final myPub = me?.pubHex ?? '';
    final rnd = CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(20));
    final cleanName = name.trim().isNotEmpty
        ? name.trim()
        : (prefs.language == 'fa' ? 'گروه جدید' : 'New Group');
    final members = <String>{if (myPub.isNotEmpty) myPub, ...memberIds.where((m) => m.isNotEmpty)}.toList();
    final c = ContactRecord(
      id: 'grp_$rnd',
      name: cleanName,
      pubHex: rnd,
      chatType: 'group',
      groupCreatorPubHex: myPub,
      groupAdminPubHexes: [if (myPub.isNotEmpty) myPub],
      groupMemberPubHexes: members,
      lastSeen: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    contacts.add(c);
    save();
    return c;
  }

  /// Only group admins can rename or edit group bio.
  String? updateGroupInfo(String groupId, {String? name, String? bio}) {
    final g = findContact(groupId);
    final myPub = me?.pubHex ?? '';
    if (g == null || g.chatType != 'group') return 'Group not found';
    if (!g.isGroupAdmin(myPub)) {
      return prefs.language == 'fa'
          ? 'فقط ادمین گروه می‌تواند مشخصات گروه را تغییر دهد.'
          : 'Only group admins can edit group info.';
    }
    if (name != null && name.trim().isNotEmpty) g.name = name.trim();
    if (bio != null) g.bio = bio.trim();
    save();
    return null;
  }

  /// Admin adds a member by pubHex OR by Sotto ID (`sotto:...` v2 / `SOT-...` v1),
  /// even if the user is not in the admin's contacts.
  String? addGroupMemberById(String groupId, String rawMemberId) {
    final g = findContact(groupId);
    final myPub = me?.pubHex ?? '';
    if (g == null || g.chatType != 'group') return 'Group not found';
    if (!g.isGroupAdmin(myPub)) {
      return prefs.language == 'fa'
          ? 'فقط ادمین می‌تواند عضو جدید اضافه کند.'
          : 'Only admins can add members.';
    }
    final clean = rawMemberId.trim();
    if (clean.isEmpty) {
      return prefs.language == 'fa' ? 'آی‌دی معتبر وارد کنید.' : 'Enter a valid ID.';
    }
    String resolvedId;
    if (clean.toLowerCase().startsWith('sotto:')) {
      try {
        final v2 = SottoId.decodeV2(clean);
        resolvedId = v2.fingerprint20Hex;
      } on FormatException catch (e) {
        return e.message;
      }
    } else if (SottoId.looksLike(clean)) {
      final dec = SottoId.tryDecode(clean);
      if (dec == null) {
        return prefs.language == 'fa'
            ? 'چک‌سام سوتو آی‌دی نامعتبر است.'
            : 'Invalid Sotto ID checksum.';
      }
      resolvedId = dec.pubHex ?? dec.dhtHashHex ?? dec.keyHashHex ?? clean;
    } else {
      resolvedId = clean;
    }
    if (!g.groupMemberPubHexes.contains(resolvedId)) {
      g.groupMemberPubHexes.add(resolvedId);
      save();
    }
    return null;
  }

  String? removeGroupMember(String groupId, String memberId) {
    final g = findContact(groupId);
    final myPub = me?.pubHex ?? '';
    if (g == null || g.chatType != 'group') return 'Group not found';
    if (!g.isGroupAdmin(myPub)) {
      return prefs.language == 'fa'
          ? 'فقط ادمین می‌تواند عضو را حذف کند.'
          : 'Only admins can remove members.';
    }
    if (g.isGroupCreator(memberId)) {
      return prefs.language == 'fa'
          ? 'سازندهٔ گروه قابل حذف نیست.'
          : 'The group creator cannot be removed.';
    }
    g.groupMemberPubHexes.remove(memberId);
    g.groupAdminPubHexes.remove(memberId);
    save();
    return null;
  }

  String? setGroupAdmin(String groupId, String memberId, {required bool makeAdmin}) {
    final g = findContact(groupId);
    final myPub = me?.pubHex ?? '';
    if (g == null || g.chatType != 'group') return 'Group not found';
    if (!g.isGroupAdmin(myPub)) {
      return prefs.language == 'fa'
          ? 'فقط ادمین می‌تواند سطح دسترسی تغییر دهد.'
          : 'Only admins can manage admin roles.';
    }
    if (!makeAdmin && g.isGroupCreator(memberId)) {
      return prefs.language == 'fa'
          ? 'سازندهٔ گروه نمی‌تواند از ادمینی عزل شود.'
          : 'The group creator cannot be demoted.';
    }
    if (makeAdmin) {
      if (!g.groupMemberPubHexes.contains(memberId)) return 'Not a member';
      if (!g.groupAdminPubHexes.contains(memberId)) {
        g.groupAdminPubHexes.add(memberId);
      }
    } else {
      g.groupAdminPubHexes.remove(memberId);
    }
    save();
    return null;
  }

  void leaveGroup(String groupId) {
    final g = findContact(groupId);
    final myPub = me?.pubHex ?? '';
    if (g == null || g.chatType != 'group') return;
    g.groupMemberPubHexes.remove(myPub);
    g.groupAdminPubHexes.remove(myPub);
    deleteContact(groupId);
  }

  ContactRecord createLocalGroupOrChannel(String name, String type) {
    final cleanType = type == 'channel' ? 'channel' : 'group';
    final rnd = CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(32));
    final fallback = cleanType == 'channel'
        ? (prefs.language == 'fa' ? 'کانال جدید' : 'New Channel')
        : (prefs.language == 'fa' ? 'گروه جدید' : 'New Group');
    final c = ContactRecord(
      id: rnd,
      name: name.trim().isEmpty ? fallback : name.trim(),
      pubHex: rnd,
      chatType: cleanType,
      lastSeen: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    );
    contacts.add(c);
    save();
    return c;
  }

  void toggleContactPin(String peerId) {
    final c = findContact(peerId);
    if (c == null) return;
    c.pinned = !c.pinned;
    save();
  }

  void toggleContactMute(String peerId) {
    final c = findContact(peerId);
    if (c == null) return;
    c.muted = !c.muted;
    save();
  }

  void toggleContactFavourite(String peerId) {
    final c = findContact(peerId);
    if (c == null) return;
    c.favourite = !c.favourite;
    save();
  }

  void toggleContactArchived(String peerId) {
    final c = findContact(peerId);
    if (c == null) return;
    c.archived = !c.archived;
    if (c.archived) c.pinned = false;
    save();
  }

  void toggleContactUnread(String peerId) {
    final c = findContact(peerId);
    if (c == null) return;
    c.unread = c.unread > 0 ? 0 : 1;
    save();
  }

  void toggleContactVerified(String peerId) {
    final c = findContact(peerId);
    if (c == null) return;
    c.verified = !c.verified;
    save();
  }

  void acknowledgeKeyChange(String peerId) {
    final c = findContact(peerId);
    if (c == null || !c.keyChangedWarning) return;
    c.keyChangedWarning = false;
    c.verified = true;
    save();
  }

  void incrementUnread(String peerId) {
    final c = findContact(peerId);
    if (c == null || c.isSelf) return;
    c.unread++;
    save();
  }

  void clearUnread(String peerId) {
    final c = findContact(peerId);
    if (c == null || c.unread == 0) return;
    c.unread = 0;
    save();
  }

  void updateContactLastSeen(String peerId, int tsSec) {
    final c = findContact(peerId);
    if (c == null || tsSec <= c.lastSeen) return;
    c.lastSeen = tsSec;
    save();
  }

  /* ==================== MESSAGES ==================== */

  bool addMessage(MessageRecord m) {
    final idx = messages.indexWhere((x) => x.id == m.id);
    if (idx >= 0) {
      final ex = messages[idx];
      if ((m.delivered && !ex.delivered) ||
          (m.acked && !ex.acked) ||
          (m.read && !ex.read)) {
        messages[idx] = ex.copyWith(
          delivered: ex.delivered || m.delivered,
          acked: ex.acked || m.acked,
          read: ex.read || m.read,
        );
        save();
      }
      return false;
    }
    var toAdd = m;
    if (!m.fromMe) {
      final peerMsgs = messages.where((x) => x.peerId == m.peerId);
      final lastTs = peerMsgs.isEmpty ? 0 : peerMsgs.last.timestamp;
      if (lastTs > 0 && m.timestamp <= lastTs) {
        final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        toAdd = m.copyWith(timestamp: nowSec > lastTs ? nowSec : lastTs + 1);
      }
    }
    messages.add(toAdd);
    save();
    return true;
  }

  List<MessageRecord> getMessages(String peerId) =>
      messages.where((m) => m.peerId == peerId).toList();

  MessageRecord? getLastMessage(String peerId) {
    for (var i = messages.length - 1; i >= 0; i--) {
      if (messages[i].peerId == peerId) return messages[i];
    }
    return null;
  }

  List<MessageRecord> getPendingOutbox({String? peerId}) => messages
      .where(
        (m) =>
            m.fromMe &&
            !m.delivered &&
            m.wireText.isNotEmpty &&
            (peerId == null || m.peerId == peerId),
      )
      .toList();

  List<String> getRecentMessageIds(String peerId, {int maxCount = 80}) {
    final list = getMessages(peerId);
    final start = list.length > maxCount ? list.length - maxCount : 0;
    return list.sublist(start).map((m) => m.id).toList();
  }

  List<MessageRecord> getSentMessagesMissingFrom(
    String peerId,
    Set<String> remoteIds, {
    int maxCount = 35,
  }) {
    final list = getMessages(peerId);
    final start = list.length > 80 ? list.length - 80 : 0;
    return list
        .sublist(start)
        .where(
          (m) => m.fromMe && m.wireText.isNotEmpty && !remoteIds.contains(m.id),
        )
        .take(maxCount)
        .toList();
  }

  void markDelivered(String msgId) {
    final idx = messages.indexWhere((m) => m.id == msgId);
    if (idx >= 0 && !messages[idx].delivered) {
      messages[idx] = messages[idx].copyWith(delivered: true);
      save();
    }
  }

  void markAcked(String msgId) {
    final idx = messages.indexWhere((m) => m.id == msgId);
    if (idx >= 0 && (!messages[idx].delivered || !messages[idx].acked)) {
      messages[idx] = messages[idx].copyWith(delivered: true, acked: true);
      save();
    }
  }

  void markRead(String msgId) {
    final idx = messages.indexWhere((m) => m.id == msgId);
    if (idx >= 0 &&
        (!messages[idx].delivered ||
            !messages[idx].acked ||
            !messages[idx].read)) {
      messages[idx] = messages[idx].copyWith(
        delivered: true,
        acked: true,
        read: true,
      );
      save();
    }
  }

  void markAllSentReadForPeer(String peerId) {
    var changed = false;
    for (var i = 0; i < messages.length; i++) {
      final m = messages[i];
      // CRITICAL: Never promote un-acked messages (e.g. photo/voice still on relay
      // or failed to reach receiver) to acked/read (double ticks ✓✓) on a bulk read!
      if (m.peerId == peerId && m.fromMe && m.acked && !m.read) {
        messages[i] = m.copyWith(delivered: true, acked: true, read: true);
        changed = true;
      }
    }
    if (changed) save();
  }

  void markRelayed(String msgId) {
    final idx = messages.indexWhere((m) => m.id == msgId);
    if (idx >= 0 && !messages[idx].relayedToMesh) {
      messages[idx] = messages[idx].copyWith(relayedToMesh: true);
      save();
    }
  }

  bool removeMessage(String msgId) {
    final oldPaths = messages
        .where((m) => m.id == msgId && m.localPath.isNotEmpty)
        .map((m) => m.localPath)
        .toList();
    final before = messages.length;
    messages.removeWhere((m) => m.id == msgId);
    for (final p in oldPaths) {
      _tryDeleteMediaFile(p);
    }
    if (messages.length != before) {
      save();
      return true;
    }
    return false;
  }

  void setMessageReaction(String msgId, String emoji) {
    final idx = messages.indexWhere((m) => m.id == msgId);
    if (idx >= 0) {
      messages[idx] = messages[idx].copyWith(reaction: emoji);
      save();
    }
  }

  void editMessageBody(String msgId, String newBody) {
    final idx = messages.indexWhere((m) => m.id == msgId);
    if (idx >= 0) {
      messages[idx] = messages[idx].copyWith(
        body: newBody,
        wireText: '',
        edited: true,
      );
      save();
    }
  }

  void markMessageDeletedForEveryone(String msgId) {
    removeMessage(msgId);
  }

  void toggleMessageStar(String msgId) {
    final idx = messages.indexWhere((m) => m.id == msgId);
    if (idx >= 0) {
      messages[idx] = messages[idx].copyWith(starred: !messages[idx].starred);
      save();
    }
  }

  void toggleMessagePin(String msgId) {
    final idx = messages.indexWhere((m) => m.id == msgId);
    if (idx < 0) return;
    final peer = messages[idx].peerId;
    final nextPin = !messages[idx].pinned;
    for (var i = 0; i < messages.length; i++) {
      if (messages[i].peerId == peer && messages[i].pinned) {
        messages[i] = messages[i].copyWith(pinned: false);
      }
    }
    messages[idx] = messages[idx].copyWith(pinned: nextPin);
    save();
  }

  void clearChatMessages(String peerId) {
    final oldPaths = messages
        .where((m) => m.peerId == peerId && m.localPath.isNotEmpty)
        .map((m) => m.localPath)
        .toList();
    messages.removeWhere((m) => m.peerId == peerId);
    for (final p in oldPaths) {
      _tryDeleteMediaFile(p);
    }
    final c = findContact(peerId);
    if (c != null) c.unread = 0;
    save();
  }

  /* ==================== TOKENS, REPLAY CACHE & BLIND DROPS ==================== */

  String createOneTimeToken() {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final exp = now + 86400;
    final tok = CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(16));
    _pruneExpiredTokens(now);
    oneTimeTokens.add('$tok:$exp');
    while (oneTimeTokens.length > 20) {
      oneTimeTokens.removeAt(0);
    }
    save();
    return tok;
  }

  void _pruneExpiredTokens(int nowSec) {
    oneTimeTokens.removeWhere((entry) {
      final sep = entry.indexOf(':');
      if (sep <= 0) return false;
      final exp = int.tryParse(entry.substring(sep + 1)) ?? 0;
      return exp > 0 && exp < nowSec;
    });
  }

  bool consumeOneTimeToken(String tok) {
    final clean = tok.trim().toLowerCase();
    if (clean.length != 32) return false;
    final cleanB = Uint8List.fromList(ascii.encode(clean));
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    _pruneExpiredTokens(now);
    final idx = oneTimeTokens.indexWhere((entry) {
      final sep = entry.indexOf(':');
      final raw = (sep > 0 ? entry.substring(0, sep) : entry).toLowerCase();
      return raw.length == 32 &&
          CryptoPrimitives.constantTimeEquals(
            Uint8List.fromList(ascii.encode(raw)),
            cleanB,
          );
    });
    if (idx < 0) return false;
    oneTimeTokens.removeAt(idx);
    save();
    return true;
  }

  bool checkAndRecordPc3Hash(String hash) {
    if (hash.isEmpty) return false;
    if (!_seenPc3Hashes.add(hash)) return true;
    while (_seenPc3Hashes.length > 2000) {
      _seenPc3Hashes.remove(_seenPc3Hashes.first);
    }
    save();
    return false;
  }

  void addBlindDrop(BlindDropRecord drop) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    blindDrops.removeWhere((d) => d.expiresAt <= now);
    if (blindDrops.any((d) => d.dropId == drop.dropId)) return;
    blindDrops.add(drop);
    if (blindDrops.length > 200) blindDrops.removeAt(0);
    save();
  }

  List<BlindDropRecord> takeBlindDropsForTag(String tagHex) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    blindDrops.removeWhere((d) => d.expiresAt <= now);
    final matched = blindDrops
        .where((d) => d.targetTag.toLowerCase() == tagHex.toLowerCase())
        .toList();
    if (matched.isNotEmpty) {
      blindDrops.removeWhere(
        (d) => d.targetTag.toLowerCase() == tagHex.toLowerCase(),
      );
      save();
    }
    return matched;
  }

  /* ==================== ENCRYPTED MEDIA ==================== */

  Uint8List? _deriveMediaKey() {
    final k = _vaultKey;
    if (k == null) return null;
    return CryptoPrimitives.hkdfSha256(k, _mediaSalt, _mediaInfo, 32);
  }

  /// Background-isolate media encryption + async disk write (zero UI jank).
  Future<String> saveMediaFileAsync(String fileName, Uint8List bytes) async {
    final safe = fileName
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .padRight(1)
        .trim();
    final name = safe.isEmpty ? 'file.bin' : (safe.length > 80 ? safe.substring(0, 80) : safe);
    final path =
        '${mediaDir.path}${Platform.pathSeparator}${DateTime.now().millisecondsSinceEpoch}_$name.senc';
    final mk = _deriveMediaKey();
    final salt = _mediaSalt;
    final magic = _mediaMagic;
    if (mk != null) {
      final blob = await Isolate.run(() {
        final nonce = CryptoPrimitives.randomBytes(12);
        final ct = AesGcm.seal(mk, nonce, bytes, salt);
        final out = Uint8List(4 + 12 + ct.length);
        out.setRange(0, 4, magic);
        out.setRange(4, 16, nonce);
        out.setRange(16, out.length, ct);
        return out;
      });
      await File(path).writeAsBytes(blob, flush: true);
      return path;
    }
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  /// Background-isolate media decryption (never blocks Flutter UI frames).
  Future<Uint8List?> readMediaBytesAsync(String localPath) async {
    if (localPath.isEmpty) return null;
    final f = File(localPath);
    if (!await f.exists()) return null;
    final raw = await f.readAsBytes();
    if (raw.length >= 32 &&
        raw[0] == _mediaMagic[0] &&
        raw[1] == _mediaMagic[1] &&
        raw[2] == _mediaMagic[2] &&
        raw[3] == _mediaMagic[3]) {
      final mk = _deriveMediaKey();
      if (mk == null) return null;
      final salt = _mediaSalt;
      return Isolate.run(
        () => AesGcm.open(
          mk,
          Uint8List.sublistView(raw, 4, 16),
          Uint8List.sublistView(raw, 16),
          salt,
        ),
      );
    }
    return raw;
  }

  String saveMediaFile(String fileName, Uint8List bytes) {
    final safe = fileName
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .padRight(1)
        .trim();
    final name = safe.isEmpty ? 'file.bin' : (safe.length > 80 ? safe.substring(0, 80) : safe);
    final f = File(
      '${mediaDir.path}${Platform.pathSeparator}${DateTime.now().millisecondsSinceEpoch}_$name.senc',
    );
    final mk = _deriveMediaKey();
    if (mk != null) {
      final nonce = CryptoPrimitives.randomBytes(12);
      final ct = AesGcm.seal(mk, nonce, bytes, _mediaSalt);
      final blob = Uint8List(4 + 12 + ct.length);
      blob.setRange(0, 4, _mediaMagic);
      blob.setRange(4, 16, nonce);
      blob.setRange(16, blob.length, ct);
      f.writeAsBytesSync(blob, flush: true);
      return f.path;
    }
    f.writeAsBytesSync(bytes, flush: true);
    return f.path;
  }

  Uint8List? readMediaBytes(String localPath) {
    if (localPath.isEmpty) return null;
    final f = File(localPath);
    if (!f.existsSync()) return null;
    final raw = f.readAsBytesSync();
    if (raw.length >= 32 &&
        raw[0] == _mediaMagic[0] &&
        raw[1] == _mediaMagic[1] &&
        raw[2] == _mediaMagic[2] &&
        raw[3] == _mediaMagic[3]) {
      final mk = _deriveMediaKey();
      if (mk == null) return null;
      return AesGcm.open(
        mk,
        Uint8List.sublistView(raw, 4, 16),
        Uint8List.sublistView(raw, 16),
        _mediaSalt,
      );
    }
    return raw;
  }

  void _tryDeleteMediaFile(String path) {
    if (path.isEmpty) return;
    try {
      final f = File(path);
      if (!f.existsSync()) return;
      final canonical = f.resolveSymbolicLinksSync();
      final root = mediaDir.resolveSymbolicLinksSync();
      if (!canonical.startsWith(root)) return;
      if (messages.any(
        (m) => m.localPath.isNotEmpty && m.localPath == path,
      )) {
        return;
      }
      _secureWipeFile(f);
    } catch (_) {}
  }

  /* ==================== PERSISTENCE ==================== */

  void save() {
    final key = _vaultKey;
    if (key == null || vaultKeyError != null) return;
    final root = <String, dynamic>{};
    final m = me;
    if (m != null) {
      m.ensurePqKeys();
      root['name'] = m.displayName;
      root['priv'] = Pc3Engine.toHex(m.privKey);
      root['pub'] = Pc3Engine.toHex(m.pubKey);
      root['pqSeed'] = Pc3Engine.toHex(m.pqSeed);
    }
    root['prefs'] = prefs.toJson();
    root['contacts'] = contacts.map((c) => c.toJson()).toList();
    root['messages'] = messages.map((x) => x.toJson()).toList();
    root['drops'] = blindDrops.map((d) => d.toJson()).toList();
    root['otTokens'] = oneTimeTokens;
    root['peerCache'] = peerCache.take(80).toList();
    root['seenPc3'] = _seenPc3Hashes.toList();

    final pt = Uint8List.fromList(utf8.encode(jsonEncode(root)));
    final nonce = CryptoPrimitives.randomBytes(12);
    final ct = AesGcm.seal(key, nonce, pt, _vaultAad);
    final blob = Uint8List(12 + ct.length);
    blob.setRange(0, 12, nonce);
    blob.setRange(12, blob.length, ct);
    _writeAtomic(_vaultFile, blob);
  }

  void load() {
    final key = _vaultKey;
    if (key == null || vaultKeyError != null || !_vaultFile.existsSync()) return;
    try {
      final blob = _vaultFile.readAsBytesSync();
      if (blob.length < 28) return;
      final pt = AesGcm.open(
        key,
        Uint8List.sublistView(blob, 0, 12),
        Uint8List.sublistView(blob, 12),
        _vaultAad,
      );
      if (pt == null) {
        vaultKeyError =
            'Failed to decrypt vault; key does not match vault.pc3. Files left untouched.';
        return;
      }
      final root = jsonDecode(utf8.decode(pt)) as Map<String, dynamic>;
      final priv = (root['priv'] as String?) ?? '';
      final pub = (root['pub'] as String?) ?? '';
      final pqSeedHex = (root['pqSeed'] as String?) ?? '';
      if (priv.length == 64 && pub.length == 64) {
        final pqSeed = pqSeedHex.length == MlKem768.seedSize * 2
            ? Pc3Engine.fromHex(pqSeedHex)
            : Uint8List(0);
        final upgraded = pqSeed.length != MlKem768.seedSize;
        me = Identity(
          privKey: Pc3Engine.fromHex(priv),
          pubKey: Pc3Engine.fromHex(pub),
          displayName: (root['name'] as String?) ?? 'Sotto User',
          pqSeed: pqSeed,
        )..ensurePqKeys();
        if (upgraded) save();
      }
      prefs = UserPrefs.fromJson(root['prefs'] as Map<String, dynamic>?);
      contacts
        ..clear()
        ..addAll(
          (root['contacts'] as List<dynamic>?)
                  ?.whereType<Map<String, dynamic>>()
                  .map(ContactRecord.fromJson) ??
              [],
        );
      messages
        ..clear()
        ..addAll(
          (root['messages'] as List<dynamic>?)
                  ?.whereType<Map<String, dynamic>>()
                  .map(MessageRecord.fromJson) ??
              [],
        );
      blindDrops
        ..clear()
        ..addAll(
          (root['drops'] as List<dynamic>?)
                  ?.whereType<Map<String, dynamic>>()
                  .map(BlindDropRecord.fromJson) ??
              [],
        );
      oneTimeTokens
        ..clear()
        ..addAll(
          (root['otTokens'] as List<dynamic>?)?.map((e) => '$e') ?? [],
        );
      peerCache
        ..clear()
        ..addAll(
          (root['peerCache'] as List<dynamic>?)?.map((e) => '$e') ?? [],
        );
      _seenPc3Hashes
        ..clear()
        ..addAll(
          (root['seenPc3'] as List<dynamic>?)?.map((e) => '$e') ?? [],
        );
      ensureSelfContact();
    } catch (_) {}
  }
}
