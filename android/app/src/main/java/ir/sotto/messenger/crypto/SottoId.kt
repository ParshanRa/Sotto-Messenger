package ir.sotto.messenger.crypto

import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress

data class DecodedSottoId(
    val kind: String,          // "direct", "bridge", "dht", "dual", "universal"
    val host: String,          // Direct IPv4/IPv6 OR Bridge host/IP OR DHT ext hint IPv4
    val port: Int,             // TCP/UDP port (default 48291; Bridge default 48295)
    val oneTimeToken: String? = null,
    val peerTag: String? = null,
    val dhtHashHex: String? = null,
    val pubHex: String? = null,
    val keyHashHex: String? = null
)

/**
 * Compact Sotto Multi-Path Short Invite ID (SOT-... / legacy OBS-...):
 * - Full 128-bit (16-byte) one-time burn token when flag 0x20 is set.
 * - 64-bit (8-byte) public-key identity binding when flag 0x80 is set.
 * 100% byte-for-byte compatible with Windows SottoId.cs!
 */
object SottoId {
    const val DEFAULT_PORT = 48291
    const val DEFAULT_BRIDGE_PORT = 48295
    private const val ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
    private val TAG_INV_KEY = "SOTTO-INV-KEY".toByteArray(Charsets.UTF_8)
    private val DECODE_MAP = IntArray(128) { -1 }.apply {
        ALPHABET.forEachIndexed { i, c ->
            this[c.code] = i
            if (c in 'A'..'Z') this[c.lowercaseChar().code] = i
        }
        this['O'.code] = 0; this['o'.code] = 0
        this['I'.code] = 1; this['i'.code] = 1
        this['L'.code] = 1; this['l'.code] = 1
    }

    fun computeKeyHash8(pub32: ByteArray?): ByteArray? {
        if (pub32 == null || pub32.size != 32) return null
        return AesGcm.sha256(TAG_INV_KEY, pub32).copyOf(8)
    }

    fun matchesExpectedKey(peerPub32: ByteArray?, expectedPubHex: String?, expectedKeyHashHex: String?): Boolean {
        if (peerPub32 == null || peerPub32.size != 32) return false
        if (!expectedPubHex.isNullOrEmpty() && expectedPubHex.length == 64) {
            val exp = Pc3Engine.fromHex(expectedPubHex)
            if (!AesGcm.constantTimeEquals(peerPub32, exp)) return false
        }
        if (!expectedKeyHashHex.isNullOrEmpty() && expectedKeyHashHex.length == 16) {
            val got = computeKeyHash8(peerPub32) ?: return false
            val exp = Pc3Engine.fromHex(expectedKeyHashHex)
            if (!AesGcm.constantTimeEquals(got, exp)) return false
        }
        return true
    }

    private fun crc8(data: ByteArray, len: Int): Byte {
        var crc = 0
        for (i in 0 until len) {
            crc = crc xor (data[i].toInt() and 0xFF)
            for (b in 0 until 8) {
                crc = if ((crc and 0x80) != 0) ((crc shl 1) xor 0x07) and 0xFF else (crc shl 1) and 0xFF
            }
        }
        return crc.toByte()
    }

    private fun base32Encode(data: ByteArray): String {
        val sb = StringBuilder((data.size * 8 + 4) / 5)
        var buf = 0
        var bits = 0
        for (b in data) {
            buf = (buf shl 8) or (b.toInt() and 0xFF)
            bits += 8
            while (bits >= 5) {
                bits -= 5
                sb.append(ALPHABET[(buf ushr bits) and 31])
            }
        }
        if (bits > 0) sb.append(ALPHABET[(buf shl (5 - bits)) and 31])
        return sb.toString()
    }

    private fun base32Decode(s: String): ByteArray? {
        val out = ArrayList<Byte>(s.length * 5 / 8)
        var buf = 0
        var bits = 0
        for (ch in s) {
            if (ch == '-' || ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n') continue
            if (ch.code >= 128) return null
            val v = DECODE_MAP[ch.code]
            if (v < 0) return null
            buf = (buf shl 5) or v
            bits += 5
            if (bits >= 8) {
                bits -= 8
                out.add(((buf ushr bits) and 0xFF).toByte())
            }
        }
        return out.toByteArray()
    }

    private fun formatId(pkt: ByteArray): String {
        val raw = base32Encode(pkt)
        val sb = StringBuilder("SOT")
        var i = 0
        while (i < raw.length) {
            sb.append('-')
            sb.append(raw.substring(i, minOf(raw.length, i + 4)))
            i += 4
        }
        return sb.toString()
    }

    private fun parse4Bytes(hex: String?): ByteArray? {
        if (hex.isNullOrBlank()) return null
        val p = Pc3Engine.fromHex(hex.trim())
        return if (p.size >= 4) p.copyOf(4) else null
    }

    private fun parse16Bytes(hex: String?): ByteArray? {
        if (hex.isNullOrBlank()) return null
        val p = Pc3Engine.fromHex(hex.trim())
        return if (p.size == 16) p else null
    }

    private fun tryParseNumericIp(host: String): InetAddress? {
        val c = host.trim().removePrefix("[").removeSuffix("]")
        val isV4 = c.matches(Regex("^\\d{1,3}(\\.\\d{1,3}){3}$"))
        val isV6 = c.contains(":")
        if (!isV4 && !isV6) return null
        return try { InetAddress.getByName(c) } catch (_: Exception) { null }
    }

    fun encode(host: String, port: Int, oneTimeHex: String?, pub32: ByteArray? = null): String? {
        val addr = tryParseNumericIp(host) ?: return null
        val ipBytes = addr.address
        var flags = if (addr is Inet6Address || ipBytes.size == 16) 0x06 else 0x04
        val hasPort = port > 0 && port != DEFAULT_PORT
        if (hasPort) flags = flags or 0x10
        val otBytes = parse16Bytes(oneTimeHex)
        if (otBytes != null) flags = flags or 0x20
        val kh = computeKeyHash8(pub32)
        if (kh != null) flags = flags or 0x80

        val total = 1 + ipBytes.size + (if (hasPort) 2 else 0) + (if (otBytes != null) 16 else 0) + (if (kh != null) 8 else 0) + 1
        val pkt = ByteArray(total)
        var p = 0
        pkt[p++] = flags.toByte()
        System.arraycopy(ipBytes, 0, pkt, p, ipBytes.size); p += ipBytes.size
        if (hasPort) {
            pkt[p++] = ((port ushr 8) and 0xFF).toByte()
            pkt[p++] = (port and 0xFF).toByte()
        }
        if (otBytes != null) { System.arraycopy(otBytes, 0, pkt, p, 16); p += 16 }
        if (kh != null) { System.arraycopy(kh, 0, pkt, p, 8); p += 8 }
        pkt[p] = crc8(pkt, p)
        return formatId(pkt)
    }

    fun encodeBridge(bridgeHost: String, bridgePort: Int, peerTagHex: String, oneTimeHex: String?, pub32: ByteArray? = null): String? {
        val h = bridgeHost.trim()
        if (h.isEmpty()) return null
        val tagB = parse4Bytes(peerTagHex) ?: return null
        val bp = if (bridgePort > 0) bridgePort else DEFAULT_BRIDGE_PORT
        val otB = parse16Bytes(oneTimeHex)
        val kh = computeKeyHash8(pub32)

        val numIp = tryParseNumericIp(h)
        if (numIp is Inet4Address) {
            var flags = 0x0B
            if (otB != null) flags = flags or 0x20
            if (kh != null) flags = flags or 0x80
            val ipB = numIp.address
            val pkt = ByteArray(1 + 4 + 2 + 4 + (if (otB != null) 16 else 0) + (if (kh != null) 8 else 0) + 1)
            var p = 0
            pkt[p++] = flags.toByte()
            System.arraycopy(ipB, 0, pkt, p, 4); p += 4
            pkt[p++] = ((bp ushr 8) and 0xFF).toByte()
            pkt[p++] = (bp and 0xFF).toByte()
            System.arraycopy(tagB, 0, pkt, p, 4); p += 4
            if (otB != null) { System.arraycopy(otB, 0, pkt, p, 16); p += 16 }
            if (kh != null) { System.arraycopy(kh, 0, pkt, p, 8); p += 8 }
            pkt[p] = crc8(pkt, p)
            return formatId(pkt)
        } else {
            val hostB = h.toByteArray(Charsets.US_ASCII)
            if (hostB.size > 60) return null
            var flags = 0x0C
            if (otB != null) flags = flags or 0x20
            if (kh != null) flags = flags or 0x80
            val pkt = ByteArray(1 + 1 + hostB.size + 2 + 4 + (if (otB != null) 16 else 0) + (if (kh != null) 8 else 0) + 1)
            var p = 0
            pkt[p++] = flags.toByte()
            pkt[p++] = hostB.size.toByte()
            System.arraycopy(hostB, 0, pkt, p, hostB.size); p += hostB.size
            pkt[p++] = ((bp ushr 8) and 0xFF).toByte()
            pkt[p++] = (bp and 0xFF).toByte()
            System.arraycopy(tagB, 0, pkt, p, 4); p += 4
            if (otB != null) { System.arraycopy(otB, 0, pkt, p, 16); p += 16 }
            if (kh != null) { System.arraycopy(kh, 0, pkt, p, 8); p += 8 }
            pkt[p] = crc8(pkt, p)
            return formatId(pkt)
        }
    }

    fun encodeDht(dhtHash20: ByteArray, extIpv4Hint: String?, extPortHint: Int, oneTimeHex: String?, pub32: ByteArray? = null): String? {
        if (dhtHash20.size != 20) return null
        var flags = 0x0D
        val hintIp = if (!extIpv4Hint.isNullOrBlank() && extPortHint > 0) {
            (tryParseNumericIp(extIpv4Hint) as? Inet4Address)?.address
        } else null
        if (hintIp != null) flags = flags or 0x10
        val otB = parse16Bytes(oneTimeHex)
        if (otB != null) flags = flags or 0x20
        val kh = computeKeyHash8(pub32)
        if (kh != null) flags = flags or 0x80

        val pkt = ByteArray(1 + 20 + (if (hintIp != null) 6 else 0) + (if (otB != null) 16 else 0) + (if (kh != null) 8 else 0) + 1)
        var p = 0
        pkt[p++] = flags.toByte()
        System.arraycopy(dhtHash20, 0, pkt, p, 20); p += 20
        if (hintIp != null) {
            System.arraycopy(hintIp, 0, pkt, p, 4); p += 4
            pkt[p++] = ((extPortHint ushr 8) and 0xFF).toByte()
            pkt[p++] = (extPortHint and 0xFF).toByte()
        }
        if (otB != null) { System.arraycopy(otB, 0, pkt, p, 16); p += 16 }
        if (kh != null) { System.arraycopy(kh, 0, pkt, p, 8); p += 8 }
        pkt[p] = crc8(pkt, p)
        return formatId(pkt)
    }

    fun encodeDualStack(ipv6Host: String?, port: Int, dhtHash20: ByteArray, oneTimeHex: String?, pub32: ByteArray? = null): String? {
        if (dhtHash20.size != 20 || ipv6Host.isNullOrBlank()) return null
        val ip = tryParseNumericIp(ipv6Host) as? Inet6Address ?: return null
        val ipB = ip.address
        if (ipB.size != 16) return null
        val prt = if (port > 0) port else DEFAULT_PORT
        var flags = 0x0E
        val otB = parse16Bytes(oneTimeHex)
        if (otB != null) flags = flags or 0x20
        val kh = computeKeyHash8(pub32)
        if (kh != null) flags = flags or 0x80

        val pkt = ByteArray(1 + 16 + 2 + 20 + (if (otB != null) 16 else 0) + (if (kh != null) 8 else 0) + 1)
        var p = 0
        pkt[p++] = flags.toByte()
        System.arraycopy(ipB, 0, pkt, p, 16); p += 16
        pkt[p++] = ((prt ushr 8) and 0xFF).toByte()
        pkt[p++] = (prt and 0xFF).toByte()
        System.arraycopy(dhtHash20, 0, pkt, p, 20); p += 20
        if (otB != null) { System.arraycopy(otB, 0, pkt, p, 16); p += 16 }
        if (kh != null) { System.arraycopy(kh, 0, pkt, p, 8); p += 8 }
        pkt[p] = crc8(pkt, p)
        return formatId(pkt)
    }

    fun encodeUniversal(pub32: ByteArray, directHost: String?, port: Int, oneTimeHex: String?): String? {
        if (pub32.size != 32) return null
        var flags = 0x0F
        val ipObj = if (!directHost.isNullOrBlank()) tryParseNumericIp(directHost) else null
        val ipB = when (ipObj) {
            is Inet4Address -> { flags = flags or 0x10; ipObj.address }
            is Inet6Address -> { flags = flags or 0x40; ipObj.address }
            else -> null
        }
        val prt = if (port > 0) port else DEFAULT_PORT
        val otB = parse16Bytes(oneTimeHex)
        if (otB != null) flags = flags or 0x20

        val ipExtra = if (ipB != null) ipB.size + 2 else 0
        val pkt = ByteArray(1 + 32 + ipExtra + (if (otB != null) 16 else 0) + 1)
        var p = 0
        pkt[p++] = flags.toByte()
        System.arraycopy(pub32, 0, pkt, p, 32); p += 32
        if (ipB != null) {
            System.arraycopy(ipB, 0, pkt, p, ipB.size); p += ipB.size
            pkt[p++] = ((prt ushr 8) and 0xFF).toByte()
            pkt[p++] = (prt and 0xFF).toByte()
        }
        if (otB != null) { System.arraycopy(otB, 0, pkt, p, 16); p += 16 }
        pkt[p] = crc8(pkt, p)
        return formatId(pkt)
    }

    fun looksLike(raw: String?): Boolean {
        if (raw.isNullOrBlank()) return false
        var s = raw.trim()
        if (s.startsWith("sotto://", ignoreCase = true)) s = s.substring(8).trim()
        else if (s.startsWith("obsidian://", ignoreCase = true)) s = s.substring(11).trim()
        return s.startsWith("SOT-", ignoreCase = true) || s.startsWith("OBS-", ignoreCase = true)
    }

    fun tryDecode(raw: String?): DecodedSottoId? {
        if (raw.isNullOrBlank()) return null
        var s = raw.trim()
        if (s.startsWith("sotto://", ignoreCase = true)) s = s.substring(8).trim()
        else if (s.startsWith("obsidian://", ignoreCase = true)) s = s.substring(11).trim()
        if (!s.startsWith("SOT-", ignoreCase = true) && !s.startsWith("OBS-", ignoreCase = true)) return null
        val pkt = base32Decode(s.substring(4)) ?: return null
        if (pkt.size < 6) return null
        if (crc8(pkt, pkt.size - 1) != pkt[pkt.size - 1]) return null

        val flags = pkt[0].toInt() and 0xFF
        val ver = flags and 0x0F
        val hasFlag10 = (flags and 0x10) != 0
        val hasOt = (flags and 0x20) != 0
        val hasKh = (flags and 0x80) != 0
        val otLen = if (hasOt) 16 else 0
        val khLen = if (hasKh) 8 else 0

        if (ver == 4 || ver == 6) {
            val ipLen = if (ver == 4) 4 else 16
            val expected = 1 + ipLen + (if (hasFlag10) 2 else 0) + otLen + khLen + 1
            if (pkt.size != expected) return null
            var p = 1
            val ipBytes = pkt.copyOfRange(p, p + ipLen); p += ipLen
            val ipStr = InetAddress.getByAddress(ipBytes).hostAddress?.substringBefore('%') ?: return null
            val host = if (ver == 6) "[$ipStr]" else ipStr
            val port = if (hasFlag10) {
                val v = ((pkt[p].toInt() and 0xFF) shl 8) or (pkt[p + 1].toInt() and 0xFF); p += 2; v
            } else DEFAULT_PORT
            val ot = if (hasOt) { val v = Pc3Engine.toHex(pkt.copyOfRange(p, p + 16)); p += 16; v } else null
            val kh = if (hasKh) Pc3Engine.toHex(pkt.copyOfRange(p, p + 8)) else null
            return DecodedSottoId("direct", host, port, ot, keyHashHex = kh)
        }
        if (ver == 0x0B) {
            val expected = 1 + 4 + 2 + 4 + otLen + khLen + 1
            if (pkt.size != expected) return null
            val ipStr = InetAddress.getByAddress(pkt.copyOfRange(1, 5)).hostAddress ?: return null
            val bPort = ((pkt[5].toInt() and 0xFF) shl 8) or (pkt[6].toInt() and 0xFF)
            val tag = Pc3Engine.toHex(pkt.copyOfRange(7, 11))
            var p = 11
            val ot = if (hasOt) { val v = Pc3Engine.toHex(pkt.copyOfRange(p, p + 16)); p += 16; v } else null
            val kh = if (hasKh) Pc3Engine.toHex(pkt.copyOfRange(p, p + 8)) else null
            return DecodedSottoId("bridge", ipStr, bPort, ot, peerTag = tag, keyHashHex = kh)
        }
        if (ver == 0x0C) {
            if (pkt.size < 10) return null
            val hLen = pkt[1].toInt() and 0xFF
            val expected = 1 + 1 + hLen + 2 + 4 + otLen + khLen + 1
            if (pkt.size != expected) return null
            val host = String(pkt, 2, hLen, Charsets.US_ASCII)
            var p = 2 + hLen
            val bPort = ((pkt[p].toInt() and 0xFF) shl 8) or (pkt[p + 1].toInt() and 0xFF); p += 2
            val tag = Pc3Engine.toHex(pkt.copyOfRange(p, p + 4)); p += 4
            val ot = if (hasOt) { val v = Pc3Engine.toHex(pkt.copyOfRange(p, p + 16)); p += 16; v } else null
            val kh = if (hasKh) Pc3Engine.toHex(pkt.copyOfRange(p, p + 8)) else null
            return DecodedSottoId("bridge", host, bPort, ot, peerTag = tag, keyHashHex = kh)
        }
        if (ver == 0x0D) {
            val expected = 1 + 20 + (if (hasFlag10) 6 else 0) + otLen + khLen + 1
            if (pkt.size != expected) return null
            val h20 = Pc3Engine.toHex(pkt.copyOfRange(1, 21))
            var p = 21
            var hintHost = ""
            var hintPort = DEFAULT_PORT
            if (hasFlag10) {
                hintHost = InetAddress.getByAddress(pkt.copyOfRange(p, p + 4)).hostAddress ?: ""
                p += 4
                hintPort = ((pkt[p].toInt() and 0xFF) shl 8) or (pkt[p + 1].toInt() and 0xFF); p += 2
            }
            val ot = if (hasOt) { val v = Pc3Engine.toHex(pkt.copyOfRange(p, p + 16)); p += 16; v } else null
            val kh = if (hasKh) Pc3Engine.toHex(pkt.copyOfRange(p, p + 8)) else null
            return DecodedSottoId("dht", hintHost, hintPort, ot, dhtHashHex = h20, keyHashHex = kh)
        }
        if (ver == 0x0E) {
            val expected = 1 + 16 + 2 + 20 + otLen + khLen + 1
            if (pkt.size != expected) return null
            val ipStr = InetAddress.getByAddress(pkt.copyOfRange(1, 17)).hostAddress?.substringBefore('%') ?: return null
            val port = ((pkt[17].toInt() and 0xFF) shl 8) or (pkt[18].toInt() and 0xFF)
            val h20 = Pc3Engine.toHex(pkt.copyOfRange(19, 39))
            var p = 39
            val ot = if (hasOt) { val v = Pc3Engine.toHex(pkt.copyOfRange(p, p + 16)); p += 16; v } else null
            val kh = if (hasKh) Pc3Engine.toHex(pkt.copyOfRange(p, p + 8)) else null
            return DecodedSottoId("dual", "[$ipStr]", port, ot, dhtHashHex = h20, keyHashHex = kh)
        }
        if (ver == 0x0F) {
            val hasV6 = (flags and 0x40) != 0
            val ipLen = if (hasFlag10) 4 else if (hasV6) 16 else 0
            val expected = 1 + 32 + (if (ipLen > 0) ipLen + 2 else 0) + otLen + 1
            if (pkt.size != expected) return null
            val pubHex = Pc3Engine.toHex(pkt.copyOfRange(1, 33))
            var p = 33
            var host = ""
            var port = DEFAULT_PORT
            if (ipLen > 0) {
                val ipStr = InetAddress.getByAddress(pkt.copyOfRange(p, p + ipLen)).hostAddress?.substringBefore('%') ?: ""
                p += ipLen
                host = if (ipLen == 16) "[$ipStr]" else ipStr
                port = ((pkt[p].toInt() and 0xFF) shl 8) or (pkt[p + 1].toInt() and 0xFF); p += 2
            }
            val ot = if (hasOt) Pc3Engine.toHex(pkt.copyOfRange(p, p + 16)) else null
            return DecodedSottoId("universal", host, port, ot, pubHex = pubHex)
        }
        return null
    }
}
