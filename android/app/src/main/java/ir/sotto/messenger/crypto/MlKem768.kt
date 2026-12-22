package ir.sotto.messenger.crypto

/**
 * Pure-Kotlin FIPS 202 (SHA3-256, SHA3-512, SHAKE128, SHAKE256) and
 * NIST FIPS 203 ML-KEM-768 (Post-Quantum Key Encapsulation Mechanism, Category 3).
 * Zero external dependencies — 100% byte-for-byte compatible with Windows MlKem768.cs.
 */
object Sha3 {
    private val RC = longArrayOf(
        0x0000000000000001L, 0x0000000000008082L, -0x7fffffffffff7f76L, -0x7fffffff7fff8000L,
        0x000000000000808BL, 0x0000000080000001L, -0x7fffffff7fff7f7fL, -0x7fffffffffff7ff7L,
        0x000000000000008AL, 0x0000000000000088L, 0x0000000080008009L, 0x000000008000000AL,
        0x000000008000808BL, -0x7fffffffffffff75L, -0x7fffffffffff7f77L, -0x7fffffffffff7ffdL,
        -0x7fffffffffff7ffeL, -0x7fffffffffffff80L, 0x000000000000800AL, -0x7fffffff7ffffff6L,
        -0x7fffffff7fff7f7fL, -0x7fffffffffff7f80L, 0x0000000080000001L, -0x7fffffff7fff7ff8L
    )

    private val ROTC = intArrayOf(
        1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14,
        27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44
    )

    private val PILN = intArrayOf(
        10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4,
        15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1
    )

    private fun rol64(x: Long, s: Int): Long = (x shl s) or (x ushr (64 - s))

    internal fun keccakF1600(st: LongArray) {
        val bc = LongArray(5)
        for (r in 0 until 24) {
            for (i in 0 until 5) bc[i] = st[i] xor st[i + 5] xor st[i + 10] xor st[i + 15] xor st[i + 20]
            for (i in 0 until 5) {
                val t = bc[(i + 4) % 5] xor rol64(bc[(i + 1) % 5], 1)
                var j = 0
                while (j < 25) { st[j + i] = st[j + i] xor t; j += 5 }
            }
            var tmp = st[1]
            for (i in 0 until 24) {
                val j = PILN[i]
                bc[0] = st[j]
                st[j] = rol64(tmp, ROTC[i])
                tmp = bc[0]
            }
            var j = 0
            while (j < 25) {
                for (i in 0 until 5) bc[i] = st[j + i]
                for (i in 0 until 5) st[j + i] = st[j + i] xor (bc[(i + 1) % 5].inv() and bc[(i + 2) % 5])
                j += 5
            }
            st[0] = st[0] xor RC[r]
        }
    }

    private fun xorByte(st: LongArray, byteIdx: Int, b: Int) {
        st[byteIdx ushr 3] = st[byteIdx ushr 3] xor ((b.toLong() and 0xFFL) shl ((byteIdx and 7) shl 3))
    }

    private fun readByte(st: LongArray, byteIdx: Int): Byte {
        return ((st[byteIdx ushr 3] ushr ((byteIdx and 7) shl 3)) and 0xFFL).toByte()
    }

    private fun sponge(rate: Int, domainSep: Int, input: ByteArray, outLen: Int): ByteArray {
        val st = LongArray(25)
        var pos = 0
        for (b in input) {
            xorByte(st, pos++, b.toInt())
            if (pos == rate) { keccakF1600(st); pos = 0 }
        }
        xorByte(st, pos, domainSep)
        xorByte(st, rate - 1, 0x80)
        keccakF1600(st)

        val out = ByteArray(outLen)
        var outPos = 0
        while (outPos < outLen) {
            val chunk = minOf(rate, outLen - outPos)
            for (i in 0 until chunk) out[outPos + i] = readByte(st, i)
            outPos += chunk
            if (outPos < outLen) keccakF1600(st)
        }
        return out
    }

    private fun concat(vararg parts: ByteArray): ByteArray {
        var tot = 0
        for (p in parts) tot += p.size
        val res = ByteArray(tot)
        var off = 0
        for (p in parts) {
            if (p.isNotEmpty()) { System.arraycopy(p, 0, res, off, p.size); off += p.size }
        }
        return res
    }

    fun sha3_256(vararg parts: ByteArray): ByteArray = sponge(136, 0x06, concat(*parts), 32)
    fun sha3_512(vararg parts: ByteArray): ByteArray = sponge(72, 0x06, concat(*parts), 64)
    fun shake128(input: ByteArray, outLen: Int): ByteArray = sponge(168, 0x1F, input, outLen)
    fun shake256(input: ByteArray, outLen: Int): ByteArray = sponge(136, 0x1F, input, outLen)

    internal class Shake128Xof(input: ByteArray) {
        private val st = LongArray(25)
        private var pos = 0
        init {
            var p = 0
            for (b in input) {
                xorByte(st, p++, b.toInt())
                if (p == 168) { keccakF1600(st); p = 0 }
            }
            xorByte(st, p, 0x1F)
            xorByte(st, 167, 0x80)
            keccakF1600(st)
        }
        fun nextByte(): Int {
            if (pos == 168) { keccakF1600(st); pos = 0 }
            return readByte(st, pos++).toInt() and 0xFF
        }
    }
}

object MlKem768 {
    const val Q = 3329
    const val N = 256
    const val K = 3
    const val EK_SIZE = 1184
    const val DK_SIZE = 2400
    const val CT_SIZE = 1088
    const val SS_SIZE = 32
    const val SEED_SIZE = 64

    private val zetaNtt = IntArray(128)
    private val gammaMul = IntArray(128)

    init {
        for (i in 0 until 128) {
            val br = bitRev7(i)
            zetaNtt[i] = modPow(17, br, Q)
            gammaMul[i] = modPow(17, 2 * br + 1, Q)
        }
    }

    private fun bitRev7(x: Int): Int {
        var v = x
        var r = 0
        for (i in 0 until 7) { r = (r shl 1) or (v and 1); v = v ushr 1 }
        return r
    }

    private fun modPow(b: Int, e: Int, m: Int): Int {
        var r = 1
        var a = b % m
        var exp = e
        while (exp > 0) {
            if ((exp and 1) != 0) r = (r * a) % m
            a = (a * a) % m
            exp = exp ushr 1
        }
        return r
    }

    private fun compress(x: Int, d: Int): Int {
        val num = (x.toLong() shl d) + 1664L
        return ((num / Q.toLong()) and ((1L shl d) - 1L)).toInt()
    }

    private fun decompress(y: Int, d: Int): Int = (y * Q + (1 shl (d - 1))) ushr d

    private fun ntt(f: IntArray) {
        var i = 1
        var len = 128
        while (len >= 2) {
            var start = 0
            while (start < 256) {
                val zeta = zetaNtt[i++]
                for (j in start until start + len) {
                    val t = (zeta * f[j + len]) % Q
                    val a = f[j] - t
                    f[j + len] = if (a < 0) a + Q else a
                    val b = f[j] + t
                    f[j] = if (b >= Q) b - Q else b
                }
                start += 2 * len
            }
            len = len ushr 1
        }
    }

    private fun invNtt(f: IntArray) {
        var i = 127
        var len = 2
        while (len <= 128) {
            var start = 0
            while (start < 256) {
                val zeta = zetaNtt[i--]
                for (j in start until start + len) {
                    val t = f[j]
                    val s = t + f[j + len]
                    f[j] = if (s >= Q) s - Q else s
                    var diff = f[j + len] - t
                    if (diff < 0) diff += Q
                    f[j + len] = (zeta * diff) % Q
                }
                start += 2 * len
            }
            len = len shl 1
        }
        for (j in 0 until 256) f[j] = (f[j] * 3303) % Q
    }

    private fun multiplyNttsAdd(acc: IntArray, a: IntArray, b: IntArray) {
        for (i in 0 until 128) {
            val idx = 2 * i
            val a0 = a[idx]; val a1 = a[idx + 1]
            val b0 = b[idx]; val b1 = b[idx + 1]
            val c0 = (a0 * b0 + ((a1 * b1) % Q) * gammaMul[i]) % Q
            val c1 = (a0 * b1 + a1 * b0) % Q
            val s0 = acc[idx] + c0
            acc[idx] = if (s0 >= Q) s0 - Q else s0
            val s1 = acc[idx + 1] + c1
            acc[idx + 1] = if (s1 >= Q) s1 - Q else s1
        }
    }

    private fun polyAdd(dst: IntArray, src: IntArray) {
        for (i in 0 until 256) {
            val s = dst[i] + src[i]
            dst[i] = if (s >= Q) s - Q else s
        }
    }

    private fun polySub(dst: IntArray, src: IntArray) {
        for (i in 0 until 256) {
            val d = dst[i] - src[i]
            dst[i] = if (d < 0) d + Q else d
        }
    }

    private fun sampleNtt(rho: ByteArray, b1: Byte, b2: Byte): IntArray {
        val seed = ByteArray(34)
        System.arraycopy(rho, 0, seed, 0, 32)
        seed[32] = b1
        seed[33] = b2
        val xof = Sha3.Shake128Xof(seed)
        val a = IntArray(256)
        var j = 0
        while (j < 256) {
            val c0 = xof.nextByte()
            val c1 = xof.nextByte()
            val c2 = xof.nextByte()
            val d1 = c0 or ((c1 and 0x0F) shl 8)
            val d2 = (c1 ushr 4) or (c2 shl 4)
            if (d1 < Q) a[j++] = d1
            if (d2 < Q && j < 256) a[j++] = d2
        }
        return a
    }

    private fun samplePolyCbd2(sigma: ByteArray, nonce: Byte): IntArray {
        val prfIn = ByteArray(33)
        System.arraycopy(sigma, 0, prfIn, 0, 32)
        prfIn[32] = nonce
        val b = Sha3.shake256(prfIn, 128)
        val f = IntArray(256)
        for (i in 0 until 256) {
            val bitPos = 4 * i
            val byteVal = ((b[bitPos ushr 3].toInt() and 0xFF) ushr (bitPos and 7)) and 0x0F
            val x = (byteVal and 1) + ((byteVal ushr 1) and 1)
            val y = ((byteVal ushr 2) and 1) + ((byteVal ushr 3) and 1)
            val diff = x - y
            f[i] = if (diff < 0) diff + Q else diff
        }
        return f
    }

    private fun byteEncode(f: IntArray, d: Int): ByteArray {
        val out = ByteArray(32 * d)
        var bitBuf = 0
        var bitCnt = 0
        var outPos = 0
        val mask = (1 shl d) - 1
        for (i in 0 until 256) {
            bitBuf = bitBuf or ((f[i] and mask) shl bitCnt)
            bitCnt += d
            while (bitCnt >= 8) {
                out[outPos++] = (bitBuf and 0xFF).toByte()
                bitBuf = bitBuf ushr 8
                bitCnt -= 8
            }
        }
        return out
    }

    private fun byteDecode(data: ByteArray, offset: Int, d: Int, checkModQ: Boolean): IntArray? {
        val f = IntArray(256)
        var bitBuf = 0
        var bitCnt = 0
        var inPos = offset
        val mask = (1 shl d) - 1
        for (i in 0 until 256) {
            while (bitCnt < d) {
                bitBuf = bitBuf or ((data[inPos++].toInt() and 0xFF) shl bitCnt)
                bitCnt += 8
            }
            val v = bitBuf and mask
            bitBuf = bitBuf ushr d
            bitCnt -= d
            if (checkModQ && v >= Q) return null
            f[i] = if (d == 12) (v % Q) else v
        }
        return f
    }

    private fun kPkeKeyGen(d32: ByteArray): Pair<ByteArray, ByteArray> {
        val dWithK = ByteArray(33)
        System.arraycopy(d32, 0, dWithK, 0, 32)
        dWithK[32] = K.toByte()
        val g = Sha3.sha3_512(dWithK)
        val rho = g.copyOfRange(0, 32)
        val sigma = g.copyOfRange(32, 64)

        var n: Byte = 0
        val sHat = Array(K) { samplePolyCbd2(sigma, n++).also { ntt(it) } }
        val eHat = Array(K) { samplePolyCbd2(sigma, n++).also { ntt(it) } }

        val tHat = Array(K) { i ->
            val acc = IntArray(256)
            for (j in 0 until K) {
                val aij = sampleNtt(rho, j.toByte(), i.toByte())
                multiplyNttsAdd(acc, aij, sHat[j])
            }
            polyAdd(acc, eHat[i])
            acc
        }

        val ekPke = ByteArray(EK_SIZE)
        val dkPke = ByteArray(384 * K)
        for (i in 0 until K) {
            System.arraycopy(byteEncode(tHat[i], 12), 0, ekPke, i * 384, 384)
            System.arraycopy(byteEncode(sHat[i], 12), 0, dkPke, i * 384, 384)
        }
        System.arraycopy(rho, 0, ekPke, 384 * K, 32)
        return Pair(ekPke, dkPke)
    }

    private fun kPkeEncrypt(ekPke: ByteArray, m32: ByteArray, r32: ByteArray): ByteArray? {
        val tHat = Array(K) { i -> byteDecode(ekPke, i * 384, 12, true) ?: return null }
        val rho = ekPke.copyOfRange(384 * K, EK_SIZE)

        var n: Byte = 0
        val yHat = Array(K) { samplePolyCbd2(r32, n++).also { ntt(it) } }
        val e1 = Array(K) { samplePolyCbd2(r32, n++) }
        val e2 = samplePolyCbd2(r32, n)

        val ct = ByteArray(CT_SIZE)
        for (i in 0 until K) {
            val u = IntArray(256)
            for (j in 0 until K) {
                val aji = sampleNtt(rho, i.toByte(), j.toByte())
                multiplyNttsAdd(u, aji, yHat[j])
            }
            invNtt(u)
            polyAdd(u, e1[i])
            for (c in 0 until 256) u[c] = compress(u[c], 10)
            System.arraycopy(byteEncode(u, 10), 0, ct, i * 320, 320)
        }

        val v = IntArray(256)
        for (i in 0 until K) multiplyNttsAdd(v, tHat[i], yHat[i])
        invNtt(v)
        polyAdd(v, e2)
        val mu = byteDecode(m32, 0, 1, false)!!
        for (c in 0 until 256) mu[c] = decompress(mu[c], 1)
        polyAdd(v, mu)
        for (c in 0 until 256) v[c] = compress(v[c], 4)
        System.arraycopy(byteEncode(v, 4), 0, ct, 960, 128)
        return ct
    }

    private fun kPkeDecrypt(dkPke: ByteArray, ct: ByteArray): ByteArray {
        val sHat = Array(K) { i -> byteDecode(dkPke, i * 384, 12, false)!! }
        val uHat = Array(K) { i ->
            val u = byteDecode(ct, i * 320, 10, false)!!
            for (c in 0 until 256) u[c] = decompress(u[c], 10)
            ntt(u)
            u
        }
        val v = byteDecode(ct, 960, 4, false)!!
        for (c in 0 until 256) v[c] = decompress(v[c], 4)

        val su = IntArray(256)
        for (i in 0 until K) multiplyNttsAdd(su, sHat[i], uHat[i])
        invNtt(su)
        polySub(v, su)
        for (c in 0 until 256) v[c] = compress(v[c], 1)
        return byteEncode(v, 1)
    }

    fun generateSeed(): ByteArray = AesGcm.randomBytes(SEED_SIZE)

    fun keyGenFromSeed(seed64: ByteArray): Pair<ByteArray, ByteArray> {
        require(seed64.size == SEED_SIZE) { "ML-KEM-768 seed must be 64 bytes" }
        val d = seed64.copyOfRange(0, 32)
        val z = seed64.copyOfRange(32, 64)
        val (ekPke, dkPke) = kPkeKeyGen(d)
        val hEk = Sha3.sha3_256(ekPke)
        val dk = ByteArray(DK_SIZE)
        System.arraycopy(dkPke, 0, dk, 0, 1152)
        System.arraycopy(ekPke, 0, dk, 1152, 1184)
        System.arraycopy(hEk, 0, dk, 2336, 32)
        System.arraycopy(z, 0, dk, 2368, 32)
        return Pair(ekPke, dk)
    }

    fun validateEk(ek: ByteArray?): Boolean {
        if (ek == null || ek.size != EK_SIZE) return false
        for (i in 0 until K) {
            if (byteDecode(ek, i * 384, 12, true) == null) return false
        }
        return true
    }

    fun encaps(ek: ByteArray): Pair<ByteArray, ByteArray>? {
        return encapsDeterministic(ek, AesGcm.randomBytes(32))
    }

    fun encapsDeterministic(ek: ByteArray, m32: ByteArray): Pair<ByteArray, ByteArray>? {
        if (ek.size != EK_SIZE || m32.size != 32) return null
        val hEk = Sha3.sha3_256(ek)
        val kr = Sha3.sha3_512(m32, hEk)
        val k = kr.copyOfRange(0, 32)
        val r = kr.copyOfRange(32, 64)
        val ct = kPkeEncrypt(ek, m32, r) ?: return null
        return Pair(k, ct)
    }

    fun decaps(dk: ByteArray, ct: ByteArray): ByteArray {
        require(dk.size == DK_SIZE && ct.size == CT_SIZE) { "Invalid ML-KEM-768 dk or ct size" }
        val dkPke = dk.copyOfRange(0, 1152)
        val ekPke = dk.copyOfRange(1152, 2336)
        val hEk = dk.copyOfRange(2336, 2368)
        val z = dk.copyOfRange(2368, 2400)

        val mPrime = kPkeDecrypt(dkPke, ct)
        val krPrime = Sha3.sha3_512(mPrime, hEk)
        val kPrime = krPrime.copyOfRange(0, 32)
        val rPrime = krPrime.copyOfRange(32, 64)

        val zc = ByteArray(32 + CT_SIZE)
        System.arraycopy(z, 0, zc, 0, 32)
        System.arraycopy(ct, 0, zc, 32, CT_SIZE)
        val kBar = Sha3.shake256(zc, 32)

        val ctPrime = kPkeEncrypt(ekPke, mPrime, rPrime)
        var diff = if (ctPrime == null) 1 else 0
        if (ctPrime != null) {
            for (i in 0 until CT_SIZE) diff = diff or ((ct[i].toInt() xor ctPrime[i].toInt()) and 0xFF)
        }
        val isZero = (((diff or -diff) ushr 31) xor 1)
        val mask = (0 - isZero) and 0xFF
        val invMask = mask.inv() and 0xFF
        val out = ByteArray(32)
        for (i in 0 until 32) {
            out[i] = (((kPrime[i].toInt() and 0xFF) and mask) or ((kBar[i].toInt() and 0xFF) and invMask)).toByte()
        }
        return out
    }
}
