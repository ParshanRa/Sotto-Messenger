package ir.sotto.messenger.crypto

/**
 * Obsidian PC3 Protocol Engine (Kotlin) — 100% byte-for-byte interoperable with Obsidian Windows C#.
 */
data class Identity(
    val privKey: ByteArray,
    val pubKey: ByteArray,
    var displayName: String,
    var pqSeed: ByteArray = ByteArray(0),
    var pqEk: ByteArray = ByteArray(0),
    var pqDk: ByteArray = ByteArray(0)
) {
    fun ensurePqKeys() {
        if (pqSeed.size != MlKem768.SEED_SIZE) pqSeed = MlKem768.generateSeed()
        if (pqEk.size != MlKem768.EK_SIZE || pqDk.size != MlKem768.DK_SIZE) {
            val (ek, dk) = MlKem768.keyGenFromSeed(pqSeed)
            pqEk = ek
            pqDk = dk
        }
    }
}
data class ContactCard(val pubKey: ByteArray, val displayName: String, val port: Int, val endpoints: MutableList<String>)
data class OpenedEnvelope(val senderPub: ByteArray, val kind: Byte, val plaintext: ByteArray)

object Pc3Engine {
    private const val MAGIC: Byte = 0xC3.toByte()
    private const val CARD_VER: Byte = 0x02
    private val AD_ENV = "PC3-OBS-ENV".toByteArray(Charsets.UTF_8)
    private val AD_CALL = "PC3-OBS-CALL".toByteArray(Charsets.UTF_8)
    private val INFO_ROOT = "PC3 root".toByteArray(Charsets.UTF_8)
    private val INFO_MSG = "PC3 msg".toByteArray(Charsets.UTF_8)
    private val INFO_CALL = "PC3 call".toByteArray(Charsets.UTF_8)
    private val TAG_SAFETY = "PC3-safety".toByteArray(Charsets.UTF_8)
    private val TAG_CARD = "PC3-card".toByteArray(Charsets.UTF_8)

    fun createIdentity(name: String): Identity {
        val (priv, pub) = X25519.generateKeyPair()
        return Identity(priv, pub, name.trim().ifEmpty { "کاربر آبسیدین" }).apply { ensurePqKeys() }
    }

    fun toHex(b: ByteArray): String = b.joinToString("") { "%02x".format(it) }
    fun fromHex(s: String): ByteArray {
        if (s.length % 2 != 0) return ByteArray(0)
        return ByteArray(s.length / 2) { i -> s.substring(i * 2, i * 2 + 2).toInt(16).toByte() }
    }

    private fun cmpBytes(a: ByteArray, b: ByteArray): Int {
        val n = minOf(a.size, b.size)
        for (i in 0 until n) {
            val va = a[i].toInt() and 0xFF
            val vb = b[i].toInt() and 0xFF
            if (va != vb) return va - vb
        }
        return a.size - b.size
    }

    private val SAFETY_WORDS = arrayOf(
        "آسمان","ستاره","مهتاب","خورشید","باران","نسیم","دریا","ساحل","جنگل","کوهستان",
        "چشمه","رودخانه","آبشار","دشت","صحرا","باغچه","شکوفه","لاله","نرگس","یاسمن",
        "سرو","صنوبر","چنار","بید","انار","بادام","پسته","زیتون","زعفران","گلاب",
        "پروانه","کبوتر","پرستو","بلبل","آهو","گوزن","عقاب","قو","ماهی","مرجان",
        "سپیده","سحرگاه","بامداد","نیمروز","عصر","غروب","شفق","شبنم","مه","ابری",
        "بهار","تابستان","پاییز","زمستان","فروردین","اردیبهشت","خرداد","تیر","مرداد","شهریور",
        "مهر","آبان","آذر","دی","بهمن","اسفند","شنبه","یکشنبه","دوشنبه","آدینه",
        "کوچه","خیابان","میدان","ایوان","حیاط","پنجره","دروازه","طاق","گنبد","مناره",
        "کاشی","فیروزه","لاجورد","زمرد","یاقوت","الماس","مروارید","عقیق","کهربا","صدف",
        "آینه","شمعدان","فانوس","چراغ","قالی","ابریشم","مخمل","حریر","دیبا","اطلس",
        "دفتر","قلم","مرکب","کاغذ","نامه","کتاب","دیوان","غزل","قصیده","رباعی",
        "ترانه","آواز","نغمه","ملودی","تار","سهتار","سنتور","کمانچه","نی","دف",
        "تنبک","عود","قانون","چنگ","رباب","آهنگ","ضرب","سکوت","پژواک","صدا",
        "لبخند","امید","آرامش","مهربانی","صداقت","وفاداری","شجاعت","حکمت","دانش","هنر",
        "خیال","رویا","خاطره","قصه","افسانه","حکایت","سفر","جاده","کاروان","منزل",
        "چای","قهوه","شربت","عسل","خرما","انجیر","توت","گیلاس","آلبالو","سیب",
        "گلابی","هلو","زردآلو","نارنگی","پرتقال","لیمو","خربزه","هندوانه","انگور","گردو",
        "فندق","دارچین","هل","میخک","نعناع","ریحان","آویشن","بابونه","بنفشه","نیلوفر",
        "ارکیده","مریم","شقایق","اقاقیا","نسترن","ارغوان","پونه","کاسنی","سوسن","سنبل",
        "سفید","نقره","طلا","آبی","سبز","سرخ","نارنجی","زرد","بنفش","نیلی",
        "روشن","شفاف","زلال","نرم","گرم","خنک","تازه","شیرین","خوشبو","دلنشین",
        "آرام","پایدار","ماندگار","استوار","بلند","عمیق","گسترده","سرسبز","خرم","آباد",
        "پاک","ساده","زیبا","نیکو","شایسته","بخشنده","صبور","دانا","بینا","بیدار",
        "هماهنگ","یکدل","همراه","همسفر","دوست","یار","رفیق","آشنا","میهمان","میزبان",
        "پگاه","طلوع","فروغ","تابش","درخشش","پرتو","سایه","نگاه","چشم","جان",
        "دل","روح","نفس","تپش","نبض","گرما"
    )

    fun computeSafetyWords(pubA: ByteArray, pubB: ByteArray): List<String> {
        val (first, second) = if (cmpBytes(pubA, pubB) <= 0) Pair(pubA, pubB) else Pair(pubB, pubA)
        val hash = AesGcm.sha256(TAG_SAFETY, first, second)
        return List(4) { SAFETY_WORDS[hash[it].toInt() and 0xFF] }
    }

    fun computeOwnWords(myPub: ByteArray): List<String> {
        val hash = AesGcm.sha256(TAG_CARD, myPub)
        return List(4) { SAFETY_WORDS[hash[it].toInt() and 0xFF] }
    }

    fun exportContactCard(id: Identity, port: Int, endpoints: List<String>): String {
        val nameB = id.displayName.trim().toByteArray(Charsets.UTF_8).let { if (it.size > 60) it.copyOf(60) else it }
        val epB = endpoints.joinToString(",").toByteArray(Charsets.UTF_8).let { if (it.size > 300) it.copyOf(300) else it }
        val bodyLen = 1 + 32 + 2 + 1 + nameB.size + 2 + epB.size
        val raw = ByteArray(bodyLen + 64)
        var p = 0
        raw[p++] = CARD_VER
        System.arraycopy(id.pubKey, 0, raw, p, 32); p += 32
        raw[p++] = ((port shr 8) and 255).toByte()
        raw[p++] = (port and 255).toByte()
        raw[p++] = nameB.size.toByte()
        System.arraycopy(nameB, 0, raw, p, nameB.size); p += nameB.size
        raw[p++] = ((epB.size shr 8) and 255).toByte()
        raw[p++] = (epB.size and 255).toByte()
        System.arraycopy(epB, 0, raw, p, epB.size); p += epB.size
        val sig = XEd25519.sign(id.privKey, raw.copyOf(p))
        System.arraycopy(sig, 0, raw, p, 64)
        return WireCodec.dress(raw)
    }

    fun importContactCard(poemText: String): ContactCard {
        val raw = WireCodec.undress(poemText)
        if (raw.size < 102 || raw[0] != CARD_VER) throw IllegalArgumentException("کارت معرفی امضاشده معتبر نیست")
        val bodyLen = raw.size - 64
        val body = raw.copyOf(bodyLen)
        val sig = raw.copyOfRange(bodyLen, raw.size)
        var p = 1
        val pub = raw.copyOfRange(p, p + 32); p += 32
        if (!XEd25519.verify(pub, body, sig)) throw IllegalArgumentException("امضای رمزنگاری کارت تماس نامعتبر است")
        val port = ((raw[p].toInt() and 0xFF) shl 8) or (raw[p + 1].toInt() and 0xFF); p += 2
        val nl = raw[p++].toInt() and 0xFF
        val name = String(raw, p, nl, Charsets.UTF_8); p += nl
        val el = ((raw[p].toInt() and 0xFF) shl 8) or (raw[p + 1].toInt() and 0xFF); p += 2
        val eps = String(raw, p, el, Charsets.UTF_8).split(",").map { it.trim() }.filter { it.isNotEmpty() }.toMutableList()
        return ContactCard(pub, name, port, eps)
    }

    private fun deriveRootKey(myPriv: ByteArray, myPub: ByteArray, peerPub: ByteArray): ByteArray {
        val dhStatic = X25519.sharedSecret(myPriv, peerPub)
        val (first, second) = if (cmpBytes(myPub, peerPub) <= 0) Pair(myPub, peerPub) else Pair(peerPub, myPub)
        val salt = AesGcm.sha256(TAG_SAFETY, first, second)
        return AesGcm.hkdfSha256(dhStatic, salt, INFO_ROOT, 32)
    }

    fun sealForPeer(me: Identity, peerPub: ByteArray, kind: Byte, plaintext: ByteArray): String {
        val rootKey = deriveRootKey(me.privKey, me.pubKey, peerPub)
        val (ephPriv, ephPub) = X25519.generateKeyPair()
        val dhEph = X25519.sharedSecret(ephPriv, peerPub)
        val nonce = AesGcm.randomBytes(12)
        val ikm = ByteArray(64).apply {
            System.arraycopy(dhEph, 0, this, 0, 32)
            System.arraycopy(rootKey, 0, this, 32, 32)
        }
        val msgKey = AesGcm.hkdfSha256(ikm, nonce, INFO_MSG, 32)
        val aad = ByteArray(AD_ENV.size + 1 + 64).apply {
            System.arraycopy(AD_ENV, 0, this, 0, AD_ENV.size)
            this[AD_ENV.size] = kind
            System.arraycopy(me.pubKey, 0, this, AD_ENV.size + 1, 32)
            System.arraycopy(ephPub, 0, this, AD_ENV.size + 33, 32)
        }
        val ct = AesGcm.seal(msgKey, nonce, plaintext, aad)
        val env = ByteArray(78 + ct.size)
        env[0] = MAGIC
        env[1] = kind
        System.arraycopy(me.pubKey, 0, env, 2, 32)
        System.arraycopy(ephPub, 0, env, 34, 32)
        System.arraycopy(nonce, 0, env, 66, 12)
        System.arraycopy(ct, 0, env, 78, ct.size)
        return if (kind == 3.toByte() || env.size > 4500) Pc4Engine.encodeCompactLatin(env) else WireCodec.dress(env)
    }

    fun openFromWire(me: Identity, wireText: String): OpenedEnvelope? {
        return openFromRawBytes(me, Pc4Engine.decodeWireBytes(wireText))
    }

    fun openFromRawBytes(me: Identity, env: ByteArray): OpenedEnvelope? {
        return try {
            if (env.size < 94 || env[0] != MAGIC) return null
            val kind = env[1]
            val senderPub = env.copyOfRange(2, 34)
            val ephPub = env.copyOfRange(34, 66)
            val nonce = env.copyOfRange(66, 78)
            val ct = env.copyOfRange(78, env.size)
            val rootKey = deriveRootKey(me.privKey, me.pubKey, senderPub)
            val dhEph = X25519.sharedSecret(me.privKey, ephPub)
            val ikm = ByteArray(64).apply {
                System.arraycopy(dhEph, 0, this, 0, 32)
                System.arraycopy(rootKey, 0, this, 32, 32)
            }
            val msgKey = AesGcm.hkdfSha256(ikm, nonce, INFO_MSG, 32)
            val aad = ByteArray(AD_ENV.size + 1 + 64).apply {
                System.arraycopy(AD_ENV, 0, this, 0, AD_ENV.size)
                this[AD_ENV.size] = kind
                System.arraycopy(senderPub, 0, this, AD_ENV.size + 1, 32)
                System.arraycopy(ephPub, 0, this, AD_ENV.size + 33, 32)
            }
            val pt = AesGcm.open(msgKey, nonce, ct, aad) ?: return null
            OpenedEnvelope(senderPub, kind, pt)
        } catch (_: Exception) {
            null
        }
    }

    fun deriveCallKey(me: Identity, peerPub: ByteArray, callId: String): ByteArray {
        val root = deriveRootKey(me.privKey, me.pubKey, peerPub)
        val salt = AesGcm.sha256(callId.toByteArray(Charsets.UTF_8))
        return AesGcm.hkdfSha256(root, salt, INFO_CALL, 32)
    }

    fun sealCallFrame(callKey: ByteArray, seq: Int, pcm: ByteArray): ByteArray {
        val nonce = ByteArray(12)
        System.arraycopy(AesGcm.randomBytes(8), 0, nonce, 0, 8)
        nonce[8] = (seq ushr 24).toByte()
        nonce[9] = (seq ushr 16).toByte()
        nonce[10] = (seq ushr 8).toByte()
        nonce[11] = (seq and 255).toByte()
        val aad = ByteArray(AD_CALL.size + 4)
        System.arraycopy(AD_CALL, 0, aad, 0, AD_CALL.size)
        System.arraycopy(nonce, 8, aad, AD_CALL.size, 4)
        val ct = AesGcm.seal(callKey, nonce, pcm, aad)
        return ByteArray(12 + ct.size).apply {
            System.arraycopy(nonce, 0, this, 0, 12)
            System.arraycopy(ct, 0, this, 12, ct.size)
        }
    }

    fun openCallFrame(callKey: ByteArray, frame: ByteArray): ByteArray? {
        if (frame.size < 28) return null
        val nonce = frame.copyOfRange(0, 12)
        val ct = frame.copyOfRange(12, frame.size)
        val aad = ByteArray(AD_CALL.size + 4)
        System.arraycopy(AD_CALL, 0, aad, 0, AD_CALL.size)
        System.arraycopy(nonce, 8, aad, AD_CALL.size, 4)
        return AesGcm.open(callKey, nonce, ct, aad)
    }
}
