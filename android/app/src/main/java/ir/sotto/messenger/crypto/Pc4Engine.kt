package ir.sotto.messenger.crypto

import org.json.JSONArray
import org.json.JSONObject

data class Pc4DhEntry(
    val tag: String,
    val privHex: String,
    val pubHex: String,
    val baseRkHex: String,
    val pqSsHex: String
)

data class Pc4RecvChain(
    val peerDhHex: String,
    var ckHex: String = "",
    var nextN: Int = 0,
    var rkHex: String = "",
    var pqSsHex: String = "",
    val skipped: MutableMap<String, String> = HashMap()
)

class Pc4SessionState(
    var peerPqEkHex: String = "",
    var pqSecretHex: String = "",
    var pqEpoch: Long = 0L,
    var callPqSecretHex: String = "",
    var callPqEpoch: Long = 0L,
    var msgsSincePq: Int = 0,
    var sendDhPubHex: String = "",
    var sendRefTagHex: String = "0000000000000000",
    var sendCkHex: String = "",
    var sendN: Int = 0,
    var activePeerDhHex: String = "",
    var activeRkHex: String = "",
    var needDhRatchetOnSend: Boolean = false,
    var peerConfirmedPc4: Boolean = false,
    val myDhRing: MutableList<Pc4DhEntry> = ArrayList(),
    val recvChains: MutableList<Pc4RecvChain> = ArrayList(),
    val seenNonces: MutableList<String> = ArrayList()
) {
    val hasPeerPqEk: Boolean get() = peerPqEkHex.length == MlKem768.EK_SIZE * 2
    val isPostQuantumActive: Boolean get() = pqSecretHex.length == 64

    fun toJson(): JSONObject {
        val o = JSONObject()
        o.put("peerPqEk", peerPqEkHex)
        o.put("pqSec", pqSecretHex)
        o.put("pqEp", pqEpoch)
        o.put("cPqSec", callPqSecretHex)
        o.put("cPqEp", callPqEpoch)
        o.put("msPq", msgsSincePq)
        o.put("sDh", sendDhPubHex)
        o.put("sRef", sendRefTagHex)
        o.put("sCk", sendCkHex)
        o.put("sN", sendN)
        o.put("aPeerDh", activePeerDhHex)
        o.put("aRk", activeRkHex)
        o.put("needDh", needDhRatchetOnSend)
        o.put("pConfPc4", peerConfirmedPc4)

        val dhArr = JSONArray()
        for (e in myDhRing) {
            dhArr.put(JSONObject().put("t", e.tag).put("pr", e.privHex).put("pu", e.pubHex).put("rk", e.baseRkHex).put("pq", e.pqSsHex))
        }
        o.put("myDh", dhArr)

        val rcArr = JSONArray()
        for (c in recvChains) {
            val sk = JSONObject()
            for ((k, v) in c.skipped) sk.put(k, v)
            rcArr.put(JSONObject().put("dh", c.peerDhHex).put("ck", c.ckHex).put("n", c.nextN).put("rk", c.rkHex).put("pq", c.pqSsHex).put("sk", sk))
        }
        o.put("rc", rcArr)

        val snArr = JSONArray()
        for (n in seenNonces) snArr.put(n)
        o.put("sn", snArr)
        return o
    }

    companion object {
        fun fromJson(o: JSONObject?): Pc4SessionState {
            val s = Pc4SessionState()
            if (o == null) return s
            s.peerPqEkHex = o.optString("peerPqEk", "")
            s.pqSecretHex = o.optString("pqSec", "")
            s.pqEpoch = o.optLong("pqEp", 0L)
            s.callPqSecretHex = o.optString("cPqSec", "")
            s.callPqEpoch = o.optLong("cPqEp", 0L)
            s.msgsSincePq = o.optInt("msPq", 0)
            s.sendDhPubHex = o.optString("sDh", "")
            s.sendRefTagHex = o.optString("sRef", "0000000000000000")
            s.sendCkHex = o.optString("sCk", "")
            s.sendN = o.optInt("sN", 0)
            s.activePeerDhHex = o.optString("aPeerDh", "")
            s.activeRkHex = o.optString("aRk", "")
            s.needDhRatchetOnSend = o.optBoolean("needDh", false)
            s.peerConfirmedPc4 = o.optBoolean("pConfPc4", false)
            o.optJSONArray("myDh")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val x = arr.optJSONObject(i) ?: continue
                    s.myDhRing.add(Pc4DhEntry(x.optString("t"), x.optString("pr"), x.optString("pu"), x.optString("rk"), x.optString("pq")))
                }
            }
            o.optJSONArray("rc")?.let { arr ->
                for (i in 0 until arr.length()) {
                    val x = arr.optJSONObject(i) ?: continue
                    val sk = HashMap<String, String>()
                    x.optJSONObject("sk")?.let { so ->
                        val keys = so.keys()
                        while (keys.hasNext()) { val k = keys.next(); sk[k] = so.optString(k, "") }
                    }
                    s.recvChains.add(Pc4RecvChain(x.optString("dh"), x.optString("ck"), x.optInt("n", 0), x.optString("rk"), x.optString("pq"), sk))
                }
            }
            o.optJSONArray("sn")?.let { arr ->
                for (i in 0 until arr.length()) s.seenNonces.add(arr.optString(i, ""))
            }
            return s
        }
    }
}

data class Pc4OpenResult(
    val ok: Boolean = false,
    val usedPc4: Boolean = false,
    val isReplay: Boolean = false,
    val needPqSync: Boolean = false,
    val senderPub: ByteArray = ByteArray(0),
    val kind: Byte = 0,
    val plaintext: ByteArray = ByteArray(0)
)

class CallReplayGuard {
    private val lock = Any()
    private var init = false
    private var maxSeq = 0L
    private var mask = 0L

    fun reset() = synchronized(lock) { init = false; maxSeq = 0L; mask = 0L }

    fun accept(seqInt: Int): Boolean = synchronized(lock) {
        val seq = seqInt.toLong() and 0xFFFFFFFFL
        if (!init) { init = true; maxSeq = seq; mask = 1L; return true }
        if (seq > maxSeq) {
            val diff = seq - maxSeq
            mask = if (diff >= 64L) 1L else ((mask shl diff.toInt()) or 1L)
            maxSeq = seq
            return true
        }
        val delta = maxSeq - seq
        if (delta >= 64L) return false
        val bit = 1L shl delta.toInt()
        if ((mask and bit) != 0L) return false
        mask = mask or bit
        true
    }
}

/**
 * Obsidian PC4 Post-Quantum Hybrid Protocol Engine (Kotlin):
 * - NIST FIPS 203 ML-KEM-768 + X25519 Hybrid Key Agreement
 * - Signal-style Double Ratchet + Apple PQ3-style periodic ML-KEM-768 Re-Encapsulation (every 20 msgs)
 * - Sliding-Window Replay Guard
 * - 100% byte-for-byte compatible with Windows Pc4Engine.cs.
 */
object Pc4Engine {
    const val MAGIC_PC4: Byte = 0xC4.toByte()
    const val FLAG_HAS_PQ_CT: Int = 0x01
    const val FLAG_HAS_RATCHET: Int = 0x02
    const val PQ_REKEY_INTERVAL: Int = 20
    private const val MAX_SKIP = 64
    private const val MAX_RING = 6
    private const val MAX_SEEN_NONCES = 256
    private const val HEADER_BASE_LEN = 95

    private val AD_PC4_ENV = "PC4-OBS-ENV".toByteArray(Charsets.UTF_8)
    private val TAG_EPOCH = "PC4-EPOCH-V1".toByteArray(Charsets.UTF_8)
    private val INFO_EPOCH_RK = "PC4-EPOCH-RK".toByteArray(Charsets.UTF_8)
    private val INFO_RK_STEP = "PC4-RK-V1".toByteArray(Charsets.UTF_8)
    private val TAG_CALL = "PC4-CALL-V1".toByteArray(Charsets.UTF_8)
    private val INFO_CALL = "PC4 call".toByteArray(Charsets.UTF_8)
    private val ONE_BYTE = byteArrayOf(0x01)
    private val TWO_BYTE = byteArrayOf(0x02)

    private fun cmpBytes(a: ByteArray, b: ByteArray): Int {
        val n = minOf(a.size, b.size)
        for (i in 0 until n) {
            val va = a[i].toInt() and 0xFF
            val vb = b[i].toInt() and 0xFF
            if (va != vb) return va - vb
        }
        return a.size - b.size
    }

    private fun uint32Be(v: Long): ByteArray = byteArrayOf(
        ((v ushr 24) and 255L).toByte(),
        ((v ushr 16) and 255L).toByte(),
        ((v ushr 8) and 255L).toByte(),
        (v and 255L).toByte()
    )

    private fun readUint32Be(b: ByteArray, off: Int): Long =
        ((b[off].toLong() and 0xFFL) shl 24) or
        ((b[off + 1].toLong() and 0xFFL) shl 16) or
        ((b[off + 2].toLong() and 0xFFL) shl 8) or
        (b[off + 3].toLong() and 0xFFL)

    private fun concat(vararg parts: ByteArray): ByteArray {
        var len = 0
        for (p in parts) len += p.size
        val res = ByteArray(len)
        var off = 0
        for (p in parts) {
            if (p.isNotEmpty()) { System.arraycopy(p, 0, res, off, p.size); off += p.size }
        }
        return res
    }

    private fun kdfRoot(rk32: ByteArray, dhOut32: ByteArray, pqSs32: ByteArray?): Pair<ByteArray, ByteArray> {
        val ikm = if (pqSs32 != null && pqSs32.size == 32) concat(dhOut32, pqSs32) else dhOut32
        val out64 = AesGcm.hkdfSha256(ikm, rk32, INFO_RK_STEP, 64)
        return Pair(out64.copyOfRange(0, 32), out64.copyOfRange(32, 64))
    }

    private fun kdfChain(ck32: ByteArray): Pair<ByteArray, ByteArray> {
        val msgKey = AesGcm.hmacSha256(ck32, ONE_BYTE)
        val nextCk = AesGcm.hmacSha256(ck32, TWO_BYTE)
        return Pair(nextCk, msgKey)
    }

    private fun deriveEpochSeed(myPub: ByteArray, peerPub: ByteArray, dhStatic: ByteArray, dhEph: ByteArray, pqSs: ByteArray, pqEpoch: Long): ByteArray {
        val (first, second) = if (cmpBytes(myPub, peerPub) <= 0) Pair(myPub, peerPub) else Pair(peerPub, myPub)
        val salt = Sha3.sha3_256(TAG_EPOCH, first, second, uint32Be(pqEpoch))
        return AesGcm.hkdfSha256(concat(dhStatic, dhEph, pqSs), salt, INFO_EPOCH_RK, 32)
    }

    fun setPeerPqEk(state: Pc4SessionState?, peerPqEk: ByteArray?): Boolean {
        if (state == null || peerPqEk == null || !MlKem768.validateEk(peerPqEk)) return false
        val hex = Pc3Engine.toHex(peerPqEk)
        if (state.peerPqEkHex.equals(hex, ignoreCase = true)) return false
        state.peerPqEkHex = hex
        state.sendDhPubHex = ""
        state.sendCkHex = ""
        return true
    }

    fun pqKeyFingerprint(pqEk: ByteArray?): String {
        if (pqEk == null || pqEk.size != MlKem768.EK_SIZE) return ""
        return Pc3Engine.toHex(Sha3.sha3_256(pqEk)).take(12).uppercase()
    }

    fun sealForPeerSmart(me: Identity, peerPub: ByteArray, state: Pc4SessionState?, kind: Byte, plaintext: ByteArray, forcePqRekey: Boolean = false): String {
        if (state == null || !state.hasPeerPqEk)
            return Pc3Engine.sealForPeer(me, peerPub, kind, plaintext)

        me.ensurePqKeys()
        synchronized(state) {
            val needPqEpoch = forcePqRekey ||
                state.sendDhPubHex.isEmpty() ||
                state.sendCkHex.isEmpty() ||
                !state.isPostQuantumActive ||
                state.msgsSincePq >= PQ_REKEY_INTERVAL

            var flags = FLAG_HAS_RATCHET
            var pqCt: ByteArray? = null
            val dhPub: ByteArray
            val refTag8: ByteArray
            val epoch: Long
            val msgNum: Int
            val msgKey: ByteArray

            if (needPqEpoch) {
                val peerEk = Pc3Engine.fromHex(state.peerPqEkHex)
                val enc = MlKem768.encaps(peerEk) ?: return Pc3Engine.sealForPeer(me, peerPub, kind, plaintext)
                val pqSs = enc.first
                pqCt = enc.second

                flags = flags or FLAG_HAS_PQ_CT
                state.pqEpoch = (state.pqEpoch + 1L) and 0xFFFFFFFFL
                epoch = state.pqEpoch
                state.pqSecretHex = Pc3Engine.toHex(pqSs)
                updateCallPqSecret(state, epoch, pqSs, me.pubKey, peerPub)
                state.msgsSincePq = 0

                val (newDhPriv, newDhPub) = X25519.generateKeyPair()
                val dhStatic = X25519.sharedSecret(me.privKey, peerPub)
                val dhEph = X25519.sharedSecret(newDhPriv, peerPub)
                val epochSeed = deriveEpochSeed(me.pubKey, peerPub, dhStatic, dhEph, pqSs, epoch)
                val (newRk, sendCk) = kdfRoot(epochSeed, dhEph, pqSs)

                addMyDhEntry(state, newDhPriv, newDhPub, newRk, pqSs)
                state.sendDhPubHex = Pc3Engine.toHex(newDhPub)
                state.sendRefTagHex = "0000000000000000"
                state.needDhRatchetOnSend = false

                val (nextCk, mk) = kdfChain(sendCk)
                state.sendCkHex = Pc3Engine.toHex(nextCk)
                msgNum = 0
                state.sendN = 1
                state.msgsSincePq = 1
                msgKey = mk
                dhPub = newDhPub
                refTag8 = ByteArray(8)
            } else if (state.needDhRatchetOnSend && state.activePeerDhHex.length == 64 && state.activeRkHex.length == 64) {
                val peerDh = Pc3Engine.fromHex(state.activePeerDhHex)
                val baseRk = Pc3Engine.fromHex(state.activeRkHex)
                val pqSs = Pc3Engine.fromHex(state.pqSecretHex)
                val (newDhPriv, newDhPub) = X25519.generateKeyPair()
                val dhOut = X25519.sharedSecret(newDhPriv, peerDh)
                val (newRk, sendCk) = kdfRoot(baseRk, dhOut, pqSs)

                addMyDhEntry(state, newDhPriv, newDhPub, newRk, pqSs)
                state.sendDhPubHex = Pc3Engine.toHex(newDhPub)
                refTag8 = peerDh.copyOf(8)
                state.sendRefTagHex = Pc3Engine.toHex(refTag8)
                state.needDhRatchetOnSend = false

                val (nextCk, mk) = kdfChain(sendCk)
                state.sendCkHex = Pc3Engine.toHex(nextCk)
                msgNum = 0
                state.sendN = 1
                state.msgsSincePq++
                msgKey = mk
                dhPub = newDhPub
                epoch = state.pqEpoch
            } else {
                val (nextCk, mk) = kdfChain(Pc3Engine.fromHex(state.sendCkHex))
                state.sendCkHex = Pc3Engine.toHex(nextCk)
                msgNum = state.sendN
                state.sendN = msgNum + 1
                state.msgsSincePq++
                msgKey = mk
                dhPub = Pc3Engine.fromHex(state.sendDhPubHex)
                refTag8 = Pc3Engine.fromHex(state.sendRefTagHex).let { if (it.size == 8) it else ByteArray(8) }
                epoch = state.pqEpoch
            }

            val nonce = AesGcm.randomBytes(12)
            val hdrLen = HEADER_BASE_LEN + (if (pqCt != null) MlKem768.CT_SIZE else 0)
            val header = ByteArray(hdrLen)
            var p = 0
            header[p++] = MAGIC_PC4
            header[p++] = flags.toByte()
            header[p++] = kind
            System.arraycopy(me.pubKey, 0, header, p, 32); p += 32
            System.arraycopy(dhPub, 0, header, p, 32); p += 32
            System.arraycopy(refTag8, 0, header, p, 8); p += 8
            System.arraycopy(uint32Be(epoch), 0, header, p, 4); p += 4
            System.arraycopy(uint32Be(msgNum.toLong()), 0, header, p, 4); p += 4
            System.arraycopy(nonce, 0, header, p, 12); p += 12
            if (pqCt != null) System.arraycopy(pqCt, 0, header, p, MlKem768.CT_SIZE)

            val aad = concat(AD_PC4_ENV, header)
            val ct = AesGcm.seal(msgKey, nonce, plaintext, aad)
            val env = concat(header, ct)
            return if (kind == 3.toByte() || env.size > 4500) encodeCompactLatin(env) else WireCodec.dress(env)
        }
    }

    fun encodeCompactLatin(env: ByteArray): String {
        val b64 = android.util.Base64.encodeToString(env, android.util.Base64.NO_WRAP)
            .replace('+', '-').replace('/', '_').trimEnd('=')
        return "~L4:$b64"
    }

    fun decodeWireBytes(wireText: String): ByteArray {
        val t = wireText.trim()
        if (t.startsWith("~L4:")) {
            var b64 = t.substring(4).replace('-', '+').replace('_', '/')
            when (b64.length % 4) {
                2 -> b64 += "=="
                3 -> b64 += "="
            }
            return try { android.util.Base64.decode(b64, android.util.Base64.DEFAULT) } catch (_: Exception) { ByteArray(0) }
        }
        return WireCodec.undress(t)
    }

    fun openFromWireSmart(me: Identity, wireText: String, getStateForSender: (String) -> Pc4SessionState?): Pc4OpenResult {
        return try {
            val env = decodeWireBytes(wireText)
            if (env.size < 4) return Pc4OpenResult()

            if (env[0] == 0xC3.toByte()) {
                val opened = Pc3Engine.openFromRawBytes(me, env) ?: return Pc4OpenResult()
                return Pc4OpenResult(ok = true, usedPc4 = false, senderPub = opened.senderPub, kind = opened.kind, plaintext = opened.plaintext)
            }

            if (env[0] != MAGIC_PC4 || env.size < HEADER_BASE_LEN + 16) return Pc4OpenResult()
            me.ensurePqKeys()

            val flags = env[1].toInt() and 0xFF
            val kind = env[2]
            val hasPqCt = (flags and FLAG_HAS_PQ_CT) != 0
            val hdrLen = HEADER_BASE_LEN + (if (hasPqCt) MlKem768.CT_SIZE else 0)
            if (env.size < hdrLen + 16) return Pc4OpenResult()

            val senderPub = env.copyOfRange(3, 35)
            val dhPub = env.copyOfRange(35, 67)
            val refTag8 = env.copyOfRange(67, 75)
            val pqEpoch = readUint32Be(env, 75)
            val msgNum = readUint32Be(env, 79).toInt()
            val nonce = env.copyOfRange(83, 95)
            val pqCt = if (hasPqCt) env.copyOfRange(HEADER_BASE_LEN, hdrLen) else null
            val header = env.copyOfRange(0, hdrLen)
            val ct = env.copyOfRange(hdrLen, env.size)

            val sid = Pc3Engine.toHex(senderPub)
            val state = getStateForSender(sid) ?: Pc4SessionState()
            val dhPubHex = Pc3Engine.toHex(dhPub)
            val refTagHex = Pc3Engine.toHex(refTag8)
            val nonceHex = Pc3Engine.toHex(nonce)

            synchronized(state) {
                if (state.seenNonces.contains(nonceHex)) {
                    return Pc4OpenResult(isReplay = true, senderPub = senderPub)
                }

                var existingChain = state.recvChains.lastOrNull { it.peerDhHex.equals(dhPubHex, ignoreCase = true) }
                var candCk: ByteArray
                var candNextN: Int
                val candRk: ByteArray
                val candPqSs: ByteArray
                val candSkipped: MutableMap<String, String>
                var usedSkipped = false
                var msgKey: ByteArray? = null

                if (existingChain != null) {
                    candCk = Pc3Engine.fromHex(existingChain.ckHex)
                    candNextN = existingChain.nextN
                    candRk = Pc3Engine.fromHex(existingChain.rkHex)
                    candPqSs = Pc3Engine.fromHex(existingChain.pqSsHex)
                    candSkipped = HashMap(existingChain.skipped)
                    val skHex = candSkipped.remove(msgNum.toString())
                    if (skHex != null) {
                        msgKey = Pc3Engine.fromHex(skHex)
                        usedSkipped = true
                    }
                } else if (hasPqCt && pqCt != null) {
                    candPqSs = MlKem768.decaps(me.pqDk, pqCt)
                    val dhStatic = X25519.sharedSecret(me.privKey, senderPub)
                    val dhEph = X25519.sharedSecret(me.privKey, dhPub)
                    val epochSeed = deriveEpochSeed(me.pubKey, senderPub, dhStatic, dhEph, candPqSs, pqEpoch)
                    val (rk, ck) = kdfRoot(epochSeed, dhEph, candPqSs)
                    candRk = rk; candCk = ck; candNextN = 0; candSkipped = HashMap()
                } else {
                    val myDh = state.myDhRing.lastOrNull { it.tag.equals(refTagHex, ignoreCase = true) }
                        ?: return Pc4OpenResult(needPqSync = true, senderPub = senderPub)
                    val dhOut = X25519.sharedSecret(Pc3Engine.fromHex(myDh.privHex), dhPub)
                    candPqSs = Pc3Engine.fromHex(myDh.pqSsHex)
                    val (rk, ck) = kdfRoot(Pc3Engine.fromHex(myDh.baseRkHex), dhOut, candPqSs)
                    candRk = rk; candCk = ck; candNextN = 0; candSkipped = HashMap()
                }

                if (!usedSkipped) {
                    if (msgNum < candNextN || msgNum - candNextN > MAX_SKIP) {
                        return Pc4OpenResult(needPqSync = true, senderPub = senderPub)
                    }
                    while (candNextN < msgNum) {
                        val (nxt, skipMk) = kdfChain(candCk)
                        candCk = nxt
                        candSkipped[candNextN.toString()] = Pc3Engine.toHex(skipMk)
                        candNextN++
                    }
                    val (finalNextCk, mk) = kdfChain(candCk)
                    candCk = finalNextCk
                    candNextN = msgNum + 1
                    msgKey = mk
                }

                val pt = AesGcm.open(msgKey!!, nonce, ct, concat(AD_PC4_ENV, header)) ?: return Pc4OpenResult()

                if (existingChain == null) {
                    existingChain = Pc4RecvChain(peerDhHex = dhPubHex)
                    state.recvChains.add(existingChain)
                    while (state.recvChains.size > MAX_RING) state.recvChains.removeAt(0)
                }
                existingChain.ckHex = Pc3Engine.toHex(candCk)
                existingChain.nextN = candNextN
                existingChain.rkHex = Pc3Engine.toHex(candRk)
                existingChain.pqSsHex = Pc3Engine.toHex(candPqSs)
                existingChain.skipped.clear()
                existingChain.skipped.putAll(candSkipped)

                if (candPqSs.size == 32) {
                    state.pqSecretHex = Pc3Engine.toHex(candPqSs)
                    if (pqEpoch > state.pqEpoch) state.pqEpoch = pqEpoch
                    updateCallPqSecret(state, pqEpoch, candPqSs, senderPub, me.pubKey)
                }
                state.activePeerDhHex = dhPubHex
                state.activeRkHex = Pc3Engine.toHex(candRk)
                state.needDhRatchetOnSend = true
                state.peerConfirmedPc4 = true

                state.seenNonces.add(nonceHex)
                while (state.seenNonces.size > MAX_SEEN_NONCES) state.seenNonces.removeAt(0)

                Pc4OpenResult(ok = true, usedPc4 = true, senderPub = senderPub, kind = kind, plaintext = pt)
            }
        } catch (_: Exception) {
            Pc4OpenResult()
        }
    }

    private fun updateCallPqSecret(state: Pc4SessionState, epoch: Long, pqSs: ByteArray, encapsPub: ByteArray, otherPub: ByteArray) {
        if (pqSs.size != 32) return
        if (state.callPqSecretHex.isEmpty() || epoch > state.callPqEpoch ||
            (epoch == state.callPqEpoch && cmpBytes(encapsPub, otherPub) < 0)) {
            state.callPqSecretHex = Pc3Engine.toHex(pqSs)
            state.callPqEpoch = epoch
        }
    }

    fun deriveCallKeySmart(me: Identity, peerPub: ByteArray, state: Pc4SessionState?, callId: String): ByteArray {
        if (state == null || !state.isPostQuantumActive)
            return Pc3Engine.deriveCallKey(me, peerPub, callId)
        val secHex = if (state.callPqSecretHex.length == 64) state.callPqSecretHex else state.pqSecretHex
        val dhStatic = X25519.sharedSecret(me.privKey, peerPub)
        val pqSs = Pc3Engine.fromHex(secHex)
        val salt = Sha3.sha3_256(TAG_CALL, callId.toByteArray(Charsets.UTF_8))
        return AesGcm.hkdfSha256(concat(dhStatic, pqSs), salt, INFO_CALL, 32)
    }

    private fun addMyDhEntry(state: Pc4SessionState, priv: ByteArray, pub: ByteArray, rk: ByteArray, pqSs: ByteArray) {
        state.myDhRing.add(
            Pc4DhEntry(
                tag = Pc3Engine.toHex(pub.copyOf(8)),
                privHex = Pc3Engine.toHex(priv),
                pubHex = Pc3Engine.toHex(pub),
                baseRkHex = Pc3Engine.toHex(rk),
                pqSsHex = Pc3Engine.toHex(pqSs)
            )
        )
        while (state.myDhRing.size > MAX_RING) state.myDhRing.removeAt(0)
    }
}
