import '../crypto/pc4_engine.dart';
import '../crypto/sha.dart';

class ContactRecord {
  final String id;
  String name;
  final String pubHex;
  int port;
  final List<String> endpoints;
  bool verified;
  bool keyChangedWarning;
  bool pinned;
  bool muted;
  bool favourite;
  bool archived;
  String chatType; // "dm" | "group" | "channel"
  bool isSelf;
  int lastSeen;
  int unread;
  String bio;
  String avatarB64;
  String groupCreatorPubHex;
  final List<String> groupAdminPubHexes;
  final List<String> groupMemberPubHexes;
  Pc4SessionState pc4;

  ContactRecord({
    required this.id,
    required this.name,
    required this.pubHex,
    this.port = 48291,
    List<String>? endpoints,
    this.verified = false,
    this.keyChangedWarning = false,
    this.pinned = false,
    this.muted = false,
    this.favourite = false,
    this.archived = false,
    this.chatType = 'dm',
    this.isSelf = false,
    this.lastSeen = 0,
    this.unread = 0,
    this.bio = '',
    this.avatarB64 = '',
    this.groupCreatorPubHex = '',
    List<String>? groupAdminPubHexes,
    List<String>? groupMemberPubHexes,
    Pc4SessionState? pc4,
  })  : endpoints = endpoints ?? [],
        groupAdminPubHexes = groupAdminPubHexes ?? [],
        groupMemberPubHexes = groupMemberPubHexes ?? [],
        pc4 = pc4 ?? Pc4SessionState();

  bool isGroupAdmin(String pubHex) =>
      pubHex.isNotEmpty &&
      (pubHex == groupCreatorPubHex || groupAdminPubHexes.contains(pubHex));

  bool isGroupCreator(String pubHex) =>
      pubHex.isNotEmpty && pubHex == groupCreatorPubHex;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'pub': pubHex,
        'port': port,
        'eps': endpoints,
        'ver': verified,
        'kchg': keyChangedWarning,
        'pin': pinned,
        'mute': muted,
        'fav': favourite,
        'arch': archived,
        'ctype': chatType,
        'self': isSelf,
        'seen': lastSeen,
        'unread': unread,
        'bio': bio,
        'avatarB64': avatarB64,
        'gCreator': groupCreatorPubHex,
        'gAdmins': groupAdminPubHexes,
        'gMembers': groupMemberPubHexes,
        'pc4': pc4.toJson(),
      };

  factory ContactRecord.fromJson(Map<String, dynamic> o) => ContactRecord(
        id: (o['id'] as String?) ?? '',
        name: (o['name'] as String?) ?? '',
        pubHex: (o['pub'] as String?) ?? '',
        port: (o['port'] as num?)?.toInt() ?? 48291,
        endpoints:
            (o['eps'] as List<dynamic>?)?.map((e) => '$e').toList() ?? [],
        verified: (o['ver'] as bool?) ?? false,
        keyChangedWarning: (o['kchg'] as bool?) ?? false,
        pinned: (o['pin'] as bool?) ?? false,
        muted: (o['mute'] as bool?) ?? false,
        favourite: (o['fav'] as bool?) ?? false,
        archived: (o['arch'] as bool?) ?? false,
        chatType: (o['ctype'] as String?) ?? 'dm',
        isSelf: (o['self'] as bool?) ?? false,
        lastSeen: (o['seen'] as num?)?.toInt() ?? 0,
        unread: (o['unread'] as num?)?.toInt() ?? 0,
        bio: (o['bio'] as String?) ?? '',
        avatarB64: (o['avatarB64'] as String?) ?? '',
        groupCreatorPubHex: (o['gCreator'] as String?) ?? '',
        groupAdminPubHexes:
            (o['gAdmins'] as List<dynamic>?)?.map((e) => '$e').toList() ?? [],
        groupMemberPubHexes:
            (o['gMembers'] as List<dynamic>?)?.map((e) => '$e').toList() ?? [],
        pc4: Pc4SessionState.fromJson(o['pc4'] as Map<String, dynamic>?),
      );
}

class MessageRecord {
  final String id;
  final String peerId;
  final bool fromMe;
  final String kind; // text, image, voice, file, intro
  final String body;
  final String fileName;
  final String mime;
  final String localPath;
  final int fileSize;
  final int durationSec;
  final String wireText;
  final int timestamp;
  final bool delivered;
  final bool acked;
  final bool read;
  final bool relayedToMesh;
  final String reaction;
  final String replyToId;
  final String replyToSender;
  final String replyToBody;
  final bool starred;
  final bool pinned;
  final bool edited;
  final bool deleted;
  final String introPubHex;
  final String introName;
  final int introPort;
  final String introEndpoints;

  const MessageRecord({
    required this.id,
    required this.peerId,
    required this.fromMe,
    required this.kind,
    this.body = '',
    this.fileName = '',
    this.mime = '',
    this.localPath = '',
    this.fileSize = 0,
    this.durationSec = 0,
    this.wireText = '',
    required this.timestamp,
    this.delivered = false,
    this.acked = false,
    this.read = false,
    this.relayedToMesh = false,
    this.reaction = '',
    this.replyToId = '',
    this.replyToSender = '',
    this.replyToBody = '',
    this.starred = false,
    this.pinned = false,
    this.edited = false,
    this.deleted = false,
    this.introPubHex = '',
    this.introName = '',
    this.introPort = 48291,
    this.introEndpoints = '',
  });

  MessageRecord copyWith({
    String? body,
    String? wireText,
    int? timestamp,
    bool? delivered,
    bool? acked,
    bool? read,
    bool? relayedToMesh,
    String? reaction,
    bool? starred,
    bool? pinned,
    bool? edited,
    bool? deleted,
  }) =>
      MessageRecord(
        id: id,
        peerId: peerId,
        fromMe: fromMe,
        kind: kind,
        body: body ?? this.body,
        fileName: fileName,
        mime: mime,
        localPath: localPath,
        fileSize: fileSize,
        durationSec: durationSec,
        wireText: wireText ?? this.wireText,
        timestamp: timestamp ?? this.timestamp,
        delivered: delivered ?? this.delivered,
        acked: acked ?? this.acked,
        read: read ?? this.read,
        relayedToMesh: relayedToMesh ?? this.relayedToMesh,
        reaction: reaction ?? this.reaction,
        replyToId: replyToId,
        replyToSender: replyToSender,
        replyToBody: replyToBody,
        starred: starred ?? this.starred,
        pinned: pinned ?? this.pinned,
        edited: edited ?? this.edited,
        deleted: deleted ?? this.deleted,
        introPubHex: introPubHex,
        introName: introName,
        introPort: introPort,
        introEndpoints: introEndpoints,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'peer': peerId,
        'me': fromMe,
        'kind': kind,
        'body': body,
        'fn': fileName,
        'mime': mime,
        'path': localPath,
        'sz': fileSize,
        'dur': durationSec,
        'wire': wireText,
        'ts': timestamp,
        'dlv': delivered,
        'ack': acked,
        'rd': read,
        'relayed': relayedToMesh,
        'react': reaction,
        'rid': replyToId,
        'rsnd': replyToSender,
        'rbdy': replyToBody,
        'star': starred,
        'mpin': pinned,
        'edt': edited,
        'del': deleted,
        'ipub': introPubHex,
        'iname': introName,
        'iport': introPort,
        'ieps': introEndpoints,
      };

  factory MessageRecord.fromJson(Map<String, dynamic> o) => MessageRecord(
        id: (o['id'] as String?) ?? '',
        peerId: (o['peer'] as String?) ?? '',
        fromMe: (o['me'] as bool?) ?? false,
        kind: (o['kind'] as String?) ?? 'text',
        body: (o['body'] as String?) ?? '',
        fileName: (o['fn'] as String?) ?? '',
        mime: (o['mime'] as String?) ?? '',
        localPath: (o['path'] as String?) ?? '',
        fileSize: (o['sz'] as num?)?.toInt() ?? 0,
        durationSec: (o['dur'] as num?)?.toInt() ?? 0,
        wireText: (o['wire'] as String?) ?? '',
        timestamp: (o['ts'] as num?)?.toInt() ?? 0,
        delivered: (o['dlv'] as bool?) ?? false,
        acked: (o['ack'] as bool?) ?? false,
        read: (o['rd'] as bool?) ?? false,
        relayedToMesh: (o['relayed'] as bool?) ?? false,
        reaction: (o['react'] as String?) ?? '',
        replyToId: (o['rid'] as String?) ?? '',
        replyToSender: (o['rsnd'] as String?) ?? '',
        replyToBody: (o['rbdy'] as String?) ?? '',
        starred: (o['star'] as bool?) ?? false,
        pinned: (o['mpin'] as bool?) ?? false,
        edited: (o['edt'] as bool?) ?? false,
        deleted: (o['del'] as bool?) ?? false,
        introPubHex: (o['ipub'] as String?) ?? '',
        introName: (o['iname'] as String?) ?? '',
        introPort: (o['iport'] as num?)?.toInt() ?? 48291,
        introEndpoints: (o['ieps'] as String?) ?? '',
      );
}

class BlindDropRecord {
  final String dropId;
  final String targetTag;
  final String wireText;
  final int expiresAt;

  const BlindDropRecord({
    required this.dropId,
    required this.targetTag,
    required this.wireText,
    required this.expiresAt,
  });

  Map<String, dynamic> toJson() => {
        'id': dropId,
        'tag': targetTag,
        'wire': wireText,
        'exp': expiresAt,
      };

  factory BlindDropRecord.fromJson(Map<String, dynamic> o) => BlindDropRecord(
        dropId: (o['id'] as String?) ?? '',
        targetTag: (o['tag'] as String?) ?? '',
        wireText: (o['wire'] as String?) ?? '',
        expiresAt: (o['exp'] as num?)?.toInt() ?? 0,
      );
}

class UserPrefs {
  String theme;
  String accentHex;
  int bubbleRadius;
  bool compactMode;
  String lockPin;
  String lockAuxHex;
  int listenPort;
  bool homeNodeMode;
  bool friendMeshEnabled;
  String bridgeHost;
  String bridgeSecret;
  String manualPublicAddress;
  bool dhtEnabled;
  bool allowPrivateTunnel;
  bool volunteerRelayMode;
  bool offlineBluetoothMesh;
  bool blindRelaysEnabled;
  String customRelays;
  String bio;
  String avatarB64;
  bool shakeToConnectEnabled;
  String language; // "fa" | "en"
  bool persistentOfflineBg;
  bool biometricUnlockEnabled;
  String dismissedUpdateTag;
  int remindUpdateAfterSec;
  bool autoUpdateEnabled;

  UserPrefs({
    this.theme = 'light',
    this.accentHex = '#1F4D3A',
    this.bubbleRadius = 14,
    this.compactMode = false,
    this.lockPin = '',
    String? lockAuxHex,
    this.listenPort = 48291,
    this.homeNodeMode = false,
    this.friendMeshEnabled = true,
    this.bridgeHost = '',
    this.bridgeSecret = '',
    this.manualPublicAddress = '',
    this.dhtEnabled = true,
    this.allowPrivateTunnel = false,
    this.volunteerRelayMode = false,
    this.offlineBluetoothMesh = true,
    this.blindRelaysEnabled = true,
    this.customRelays = '',
    this.bio = 'Available on Sotto',
    this.avatarB64 = '',
    this.shakeToConnectEnabled = false,
    this.language = 'en',
    this.persistentOfflineBg = true,
    this.biometricUnlockEnabled = false,
    this.dismissedUpdateTag = '',
    this.remindUpdateAfterSec = 0,
    this.autoUpdateEnabled = true,
  }) : lockAuxHex = lockAuxHex ?? CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(64));

  Map<String, dynamic> toJson() => {
        'theme': theme,
        'accent': accentHex,
        'radius': bubbleRadius,
        'compact': compactMode,
        'pin': lockPin,
        'kAux': lockAuxHex,
        'port': listenPort,
        'homeNode': homeNodeMode,
        'friendMesh': friendMeshEnabled,
        'bridgeHost': bridgeHost,
        'bridgeSecret': bridgeSecret,
        'manualPub': manualPublicAddress,
        'dht': dhtEnabled,
        'privTun': allowPrivateTunnel,
        'volRelay': volunteerRelayMode,
        'btMesh': offlineBluetoothMesh,
        'blindRelays': blindRelaysEnabled,
        'customRelays': customRelays,
        'bio': bio,
        'avatarB64': avatarB64,
        'shakeEn': shakeToConnectEnabled,
        'lang': language,
        'persistBg': persistentOfflineBg,
        'bioLock': biometricUnlockEnabled,
        'updDismiss': dismissedUpdateTag,
        'updRemind': remindUpdateAfterSec,
        'autoUpd': autoUpdateEnabled,
      };

  factory UserPrefs.fromJson(Map<String, dynamic>? p) {
    if (p == null) return UserPrefs();
    final aux = ((p['kAux'] as String?) ?? '').trim();
    return UserPrefs(
      theme: (p['theme'] as String?) ?? 'light',
      accentHex: (p['accent'] as String?) ?? '#1F4D3A',
      bubbleRadius: (p['radius'] as num?)?.toInt() ?? 14,
      compactMode: (p['compact'] as bool?) ?? false,
      lockPin: (p['pin'] as String?) ?? '',
      lockAuxHex: aux.length == 128
          ? aux
          : CryptoPrimitives.toHex(CryptoPrimitives.randomBytes(64)),
      listenPort: (p['port'] as num?)?.toInt() ?? 48291,
      homeNodeMode: (p['homeNode'] as bool?) ?? false,
      friendMeshEnabled: (p['friendMesh'] as bool?) ?? true,
      bridgeHost: (p['bridgeHost'] as String?) ?? '',
      bridgeSecret: (p['bridgeSecret'] as String?) ?? '',
      manualPublicAddress: (p['manualPub'] as String?) ?? '',
      dhtEnabled: (p['dht'] as bool?) ?? true,
      allowPrivateTunnel: (p['privTun'] as bool?) ?? false,
      volunteerRelayMode: (p['volRelay'] as bool?) ?? false,
      offlineBluetoothMesh: (p['btMesh'] as bool?) ?? true,
      blindRelaysEnabled: (p['blindRelays'] as bool?) ?? true,
      customRelays: (p['customRelays'] as String?) ?? '',
      bio: (p['bio'] as String?) ?? 'Available on Sotto',
      avatarB64: (p['avatarB64'] as String?) ?? '',
      shakeToConnectEnabled: (p['shakeEn'] as bool?) ?? false,
      language: (p['lang'] as String?) == 'fa' ? 'fa' : 'en',
      persistentOfflineBg: (p['persistBg'] as bool?) ?? true,
      biometricUnlockEnabled: (p['bioLock'] as bool?) ?? false,
      dismissedUpdateTag: (p['updDismiss'] as String?) ?? '',
      remindUpdateAfterSec: (p['updRemind'] as num?)?.toInt() ?? 0,
      autoUpdateEnabled: (p['autoUpd'] as bool?) ?? true,
    );
  }
}

class DiscoveredPeer {
  final String pubHex;
  final String name;
  final String ip;
  final int port;
  final int seenAt;

  const DiscoveredPeer({
    required this.pubHex,
    required this.name,
    required this.ip,
    required this.port,
    required this.seenAt,
  });
}

class CallSignal {
  final String peerId;
  final String peerName;
  final String callId;
  final String action; // offer, answer, end, reject

  const CallSignal({
    required this.peerId,
    required this.peerName,
    required this.callId,
    required this.action,
  });
}
