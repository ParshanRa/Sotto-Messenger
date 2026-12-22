import 'dart:convert';
import 'dart:typed_data';
import 'aes_gcm.dart';
import 'ml_kem_768.dart';
import 'sha.dart';
import 'wire_codec.dart';
import 'x25519.dart';

class Identity {
  final Uint8List privKey;
  final Uint8List pubKey;
  String displayName;
  Uint8List pqSeed;
  Uint8List pqEk;
  Uint8List pqDk;

  Identity({
    required this.privKey,
    required this.pubKey,
    required this.displayName,
    Uint8List? pqSeed,
    Uint8List? pqEk,
    Uint8List? pqDk,
  })  : pqSeed = pqSeed ?? Uint8List(0),
        pqEk = pqEk ?? Uint8List(0),
        pqDk = pqDk ?? Uint8List(0);

  void ensurePqKeys() {
    if (pqSeed.length != MlKem768.seedSize) {
      pqSeed = MlKem768.generateSeed();
    }
    if (pqEk.length != MlKem768.ekSize || pqDk.length != MlKem768.dkSize) {
      final (ek, dk) = MlKem768.keyGenFromSeed(pqSeed);
      pqEk = ek;
      pqDk = dk;
    }
  }

  String get pubHex => CryptoPrimitives.toHex(pubKey);
}

class ContactCard {
  final Uint8List pubKey;
  final String displayName;
  final int port;
  final List<String> endpoints;

  const ContactCard({
    required this.pubKey,
    required this.displayName,
    required this.port,
    required this.endpoints,
  });
}

class OpenedEnvelope {
  final Uint8List senderPub;
  final int kind;
  final Uint8List plaintext;

  const OpenedEnvelope({
    required this.senderPub,
    required this.kind,
    required this.plaintext,
  });
}

/// Sotto PC3 Protocol Engine — 100% byte-for-byte compatible with Android Pc3Engine.kt & Windows Pc3Engine.cs.
class Pc3Engine {
  static const int magic = 0xC3;
  static const int cardVer = 0x02;
  static final Uint8List _adEnv = Uint8List.fromList(utf8.encode('PC3-OBS-ENV'));
  static final Uint8List _adCall = Uint8List.fromList(utf8.encode('PC3-OBS-CALL'));
  static final Uint8List _infoRoot = Uint8List.fromList(utf8.encode('PC3 root'));
  static final Uint8List _infoMsg = Uint8List.fromList(utf8.encode('PC3 msg'));
  static final Uint8List _infoCall = Uint8List.fromList(utf8.encode('PC3 call'));
  static final Uint8List _tagSafety = Uint8List.fromList(utf8.encode('PC3-safety'));
  static final Uint8List _tagCard = Uint8List.fromList(utf8.encode('PC3-card'));

  static String toHex(Uint8List b) => CryptoPrimitives.toHex(b);
  static Uint8List fromHex(String s) => CryptoPrimitives.fromHex(s);

  static Identity createIdentity(String name) {
    final (priv, pub) = X25519.generateKeyPair();
    final trimmed = name.trim();
    return Identity(
      privKey: priv,
      pubKey: pub,
      displayName: trimmed.isEmpty ? 'کاربر سوتو' : trimmed,
    )..ensurePqKeys();
  }

  static const List<String> safetyWords = [
    'آسمان','ستاره','مهتاب','خورشید','باران','نسیم','دریا','ساحل','جنگل','کوهستان',
    'چشمه','رودخانه','آبشار','دشت','صحرا','باغچه','شکوفه','لاله','نرگس','یاسمن',
    'سرو','صنوبر','چنار','بید','انار','بادام','پسته','زیتون','زعفران','گلاب',
    'پروانه','کبوتر','پرستو','بلبل','آهو','گوزن','عقاب','قو','ماهی','مرجان',
    'سپیده','سحرگاه','بامداد','نیمروز','عصر','غروب','شفق','شبنم','مه','ابری',
    'بهار','تابستان','پاییز','زمستان','فروردین','اردیبهشت','خرداد','تیر','مرداد','شهریور',
    'مهر','آبان','آذر','دی','بهمن','اسفند','شنبه','یکشنبه','دوشنبه','آدینه',
    'کوچه','خیابان','میدان','ایوان','حیاط','پنجره','دروازه','طاق','گنبد','مناره',
    'کاشی','فیروزه','لاجورد','زمرد','یاقوت','الماس','مروارید','عقیق','کهربا','صدف',
    'آینه','شمعدان','فانوس','چراغ','قالی','ابریشم','مخمل','حریر','دیبا','اطلس',
    'دفتر','قلم','مرکب','کاغذ','نامه','کتاب','دیوان','غزل','قصیده','رباعی',
    'ترانه','آواز','نغمه','ملودی','تار','سهتار','سنتور','کمانچه','نی','دف',
    'تنبک','عود','قانون','چنگ','رباب','آهنگ','ضرب','سکوت','پژواک','صدا',
    'لبخند','امید','آرامش','مهربانی','صداقت','وفاداری','شجاعت','حکمت','دانش','هنر',
    'خیال','رویا','خاطره','قصه','افسانه','حکایت','سفر','جاده','کاروان','منزل',
    'چای','قهوه','شربت','عسل','خرما','انجیر','توت','گیلاس','آلبالو','سیب',
    'گلابی','هلو','زردآلو','نارنگی','پرتقال','لیمو','خربزه','هندوانه','انگور','گردو',
    'فندق','دارچین','هل','میخک','نعناع','ریحان','آویشن','بابونه','بنفشه','نیلوفر',
    'ارکیده','مریم','شقایق','اقاقیا','نسترن','ارغوان','پونه','کاسنی','سوسن','سنبل',
    'سفید','نقره','طلا','آبی','سبز','سرخ','نارنجی','زرد','بنفش','نیلی',
    'روشن','شفاف','زلال','نرم','گرم','خنک','تازه','شیرین','خوشبو','دلنشین',
    'آرام','پایدار','ماندگار','استوار','بلند','عمیق','گسترده','سرسبز','خرم','آباد',
    'پاک','ساده','زیبا','نیکو','شایسته','بخشنده','صبور','دانا','بینا','بیدار',
    'هماهنگ','یکدل','همراه','همسفر','دوست','یار','رفیق','آشنا','میهمان','میزبان',
    'پگاه','طلوع','فروغ','تابش','درخشش','پرتو','سایه','نگاه','چشم','جان',
    'دل','روح','نفس','تپش','نبض','گرما',
  ];

  static List<String> computeSafetyWords(Uint8List pubA, Uint8List pubB) {
    final first = CryptoPrimitives.compareBytes(pubA, pubB) <= 0 ? pubA : pubB;
    final second = identical(first, pubA) ? pubB : pubA;
    final hash = CryptoPrimitives.sha256Parts([_tagSafety, first, second]);
    return List<String>.generate(4, (i) => safetyWords[hash[i] & 0xFF]);
  }

  static List<String> computeOwnWords(Uint8List myPub) {
    final hash = CryptoPrimitives.sha256Parts([_tagCard, myPub]);
    return List<String>.generate(4, (i) => safetyWords[hash[i] & 0xFF]);
  }

  static String exportContactCard(Identity id, int port, List<String> endpoints) {
    var nameB = Uint8List.fromList(utf8.encode(id.displayName.trim()));
    if (nameB.length > 60) nameB = Uint8List.sublistView(nameB, 0, 60);
    var epB = Uint8List.fromList(utf8.encode(endpoints.join(',')));
    if (epB.length > 300) epB = Uint8List.sublistView(epB, 0, 300);
    final bodyLen = 1 + 32 + 2 + 1 + nameB.length + 2 + epB.length;
    final raw = Uint8List(bodyLen + 64);
    var p = 0;
    raw[p++] = cardVer;
    raw.setRange(p, p + 32, id.pubKey);
    p += 32;
    raw[p++] = (port >>> 8) & 0xFF;
    raw[p++] = port & 0xFF;
    raw[p++] = nameB.length;
    raw.setRange(p, p + nameB.length, nameB);
    p += nameB.length;
    raw[p++] = (epB.length >>> 8) & 0xFF;
    raw[p++] = epB.length & 0xFF;
    raw.setRange(p, p + epB.length, epB);
    p += epB.length;
    final sig = XEd25519.sign(id.privKey, Uint8List.sublistView(raw, 0, p));
    raw.setRange(p, p + 64, sig);
    return WireCodec.dress(raw);
  }

  static ContactCard importContactCard(String wireText) {
    final raw = WireCodec.undress(wireText);
    if (raw.length < 102 || raw[0] != cardVer) {
      throw const FormatException('Invalid signed contact card');
    }
    final bodyLen = raw.length - 64;
    final body = Uint8List.sublistView(raw, 0, bodyLen);
    final sig = Uint8List.sublistView(raw, bodyLen);
    var p = 1;
    final pub = Uint8List.fromList(Uint8List.sublistView(raw, p, p + 32));
    p += 32;
    if (!XEd25519.verify(pub, body, sig)) {
      throw const FormatException('Contact card cryptographic signature invalid');
    }
    final port = ((raw[p] & 0xFF) << 8) | (raw[p + 1] & 0xFF);
    p += 2;
    final nl = raw[p++] & 0xFF;
    if (p + nl + 2 > bodyLen) {
      throw const FormatException('Malformed contact card name');
    }
    final name = utf8.decode(Uint8List.sublistView(raw, p, p + nl), allowMalformed: true);
    p += nl;
    final el = ((raw[p] & 0xFF) << 8) | (raw[p + 1] & 0xFF);
    p += 2;
    if (p + el > bodyLen) {
      throw const FormatException('Malformed contact card endpoints');
    }
    final eps = utf8
        .decode(Uint8List.sublistView(raw, p, p + el), allowMalformed: true)
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    return ContactCard(pubKey: pub, displayName: name, port: port, endpoints: eps);
  }

  static Uint8List _deriveRootKey(Uint8List myPriv, Uint8List myPub, Uint8List peerPub) {
    final dhStatic = X25519.sharedSecret(myPriv, peerPub);
    final first = CryptoPrimitives.compareBytes(myPub, peerPub) <= 0 ? myPub : peerPub;
    final second = identical(first, myPub) ? peerPub : myPub;
    final salt = CryptoPrimitives.sha256Parts([_tagSafety, first, second]);
    return CryptoPrimitives.hkdfSha256(dhStatic, salt, _infoRoot, 32);
  }

  static String sealForPeer(Identity me, Uint8List peerPub, int kind, Uint8List plaintext, {bool forceCompact = false}) {
    final rootKey = _deriveRootKey(me.privKey, me.pubKey, peerPub);
    final (ephPriv, ephPub) = X25519.generateKeyPair();
    final dhEph = X25519.sharedSecret(ephPriv, peerPub);
    final nonce = CryptoPrimitives.randomBytes(12);
    final ikm = CryptoPrimitives.concat([dhEph, rootKey]);
    final msgKey = CryptoPrimitives.hkdfSha256(ikm, nonce, _infoMsg, 32);
    final aad = CryptoPrimitives.concat([
      _adEnv,
      Uint8List.fromList([kind & 0xFF]),
      me.pubKey,
      ephPub,
    ]);
    final ct = AesGcm.seal(msgKey, nonce, plaintext, aad);
    final env = Uint8List(78 + ct.length);
    env[0] = magic;
    env[1] = kind & 0xFF;
    env.setRange(2, 34, me.pubKey);
    env.setRange(34, 66, ephPub);
    env.setRange(66, 78, nonce);
    env.setRange(78, env.length, ct);
    return WireCodec.dress(env, forceCompact: forceCompact || kind == 3 || env.length > 4500);
  }

  static OpenedEnvelope? openFromWire(Identity me, String wireText) {
    try {
      return openFromRawBytes(me, WireCodec.undress(wireText));
    } catch (_) {
      return null;
    }
  }

  static OpenedEnvelope? openFromRawBytes(Identity me, Uint8List env) {
    try {
      if (env.length < 94 || env[0] != magic) return null;
      final kind = env[1];
      final senderPub = Uint8List.fromList(Uint8List.sublistView(env, 2, 34));
      final ephPub = Uint8List.sublistView(env, 34, 66);
      final nonce = Uint8List.sublistView(env, 66, 78);
      final ct = Uint8List.sublistView(env, 78);
      final rootKey = _deriveRootKey(me.privKey, me.pubKey, senderPub);
      final dhEph = X25519.sharedSecret(me.privKey, ephPub);
      final ikm = CryptoPrimitives.concat([dhEph, rootKey]);
      final msgKey = CryptoPrimitives.hkdfSha256(ikm, nonce, _infoMsg, 32);
      final aad = CryptoPrimitives.concat([
        _adEnv,
        Uint8List.fromList([kind & 0xFF]),
        senderPub,
        ephPub,
      ]);
      final pt = AesGcm.open(msgKey, nonce, ct, aad);
      if (pt == null) return null;
      return OpenedEnvelope(senderPub: senderPub, kind: kind, plaintext: pt);
    } catch (_) {
      return null;
    }
  }

  static Uint8List deriveCallKey(Identity me, Uint8List peerPub, String callId) {
    final root = _deriveRootKey(me.privKey, me.pubKey, peerPub);
    final salt = CryptoPrimitives.sha256(Uint8List.fromList(utf8.encode(callId)));
    return CryptoPrimitives.hkdfSha256(root, salt, _infoCall, 32);
  }

  static Uint8List sealCallFrame(Uint8List callKey, int seq, Uint8List pcm) {
    final nonce = Uint8List(12);
    nonce.setRange(0, 8, CryptoPrimitives.randomBytes(8));
    nonce[8] = (seq >>> 24) & 0xFF;
    nonce[9] = (seq >>> 16) & 0xFF;
    nonce[10] = (seq >>> 8) & 0xFF;
    nonce[11] = seq & 0xFF;
    final aad = CryptoPrimitives.concat([_adCall, Uint8List.sublistView(nonce, 8, 12)]);
    final ct = AesGcm.seal(callKey, nonce, pcm, aad);
    final out = Uint8List(12 + ct.length);
    out.setRange(0, 12, nonce);
    out.setRange(12, out.length, ct);
    return out;
  }

  static Uint8List? openCallFrame(Uint8List callKey, Uint8List frame) {
    if (frame.length < 28) return null;
    final nonce = Uint8List.sublistView(frame, 0, 12);
    final ct = Uint8List.sublistView(frame, 12);
    final aad = CryptoPrimitives.concat([_adCall, Uint8List.sublistView(nonce, 8, 12)]);
    return AesGcm.open(callKey, nonce, ct, aad);
  }
}
