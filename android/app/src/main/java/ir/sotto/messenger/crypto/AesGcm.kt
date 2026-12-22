package ir.sotto.messenger.crypto

import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Native Android JCA AES-256-GCM + SHA-256 + HMAC-SHA256 + HKDF-SHA256. */
object AesGcm {
    private val rng = SecureRandom()

    fun randomBytes(n: Int): ByteArray = ByteArray(n).also { rng.nextBytes(it) }

    fun sha256(vararg parts: ByteArray): ByteArray {
        val md = MessageDigest.getInstance("SHA-256")
        for (p in parts) if (p.isNotEmpty()) md.update(p)
        return md.digest()
    }

    fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal(data)
    }

    fun hkdfSha256(ikm: ByteArray, salt: ByteArray?, info: ByteArray?, outLen: Int): ByteArray {
        val s = if (salt == null || salt.isEmpty()) ByteArray(32) else salt
        val inf = info ?: ByteArray(0)
        val prk = hmacSha256(s, ikm)
        val out = ByteArray(outLen)
        var prev = ByteArray(0)
        var offset = 0
        var counter = 1
        while (offset < outLen) {
            val inp = ByteArray(prev.size + inf.size + 1)
            System.arraycopy(prev, 0, inp, 0, prev.size)
            System.arraycopy(inf, 0, inp, prev.size, inf.size)
            inp[inp.size - 1] = counter.toByte()
            counter++
            prev = hmacSha256(prk, inp)
            val take = minOf(prev.size, outLen - offset)
            System.arraycopy(prev, 0, out, offset, take)
            offset += take
        }
        return out
    }

    fun seal(key: ByteArray, nonce: ByteArray, plaintext: ByteArray, aad: ByteArray?): ByteArray {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        if (aad != null && aad.isNotEmpty()) c.updateAAD(aad)
        return c.doFinal(plaintext)
    }

    fun constantTimeEquals(a: ByteArray?, b: ByteArray?): Boolean {
        if (a == null || b == null || a.size != b.size) return false
        var diff = 0
        for (i in a.indices) diff = diff or (a[i].toInt() xor b[i].toInt())
        return diff == 0
    }

    fun open(key: ByteArray, nonce: ByteArray, ctWithTag: ByteArray, aad: ByteArray?): ByteArray? {
        return try {
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
            if (aad != null && aad.isNotEmpty()) c.updateAAD(aad)
            c.doFinal(ctWithTag)
        } catch (_: Exception) {
            null
        }
    }
}
