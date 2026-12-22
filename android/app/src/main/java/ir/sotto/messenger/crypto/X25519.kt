package ir.sotto.messenger.crypto

import java.math.BigInteger
import java.security.MessageDigest
import java.security.SecureRandom

/**
 * Constant-time radix-2^16 (TweetNaCl-style) RFC 7748 X25519 key agreement
 * + XEd25519 proof-of-possession signatures over X25519 keys.
 * 100% byte-for-byte compatible with Windows X25519.cs.
 */
object X25519 {
    private val BASE = ByteArray(32).apply { this[0] = 9 }
    private val _121665 = LongArray(16).apply { this[0] = 0xDB41L; this[1] = 1L }
    private val rng = SecureRandom()

    private fun car25519(o: LongArray) {
        for (i in 0 until 16) {
            o[i] += 1L shl 16
            val c = o[i] shr 16
            val nextIdx = if (i < 15) i + 1 else 0
            val carryMul = if (i == 15) 38L else 1L
            o[nextIdx] += (c - 1L) * carryMul
            o[i] -= c shl 16
        }
    }

    private fun sel25519(p: LongArray, q: LongArray, b: Int) {
        val c = (b - 1).toLong().inv()
        for (i in 0 until 16) {
            val t = c and (p[i] xor q[i])
            p[i] = p[i] xor t
            q[i] = q[i] xor t
        }
    }

    private fun pack25519(o: ByteArray, n: LongArray) {
        val m = LongArray(16)
        val t = n.copyOf()
        car25519(t); car25519(t); car25519(t)
        for (j in 0 until 2) {
            m[0] = t[0] - 0xffedL
            for (i in 1 until 15) {
                m[i] = t[i] - 0xffffL - ((m[i - 1] shr 16) and 1L)
                m[i - 1] = m[i - 1] and 0xffffL
            }
            m[15] = t[15] - 0x7fffL - ((m[14] shr 16) and 1L)
            val b = ((m[15] shr 16) and 1L).toInt()
            m[14] = m[14] and 0xffffL
            sel25519(t, m, 1 - b)
        }
        for (i in 0 until 16) {
            o[2 * i] = (t[i] and 0xffL).toByte()
            o[2 * i + 1] = ((t[i] shr 8) and 0xffL).toByte()
        }
    }

    private fun unpack25519(o: LongArray, n: ByteArray) {
        for (i in 0 until 16) {
            o[i] = (n[2 * i].toInt() and 0xff).toLong() + ((n[2 * i + 1].toInt() and 0xff).toLong() shl 8)
        }
        o[15] = o[15] and 0x7fffL
    }

    private fun a(o: LongArray, a: LongArray, b: LongArray) { for (i in 0 until 16) o[i] = a[i] + b[i] }
    private fun z(o: LongArray, a: LongArray, b: LongArray) { for (i in 0 until 16) o[i] = a[i] - b[i] }

    private fun m(o: LongArray, a: LongArray, b: LongArray) {
        val t = LongArray(31)
        for (i in 0 until 16) for (j in 0 until 16) t[i + j] += a[i] * b[j]
        for (i in 0 until 15) t[i] += 38L * t[i + 16]
        for (i in 0 until 16) o[i] = t[i]
        car25519(o); car25519(o)
    }

    private fun s(o: LongArray, a: LongArray) = m(o, a, a)

    private fun inv25519(o: LongArray, i: LongArray) {
        val c = i.copyOf()
        for (a in 253 downTo 0) {
            s(c, c)
            if (a != 2 && a != 4) m(c, c, i)
        }
        for (idx in 0 until 16) o[idx] = c[idx]
    }

    fun scalarMult(scalar: ByteArray, point: ByteArray): ByteArray {
        require(scalar.size == 32 && point.size == 32)
        val z = scalar.copyOf()
        z[0] = (z[0].toInt() and 248).toByte()
        z[31] = ((z[31].toInt() and 127) or 64).toByte()

        val x = LongArray(16)
        val aArr = LongArray(16)
        val bArr = LongArray(16)
        val cArr = LongArray(16)
        val dArr = LongArray(16)
        val eArr = LongArray(16)
        val fArr = LongArray(16)

        unpack25519(x, point)
        for (i in 0 until 16) bArr[i] = x[i]
        aArr[0] = 1L
        dArr[0] = 1L

        for (i in 254 downTo 0) {
            val r = ((z[i shr 3].toInt() and 0xff) shr (i and 7)) and 1
            sel25519(aArr, bArr, r)
            sel25519(cArr, dArr, r)
            a(eArr, aArr, cArr)
            z(aArr, aArr, cArr)
            a(cArr, bArr, dArr)
            z(bArr, bArr, dArr)
            s(dArr, eArr)
            s(fArr, aArr)
            m(aArr, cArr, aArr)
            m(cArr, bArr, eArr)
            a(eArr, aArr, cArr)
            z(aArr, aArr, cArr)
            s(bArr, aArr)
            z(cArr, dArr, fArr)
            m(aArr, cArr, _121665)
            a(aArr, aArr, dArr)
            m(cArr, cArr, aArr)
            m(aArr, dArr, fArr)
            m(dArr, bArr, x)
            s(bArr, eArr)
            sel25519(aArr, bArr, r)
            sel25519(cArr, dArr, r)
        }

        inv25519(cArr, cArr)
        m(aArr, aArr, cArr)
        val q = ByteArray(32)
        pack25519(q, aArr)
        return q
    }

    fun generateKeyPair(): Pair<ByteArray, ByteArray> {
        val priv = ByteArray(32).also { rng.nextBytes(it) }
        val pub = scalarMult(priv, BASE)
        return Pair(priv, pub)
    }

    fun publicFromPrivate(priv: ByteArray): ByteArray = scalarMult(priv, BASE)

    fun sharedSecret(priv: ByteArray, peerPub: ByteArray): ByteArray {
        val shared = scalarMult(priv, peerPub)
        var acc = 0
        for (b in shared) acc = acc or (b.toInt() and 0xFF)
        if (acc == 0) throw SecurityException("Invalid X25519 public key")
        return shared
    }
}

/**
 * XEd25519 public-key signatures bound directly to existing X25519 identity keys.
 * 100% byte-for-byte interoperable with Windows XEd25519.
 */
object XEd25519 {
    private val P: BigInteger = BigInteger.ONE.shiftLeft(255).subtract(BigInteger.valueOf(19))
    private val L: BigInteger = BigInteger.ONE.shiftLeft(252).add(BigInteger("27742317777372353535851937790883648493"))
    private val D: BigInteger = mod(BigInteger.valueOf(-121665).multiply(modInv(BigInteger.valueOf(121666))))
    private val SQRT_M1: BigInteger = BigInteger.valueOf(2).modPow(P.subtract(BigInteger.ONE).divide(BigInteger.valueOf(4)), P)
    private val BY: BigInteger = mod(BigInteger.valueOf(4).multiply(modInv(BigInteger.valueOf(5))))
    private val BX: BigInteger = recoverX(BY, 0)!!
    private val SIG_DOMAIN = "SOTTO-XED25519-V1".toByteArray(Charsets.UTF_8)

    private data class Pt(val x: BigInteger, val y: BigInteger, val z: BigInteger, val t: BigInteger)

    private fun mod(a: BigInteger): BigInteger {
        val r = a.mod(P)
        return if (r.signum() < 0) r.add(P) else r
    }

    private fun modL(a: BigInteger): BigInteger {
        val r = a.mod(L)
        return if (r.signum() < 0) r.add(L) else r
    }

    private fun modInv(a: BigInteger): BigInteger = mod(a).modPow(P.subtract(BigInteger.TWO), P)

    private fun recoverX(y: BigInteger, sign: Int): BigInteger? {
        val y2 = mod(y.multiply(y))
        val u = mod(y2.subtract(BigInteger.ONE))
        val v = mod(D.multiply(y2).add(BigInteger.ONE))
        val x2 = mod(u.multiply(modInv(v)))
        var x = x2.modPow(P.add(BigInteger.valueOf(3)).divide(BigInteger.valueOf(8)), P)
        if (mod(x.multiply(x).subtract(x2)) != BigInteger.ZERO) x = mod(x.multiply(SQRT_M1))
        if (mod(x.multiply(x).subtract(x2)) != BigInteger.ZERO) return null
        val isOdd = if (x.testBit(0)) 1 else 0
        if (isOdd != (sign and 1)) x = mod(P.subtract(x))
        return x
    }

    private fun neutral() = Pt(BigInteger.ZERO, BigInteger.ONE, BigInteger.ONE, BigInteger.ZERO)
    private fun basePt() = Pt(BX, BY, BigInteger.ONE, mod(BX.multiply(BY)))

    private fun add(p: Pt, q: Pt): Pt {
        val a = mod(p.y.subtract(p.x).multiply(q.y.subtract(q.x)))
        val b = mod(p.y.add(p.x).multiply(q.y.add(q.x)))
        val c = mod(BigInteger.TWO.multiply(p.t).multiply(q.t).multiply(D))
        val d = mod(BigInteger.TWO.multiply(p.z).multiply(q.z))
        val e = mod(b.subtract(a))
        val f = mod(d.subtract(c))
        val g = mod(d.add(c))
        val h = mod(b.add(a))
        return Pt(mod(e.multiply(f)), mod(g.multiply(h)), mod(f.multiply(g)), mod(e.multiply(h)))
    }

    private fun scalarMul(p: Pt, s: BigInteger): Pt {
        var r = neutral()
        var cur = p
        var k = modL(s)
        while (k > BigInteger.ZERO) {
            if (k.testBit(0)) r = add(r, cur)
            cur = add(cur, cur)
            k = k.shiftRight(1)
        }
        return r
    }

    private fun leToBig(u8: ByteArray): BigInteger {
        val rev = ByteArray(u8.size)
        for (i in u8.indices) rev[i] = u8[u8.size - 1 - i]
        return BigInteger(1, rev)
    }

    private fun bigToLe32(n: BigInteger): ByteArray {
        val be = n.toByteArray()
        val out = ByteArray(32)
        var j = 0
        for (i in be.size - 1 downTo 0) {
            if (j >= 32) break
            out[j++] = be[i]
        }
        return out
    }

    private fun encodePt(p: Pt): ByteArray {
        val zi = modInv(p.z)
        val x = mod(p.x.multiply(zi))
        val y = mod(p.y.multiply(zi))
        val out32 = bigToLe32(y)
        if (x.testBit(0)) out32[31] = (out32[31].toInt() or 0x80).toByte()
        return out32
    }

    private fun decodePt(b: ByteArray): Pt? {
        if (b.size != 32) return null
        val sign = (b[31].toInt() ushr 7) and 1
        val copy = b.copyOf()
        copy[31] = (copy[31].toInt() and 0x7F).toByte()
        val y = leToBig(copy)
        if (y >= P) return null
        val x = recoverX(y, sign) ?: return null
        return Pt(x, y, BigInteger.ONE, mod(x.multiply(y)))
    }

    private fun sha512(vararg parts: ByteArray): ByteArray {
        val md = MessageDigest.getInstance("SHA-512")
        for (p in parts) md.update(p)
        return md.digest()
    }

    private fun montgomeryToEdwardsPub(x25519Pub: ByteArray): ByteArray {
        val uBytes = x25519Pub.copyOf()
        uBytes[31] = (uBytes[31].toInt() and 0x7F).toByte()
        val u = mod(leToBig(uBytes))
        val y = mod(u.subtract(BigInteger.ONE).multiply(modInv(u.add(BigInteger.ONE))))
        val aBytes = bigToLe32(y)
        aBytes[31] = (aBytes[31].toInt() and 0x7F).toByte()
        return aBytes
    }

    fun sign(x25519Priv: ByteArray, msg: ByteArray): ByteArray {
        val clamped = x25519Priv.copyOf()
        clamped[0] = (clamped[0].toInt() and 248).toByte()
        clamped[31] = ((clamped[31].toInt() and 127) or 64).toByte()
        var a = modL(leToBig(clamped))
        val aPt = scalarMul(basePt(), a)
        val aEnc = encodePt(aPt)
        if ((aEnc[31].toInt() and 0x80) != 0) {
            a = modL(L.subtract(a))
            aEnc[31] = (aEnc[31].toInt() and 0x7F).toByte()
        }
        val rnd = AesGcm.randomBytes(32)
        val r = modL(leToBig(sha512(SIG_DOMAIN, bigToLe32(a), msg, rnd)))
        val rEnc = encodePt(scalarMul(basePt(), r))
        val h = modL(leToBig(sha512(SIG_DOMAIN, rEnc, aEnc, msg)))
        val s = modL(r.add(h.multiply(a)))
        val sig = ByteArray(64)
        System.arraycopy(rEnc, 0, sig, 0, 32)
        System.arraycopy(bigToLe32(s), 0, sig, 32, 32)
        return sig
    }

    fun verify(x25519Pub: ByteArray, msg: ByteArray, sig64: ByteArray): Boolean {
        if (x25519Pub.size != 32 || sig64.size != 64) return false
        return try {
            val aEnc = montgomeryToEdwardsPub(x25519Pub)
            val aPt = decodePt(aEnc) ?: return false
            val rEnc = sig64.copyOfRange(0, 32)
            val sBytes = sig64.copyOfRange(32, 64)
            val rPt = decodePt(rEnc) ?: return false
            val s = leToBig(sBytes)
            if (s >= L) return false
            val h = modL(leToBig(sha512(SIG_DOMAIN, rEnc, aEnc, msg)))
            val lhs = scalarMul(basePt(), s)
            val rhs = add(rPt, scalarMul(aPt, h))
            AesGcm.constantTimeEquals(encodePt(lhs), encodePt(rhs))
        } catch (_: Exception) {
            false
        }
    }
}
