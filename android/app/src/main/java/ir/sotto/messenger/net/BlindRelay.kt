package ir.sotto.messenger.net

import android.util.Base64
import ir.sotto.messenger.crypto.AesGcm
import ir.sotto.messenger.crypto.Pc3Engine
import org.json.JSONArray
import java.io.BufferedInputStream
import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.OutputStream
import java.math.BigInteger
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URI
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLPeerUnverifiedException
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

/**
 * Zero-Knowledge Decentralized Blind Relay Engine (Pure Kotlin TLS/WSS on TCP 443 — zero third-party HTTP deps!):
 * - Zero Big Tech servers, zero registration, zero VPS purchase required!
 * - ZERO metadata/method leak:
 *   1) Fresh throwaway random secp256k1 BIP-340 Schnorr keypair per event
 *   2) Recipient addressed ONLY by blind SHA-256 tag: SHA256("OBS-MBX-V1:" || peerPub32)
 *   3) Payload is 100% opaque PC3-encrypted Persian Ghazal (kind=1059 standard Gift Wrap)
 * - 100% wire-compatible with Windows BlindRelay.cs.
 */
class BlindRelay {
    companion object {
        val DEFAULT_RELAYS = listOf(
            "wss://nostr.mom",
            "wss://nos.lol",
            "wss://relay.primal.net",
            "wss://relay.snort.social",
            "wss://relay.damus.io"
        )
        private const val RELAY_EVENT_KIND = 1059
        private const val CHUNK_MAX_CHARS = 16000

        fun computeBlindMailboxTag(peerPub32: ByteArray): String {
            if (peerPub32.size != 32) return ""
            val md = MessageDigest.getInstance("SHA-256")
            md.update("OBS-MBX-V1:".toByteArray(Charsets.US_ASCII))
            md.update(peerPub32)
            return Pc3Engine.toHex(md.digest())
        }

        private fun jsonEscape(s: String): String {
            val sb = StringBuilder(s.length + 16)
            for (c in s) {
                when {
                    c == '"' -> sb.append("\\\"")
                    c == '\\' -> sb.append("\\\\")
                    c == '\n' -> sb.append("\\n")
                    c == '\r' -> sb.append("\\r")
                    c == '\t' -> sb.append("\\t")
                    c == '\b' -> sb.append("\\b")
                    c == '\u000C' -> sb.append("\\f")
                    c.code < 0x20 -> sb.append(String.format("\\u%04x", c.code))
                    else -> sb.append(c)
                }
            }
            return sb.toString()
        }

        private fun padContentBucket(content: String): String {
            val buckets = intArrayOf(512, 1024, 2048, 4096, 8192, 16384)
            var target = content.length
            for (b in buckets) { if (content.length <= b) { target = b; break } }
            return if (target <= content.length) content else content + " ".repeat(target - content.length)
        }

        fun buildSignedBlindEvent(blindTagHex64: String, content: String): Pair<String, String> {
            val sk = AesGcm.randomBytes(32)
            val pubX = Secp256k1Schnorr.getPublicKeyX(sk)
            val pubHex = Pc3Engine.toHex(pubX)
            val jBytes = AesGcm.randomBytes(2)
            val jitter = (((jBytes[0].toInt() and 0xFF) shl 8) or (jBytes[1].toInt() and 0xFF)) % 900
            val createdAt = (System.currentTimeMillis() / 1000L) - jitter
            val esc = jsonEscape(padContentBucket(content))

            val canonical = "[0,\"$pubHex\",$createdAt,$RELAY_EVENT_KIND,[[\"p\",\"$blindTagHex64\"]],\"$esc\"]"
            val idBytes = MessageDigest.getInstance("SHA-256").digest(canonical.toByteArray(Charsets.UTF_8))
            val idHex = Pc3Engine.toHex(idBytes)
            val sigHex = Pc3Engine.toHex(Secp256k1Schnorr.signBip340(sk, idBytes))

            val evJson = "[\"EVENT\",{\"id\":\"$idHex\",\"pubkey\":\"$pubHex\",\"created_at\":$createdAt," +
                "\"kind\":$RELAY_EVENT_KIND,\"tags\":[[\"p\",\"$blindTagHex64\"]],\"content\":\"$esc\",\"sig\":\"$sigHex\"}]"
            return Pair(idHex, evJson)
        }
    }

    private class RelaySlot(val url: String) {
        @Volatile var sock: Socket? = null
        @Volatile var out: OutputStream? = null
        val sendLock = Any()
        @Volatile var connected = false
    }

    private class ChunkGroup(val total: Int, val createdMs: Long) {
        val parts = arrayOfNulls<String>(total)
        var received = 0
    }

    private val lock = Any()
    private val chunkLock = Any()
    private val chunks = HashMap<String, ChunkGroup>()
    private val slots = ArrayList<RelaySlot>()
    private val seenEvents = ConcurrentHashMap<String, Byte>()
    private val okWaiters = ConcurrentHashMap<String, CountDownLatch>()

    private val running = AtomicBoolean(false)
    @Volatile var enabled: Boolean = true
    @Volatile var backgroundMode: Boolean = false
    @Volatile private var myMailboxTag: String = ""
    @Volatile private var relayUrls: List<String> = DEFAULT_RELAYS

    val connectedCount: Int
        get() = synchronized(lock) { slots.count { it.connected } }

    val statusSummary: String
        get() {
            if (!enabled) return "غیرفعال"
            val n = connectedCount
            val tot = relayUrls.size
            return if (n > 0) "متصل به $n از $tot رلهٔ غیرمتمرکز کور (TCP 443)"
            else "در حال اتصال به رله‌های غیرمتمرکز ($tot)..."
        }

    var onBlindContentReceived: ((String) -> Unit)? = null
    var onStatusChanged: (() -> Unit)? = null

    fun start(myPub32: ByteArray?, enable: Boolean, customCsv: String) {
        enabled = enable
        if (myPub32 != null && myPub32.size == 32) myMailboxTag = computeBlindMailboxTag(myPub32)
        updateRelayList(customCsv)
        if (!running.compareAndSet(false, true)) return
        if (enabled && myMailboxTag.length == 64) spawnSlots()
    }

    fun reconfigure(myPub32: ByteArray?, enable: Boolean, customCsv: String) {
        if (myPub32 != null && myPub32.size == 32) myMailboxTag = computeBlindMailboxTag(myPub32)
        enabled = enable
        updateRelayList(customCsv)
        closeAllSlots()
        if (!running.get() && enabled && myMailboxTag.length == 64) running.set(true)
        if (running.get() && enabled && myMailboxTag.length == 64) spawnSlots()
        onStatusChanged?.invoke()
    }

    private fun updateRelayList(customCsv: String) {
        val urls = ArrayList<String>()
        if (customCsv.isNotBlank()) {
            for (part in customCsv.split(Regex("[,\\s;]+"))) {
                val u = part.trim()
                if ((u.startsWith("wss://", true) || u.startsWith("ws://", true)) && !urls.contains(u)) urls.add(u)
            }
        }
        for (u in DEFAULT_RELAYS) {
            if (urls.size >= 6) break
            if (!urls.contains(u)) urls.add(u)
        }
        relayUrls = urls
    }

    private fun spawnSlots() {
        synchronized(lock) {
            for ((idx, u) in relayUrls.withIndex()) {
                val slot = RelaySlot(u)
                slots.add(slot)
                Thread({ relayWorkerLoop(slot) }, "obs-relay-$idx").apply { isDaemon = true; start() }
            }
        }
    }

    private fun closeAllSlots() {
        val old = synchronized(lock) { val c = ArrayList(slots); slots.clear(); c }
        for (s in old) {
            s.connected = false
            try { s.sock?.close() } catch (_: Exception) {}
        }
    }

    private fun relayWorkerLoop(slot: RelaySlot) {
        while (running.get() && enabled) {
            val active = synchronized(lock) { slots.contains(slot) }
            if (!active) return

            var sock: Socket? = null
            try {
                val uri = URI(slot.url)
                val isTls = uri.scheme.equals("wss", ignoreCase = true)
                val host = uri.host ?: throw RuntimeException("bad host")
                if (!isTls && host != "127.0.0.1" && !host.equals("localhost", true)) {
                    throw RuntimeException("cleartext ws:// disallowed")
                }
                val port = if (uri.port > 0) uri.port else if (isTls) 443 else 80
                val path = (uri.rawPath?.ifEmpty { "/" } ?: "/") + (if (!uri.rawQuery.isNullOrEmpty()) "?${uri.rawQuery}" else "")

                val rawSock = Socket().apply {
                    tcpNoDelay = true
                    keepAlive = true
                    connect(InetSocketAddress(host, port), 4500)
                }
                sock = if (isTls) {
                    val sf = SSLSocketFactory.getDefault() as SSLSocketFactory
                    (sf.createSocket(rawSock, host, port, true) as SSLSocket).apply {
                        soTimeout = 4500
                        startHandshake()
                        if (!HttpsURLConnection.getDefaultHostnameVerifier().verify(host, session)) {
                            try { close() } catch (_: Exception) {}
                            throw SSLPeerUnverifiedException("TLS hostname mismatch for $host")
                        }
                        soTimeout = 35000
                    }
                } else {
                    rawSock.apply { soTimeout = 35000 }
                }

                val wsKey = Base64.encodeToString(AesGcm.randomBytes(16), Base64.NO_WRAP)
                val req = "GET $path HTTP/1.1\r\n" +
                    "Host: $host\r\n" +
                    "Upgrade: websocket\r\n" +
                    "Connection: Upgrade\r\n" +
                    "Sec-WebSocket-Key: $wsKey\r\n" +
                    "Sec-WebSocket-Version: 13\r\n\r\n"
                val out = sock.getOutputStream()
                out.write(req.toByteArray(Charsets.US_ASCII))
                out.flush()

                val bis = BufferedInputStream(sock.getInputStream(), 16384)
                val hdr = readHttpHeaders(bis)
                if (!hdr.contains("101")) throw RuntimeException("ws upgrade failed")

                slot.sock = sock
                slot.out = out
                slot.connected = true
                onStatusChanged?.invoke()

                val since = System.currentTimeMillis() / 1000L - 7L * 86400L
                val sub = "[\"REQ\",\"s1\",{\"kinds\":[$RELAY_EVENT_KIND],\"#p\":[\"$myMailboxTag\"],\"since\":$since,\"limit\":120}]"
                sendWsFrame(slot, 0x01, sub.toByteArray(Charsets.UTF_8))

                val din = DataInputStream(bis)
                var pingCounter = 0
                while (running.get() && enabled && !sock.isClosed) {
                    val frame = try {
                        readWsFrame(din)
                    } catch (_: java.net.SocketTimeoutException) {
                        // Send WebSocket Ping to keep TLS 443 alive across 4G NAT!
                        if (!sendWsFrame(slot, 0x09, ByteArray(0))) break
                        if (++pingCounter > 10000) pingCounter = 0
                        continue
                    } ?: break

                    when (frame.first) {
                        0x01 -> handleRelayMessage(String(frame.second, Charsets.UTF_8))
                        0x08 -> break
                        0x09 -> sendWsFrame(slot, 0x0A, frame.second) // Pong
                    }
                }
            } catch (_: Exception) {
            } finally {
                val was = slot.connected
                slot.connected = false
                slot.out = null
                try { sock?.close() } catch (_: Exception) {}
                slot.sock = null
                if (was) onStatusChanged?.invoke()
            }

            val waitSec = if (backgroundMode) 20 else 3
            for (i in 0 until waitSec * 5) {
                if (!running.get() || !enabled) return
                try { Thread.sleep(200) } catch (_: Exception) { return }
            }
        }
    }

    private fun readHttpHeaders(bis: BufferedInputStream): String {
        val baos = ByteArrayOutputStream()
        var state = 0
        while (baos.size() < 8192) {
            val b = bis.read()
            if (b < 0) break
            baos.write(b)
            state = when {
                (state == 0 || state == 2) && b == '\r'.code -> state + 1
                (state == 1 || state == 3) && b == '\n'.code -> state + 1
                else -> 0
            }
            if (state == 4) break
        }
        return String(baos.toByteArray(), Charsets.US_ASCII)
    }

    private fun sendWsFrame(slot: RelaySlot, opcode: Int, payload: ByteArray): Boolean {
        val out = slot.out ?: return false
        return try {
            val mask = AesGcm.randomBytes(4)
            val len = payload.size
            val hdr = ByteArrayOutputStream()
            hdr.write(0x80 or (opcode and 0x0F))
            when {
                len < 126 -> hdr.write(0x80 or len)
                len <= 65535 -> {
                    hdr.write(0x80 or 126)
                    hdr.write((len ushr 8) and 255)
                    hdr.write(len and 255)
                }
                else -> {
                    hdr.write(0x80 or 127)
                    for (s in 56 downTo 0 step 8) hdr.write(((len.toLong() ushr s) and 255L).toInt())
                }
            }
            hdr.write(mask)
            val masked = ByteArray(len)
            for (i in 0 until len) masked[i] = (payload[i].toInt() xor mask[i and 3].toInt()).toByte()
            val full = hdr.toByteArray()
            synchronized(slot.sendLock) {
                out.write(full)
                out.write(masked)
                out.flush()
            }
            true
        } catch (_: Exception) { false }
    }

    private fun readWsFrame(din: DataInputStream): Pair<Int, ByteArray>? {
        val acc = ByteArrayOutputStream()
        var firstOpcode = -1
        while (true) {
            val b0 = din.read()
            if (b0 < 0) return null
            val b1 = din.read()
            if (b1 < 0) return null
            val fin = (b0 and 0x80) != 0
            val op = b0 and 0x0F
            if (firstOpcode < 0) firstOpcode = op
            val masked = (b1 and 0x80) != 0
            var len = (b1 and 0x7F).toLong()
            if (len == 126L) len = din.readUnsignedShort().toLong()
            else if (len == 127L) len = din.readLong()
            if (len < 0 || len > 8 * 1024 * 1024) return null
            val mask = if (masked) ByteArray(4).also { din.readFully(it) } else null
            val buf = ByteArray(len.toInt())
            if (buf.isNotEmpty()) din.readFully(buf)
            if (mask != null) for (i in buf.indices) buf[i] = (buf[i].toInt() xor mask[i and 3].toInt()).toByte()
            acc.write(buf)
            if (fin) return Pair(firstOpcode, acc.toByteArray())
        }
    }

    private fun handleRelayMessage(raw: String) {
        if (raw.isEmpty()) return
        try {
            val arr = JSONArray(raw)
            if (arr.length() < 2) return
            when (arr.optString(0, "")) {
                "OK" -> if (arr.length() >= 3) {
                    val evId = arr.optString(1, "")
                    if (arr.optBoolean(2, false)) okWaiters[evId]?.countDown()
                }
                "EVENT" -> if (arr.length() >= 3) {
                    val ev = arr.optJSONObject(2) ?: return
                    val evId = ev.optString("id", "")
                    val content = ev.optString("content", "")
                    if (evId.isEmpty() || content.isEmpty()) return
                    if (seenEvents.size > 4000) seenEvents.clear()
                    if (seenEvents.putIfAbsent(evId, 1) != null) return
                    val finalContent = reassembleChunkIfNeeded(content) ?: return
                    val cleanContent = finalContent.trimEnd()
        Thread({ try { onBlindContentReceived?.invoke(cleanContent) } catch (_: Exception) {} }, "obs-rel-cb").apply { isDaemon = true; start() }
                }
            }
        } catch (_: Exception) {}
    }

    private fun reassembleChunkIfNeeded(content: String): String? {
        if (!content.startsWith("~C4:")) return content
        val c1 = content.indexOf(':', 4); if (c1 < 5) return null
        val c2 = content.indexOf(':', c1 + 1); if (c2 < 0) return null
        val c3 = content.indexOf(':', c2 + 1); if (c3 < 0) return null
        val cid = content.substring(4, c1)
        val idx = content.substring(c1 + 1, c2).toIntOrNull() ?: return null
        val total = content.substring(c2 + 1, c3).toIntOrNull() ?: return null
        if (total < 1 || total > 64 || idx < 0 || idx >= total) return null
        val slice = content.substring(c3 + 1)
        val now = System.currentTimeMillis()
        synchronized(chunkLock) {
            if (chunks.size > 32) {
                val it = chunks.entries.iterator()
                while (it.hasNext()) if (now - it.next().value.createdMs > 300_000L) it.remove()
            }
            val g = chunks.getOrPut(cid) { ChunkGroup(total, now) }
            if (g.total != total) return null
            if (g.parts[idx] == null) { g.parts[idx] = slice; g.received++ }
            if (g.received < g.total) return null
            chunks.remove(cid)
            val sb = StringBuilder()
            for (p in g.parts) sb.append(p ?: "")
            return sb.toString()
        }
    }

    fun publishBlindContent(targetPub32: ByteArray, opaqueWireText: String, timeoutMs: Int = 3500): Boolean {
        if (!enabled || !running.get() || targetPub32.size != 32 || opaqueWireText.isEmpty()) return false
        return publishBlindByTag(computeBlindMailboxTag(targetPub32), opaqueWireText, timeoutMs)
    }

    fun publishBlindByTag(blindTagHex64: String, opaqueWireText: String, timeoutMs: Int = 3500): Boolean {
        if (!enabled || !running.get() || blindTagHex64.length != 64 || opaqueWireText.isEmpty()) return false
        var live = synchronized(lock) { slots.filter { it.connected } }
        val waitEnd = System.currentTimeMillis() + minOf(2500, timeoutMs)
        while (live.isEmpty() && running.get() && enabled && System.currentTimeMillis() < waitEnd) {
            try { Thread.sleep(100) } catch (_: Exception) { break }
            live = synchronized(lock) { slots.filter { it.connected } }
        }
        if (live.isEmpty()) return false

        if (opaqueWireText.length <= CHUNK_MAX_CHARS) {
            return publishSingleEvent(live, blindTagHex64, opaqueWireText, timeoutMs)
        }
        val total = (opaqueWireText.length + CHUNK_MAX_CHARS - 1) / CHUNK_MAX_CHARS
        if (total > 64) return false
        val cid = Pc3Engine.toHex(AesGcm.randomBytes(4))
        val allOk = AtomicBoolean(true)
        val doneLatch = CountDownLatch(total)
        for (idx in 0 until total) {
            val start = idx * CHUNK_MAX_CHARS
            val end = minOf(opaqueWireText.length, start + CHUNK_MAX_CHARS)
            val chunkStr = "~C4:$cid:$idx:$total:${opaqueWireText.substring(start, end)}"
            Thread({
                var ok = publishSingleEvent(live, blindTagHex64, chunkStr, maxOf(3000, timeoutMs))
                if (!ok) ok = publishSingleEvent(live, blindTagHex64, chunkStr, maxOf(3000, timeoutMs))
                if (!ok) allOk.set(false)
                doneLatch.countDown()
            }, "obs-chk-$idx").apply { isDaemon = true; start() }
        }
        doneLatch.await((maxOf(6000, timeoutMs + total * 1200)).toLong(), TimeUnit.MILLISECONDS)
        return allOk.get() && doneLatch.count == 0L
    }

    private fun publishSingleEvent(live: List<RelaySlot>, blindTagHex64: String, content: String, timeoutMs: Int): Boolean {
        val (evId, evJson) = buildSignedBlindEvent(blindTagHex64, content)
        val latch = CountDownLatch(1)
        okWaiters[evId] = latch
        return try {
            var sent = 0
            val bytes = evJson.toByteArray(Charsets.UTF_8)
            for (s in live) if (sendWsFrame(s, 0x01, bytes)) sent++
            if (sent == 0) false else latch.await(timeoutMs.toLong(), TimeUnit.MILLISECONDS)
        } finally {
            okWaiters.remove(evId)
        }
    }

    fun stop() {
        running.set(false)
        closeAllSlots()
    }
}

/** Pure-Kotlin secp256k1 + BIP-340 Schnorr ephemeral signer (zero external libraries!). */
internal object Secp256k1Schnorr {
    private val P = BigInteger("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEFFFFFC2F", 16)
    private val N = BigInteger("FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141", 16)
    private val GX = BigInteger("79BE667EF9DCBBAC55A06295CE870B07029BFCDB2DCE28D959F2815B16F81798", 16)
    private val GY = BigInteger("483ADA7726A3C4655DA4FBFC0E1108A8FD17B448A68554199C47D08FFB10D4B8", 16)
    private val TWO = BigInteger.valueOf(2)
    private val THREE = BigInteger.valueOf(3)

    private class Pt(val x: BigInteger, val y: BigInteger, val inf: Boolean = false)
    private val INF = Pt(BigInteger.ZERO, BigInteger.ZERO, true)

    private fun toBigEndian32(v: BigInteger): ByteArray {
        val raw = v.toByteArray()
        val out = ByteArray(32)
        if (raw.size <= 32) System.arraycopy(raw, 0, out, 32 - raw.size, raw.size)
        else System.arraycopy(raw, raw.size - 32, out, 0, 32)
        return out
    }

    private fun pointDouble(a: Pt): Pt {
        if (a.inf || a.y == BigInteger.ZERO) return INF
        val lam = THREE.multiply(a.x).multiply(a.x).multiply(TWO.multiply(a.y).modInverse(P)).mod(P)
        val xr = lam.multiply(lam).subtract(TWO.multiply(a.x)).mod(P)
        val yr = lam.multiply(a.x.subtract(xr)).subtract(a.y).mod(P)
        return Pt(xr, yr)
    }

    private fun pointAdd(a: Pt, b: Pt): Pt {
        if (a.inf) return b
        if (b.inf) return a
        if (a.x == b.x) return if (a.y == b.y) pointDouble(a) else INF
        val lam = b.y.subtract(a.y).multiply(b.x.subtract(a.x).modInverse(P)).mod(P)
        val xr = lam.multiply(lam).subtract(a.x).subtract(b.x).mod(P)
        val yr = lam.multiply(a.x.subtract(xr)).subtract(a.y).mod(P)
        return Pt(xr, yr)
    }

    private fun scalarMulG(k: BigInteger): Pt {
        var r = INF
        var add = Pt(GX, GY)
        val kb = toBigEndian32(k.mod(N))
        for (i in 31 downTo 0) {
            val b = kb[i].toInt() and 0xFF
            for (bit in 0 until 8) {
                if ((b and (1 shl bit)) != 0) r = pointAdd(r, add)
                add = pointDouble(add)
            }
        }
        return r
    }

    private fun taggedHash(tag: String, msg: ByteArray): ByteArray {
        val md = MessageDigest.getInstance("SHA-256")
        val th = md.digest(tag.toByteArray(Charsets.US_ASCII))
        md.reset()
        md.update(th); md.update(th); md.update(msg)
        return md.digest()
    }

    fun getPublicKeyX(sk32: ByteArray): ByteArray {
        var d = BigInteger(1, sk32).mod(N)
        if (d == BigInteger.ZERO) d = BigInteger.ONE
        return toBigEndian32(scalarMulG(d).x)
    }

    fun signBip340(sk32: ByteArray, msg32: ByteArray): ByteArray {
        var d0 = BigInteger(1, sk32).mod(N)
        if (d0 == BigInteger.ZERO) d0 = BigInteger.ONE
        val ppt = scalarMulG(d0)
        val d = if (!ppt.y.testBit(0)) d0 else N.subtract(d0)
        val px = toBigEndian32(ppt.x)

        val hAux = taggedHash("BIP0340/aux", AesGcm.randomBytes(32))
        val dBytes = toBigEndian32(d)
        val t = ByteArray(32) { i -> (dBytes[i].toInt() xor hAux[i].toInt()).toByte() }

        val nonceIn = ByteArray(96)
        System.arraycopy(t, 0, nonceIn, 0, 32)
        System.arraycopy(px, 0, nonceIn, 32, 32)
        System.arraycopy(msg32, 0, nonceIn, 64, 32)
        var k0 = BigInteger(1, taggedHash("BIP0340/nonce", nonceIn)).mod(N)
        if (k0 == BigInteger.ZERO) k0 = BigInteger.ONE

        val rpt = scalarMulG(k0)
        val k = if (!rpt.y.testBit(0)) k0 else N.subtract(k0)
        val rx = toBigEndian32(rpt.x)

        val chIn = ByteArray(96)
        System.arraycopy(rx, 0, chIn, 0, 32)
        System.arraycopy(px, 0, chIn, 32, 32)
        System.arraycopy(msg32, 0, chIn, 64, 32)
        val e = BigInteger(1, taggedHash("BIP0340/challenge", chIn)).mod(N)
        val s = k.add(e.multiply(d)).mod(N)

        val sig = ByteArray(64)
        System.arraycopy(rx, 0, sig, 0, 32)
        System.arraycopy(toBigEndian32(s), 0, sig, 32, 32)
        return sig
    }
}
