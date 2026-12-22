package ir.sotto.messenger.audio

import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.sin

/**
 * Acoustic Crystal Chime («نغمهٔ آبسیدین»):
 * 16-FSK crystal-tone modem at 16 kHz 16-bit mono PCM (1400..3050 Hz — phone-call & speaker/mic safe!).
 * Byte-for-byte compatible with Obsidian Windows AcousticChime.cs!
 */
object AcousticChime {
    const val SAMPLE_RATE = 16000
    const val SYMBOL_SAMPLES = 640 // 40 ms per crystal tone
    private const val SYNC_FREQ_A = 1100.0
    private const val SYNC_FREQ_B = 1250.0
    private val DATA_FREQS = DoubleArray(16) { i -> 1400.0 + i * 110.0 } // 1400..3050 Hz

    private fun crc16(data: ByteArray): Int {
        var crc = 0xFFFF
        for (b in data) {
            crc = crc xor ((b.toInt() and 0xFF) shl 8)
            for (bit in 0 until 8) {
                crc = if ((crc and 0x8000) != 0) ((crc shl 1) xor 0x1021) and 0xFFFF else (crc shl 1) and 0xFFFF
            }
        }
        return crc
    }

    private fun appendTone(dst: ShortArray, offset: Int, freq: Double, amp: Double) {
        val twoPiF = 2.0 * PI * freq / SAMPLE_RATE
        val edge = SYMBOL_SAMPLES / 8
        for (n in 0 until SYMBOL_SAMPLES) {
            val env = when {
                n < edge -> 0.5 * (1.0 - cos(PI * n / edge))
                n >= SYMBOL_SAMPLES - edge -> 0.5 * (1.0 - cos(PI * (SYMBOL_SAMPLES - 1 - n) / edge))
                else -> 1.0
            }
            val s = sin(twoPiF * n) * env * amp
            dst[offset + n] = (s * 28000.0).toInt().toShort()
        }
    }

    /** Encodes UTF-8 invite string (1..120 bytes) into 16 kHz 16-bit mono PCM bytes. */
    fun encodeToPcm(text: String): ByteArray {
        val payload = text.trim().toByteArray(Charsets.UTF_8)
        require(payload.isNotEmpty() && payload.size <= 120) { "دعوت صوتی باید بین ۱ تا ۱۲۰ بایت باشد" }

        val frame = ByteArray(1 + payload.size + 2)
        frame[0] = payload.size.toByte()
        System.arraycopy(payload, 0, frame, 1, payload.size)
        val crc = crc16(payload)
        frame[1 + payload.size] = ((crc ushr 8) and 0xFF).toByte()
        frame[2 + payload.size] = (crc and 0xFF).toByte()

        val totalSymbols = 4 + frame.size * 2 + 2
        val samples = ShortArray(totalSymbols * SYMBOL_SAMPLES)
        var sym = 0
        appendTone(samples, (sym++) * SYMBOL_SAMPLES, SYNC_FREQ_A, 0.95)
        appendTone(samples, (sym++) * SYMBOL_SAMPLES, SYNC_FREQ_B, 0.95)
        appendTone(samples, (sym++) * SYMBOL_SAMPLES, SYNC_FREQ_A, 0.95)
        appendTone(samples, (sym++) * SYMBOL_SAMPLES, SYNC_FREQ_B, 0.95)

        for (b in frame) {
            val v = b.toInt() and 0xFF
            appendTone(samples, (sym++) * SYMBOL_SAMPLES, DATA_FREQS[(v ushr 4) and 0x0F], 0.9)
            appendTone(samples, (sym++) * SYMBOL_SAMPLES, DATA_FREQS[v and 0x0F], 0.9)
        }

        val bb = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        for (s in samples) bb.putShort(s)
        return bb.array()
    }

    fun encodeToWav(text: String): ByteArray = AndroidAudio.wrapWav(encodeToPcm(text))

    private fun goertzelMag(samples: ShortArray, offset: Int, len: Int, freq: Double): Double {
        val omega = 2.0 * PI * freq / SAMPLE_RATE
        val coeff = 2.0 * cos(omega)
        var s0: Double
        var s1 = 0.0
        var s2 = 0.0
        val end = offset + len
        for (i in offset until end) {
            s0 = samples[i].toDouble() + coeff * s1 - s2
            s2 = s1
            s1 = s0
        }
        return s1 * s1 + s2 * s2 - coeff * s1 * s2
    }

    private fun detectNibble(samples: ShortArray, offset: Int): Int {
        var best = 0
        var bestMag = -1.0
        val trim = SYMBOL_SAMPLES / 10
        val start = offset + trim
        val len = SYMBOL_SAMPLES - 2 * trim
        for (i in 0 until 16) {
            val m = goertzelMag(samples, start, len, DATA_FREQS[i])
            if (m > bestMag) {
                bestMag = m
                best = i
            }
        }
        return best
    }

    private fun isSyncTone(samples: ShortArray, offset: Int, targetFreq: Double): Boolean {
        val trim = SYMBOL_SAMPLES / 10
        val start = offset + trim
        val len = SYMBOL_SAMPLES - 2 * trim
        val target = goertzelMag(samples, start, len, targetFreq)
        val other = goertzelMag(samples, start, len, if (targetFreq == SYNC_FREQ_A) SYNC_FREQ_B else SYNC_FREQ_A)
        val data0 = goertzelMag(samples, start, len, DATA_FREQS[0])
        return target > 1e6 && target > other * 2.0 && target > data0 * 1.6
    }

    fun decodeFromPcm(pcmBytes: ByteArray): String? {
        if (pcmBytes.size < SYMBOL_SAMPLES * 12 * 2) return null
        val nSamples = pcmBytes.size / 2
        val samples = ShortArray(nSamples)
        ByteBuffer.wrap(pcmBytes, 0, nSamples * 2).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(samples)

        // Auto Gain Control (AGC): normalize quiet real-world mic recordings up to full scale
        var peak = 0
        for (i in 0 until nSamples) {
            val a = kotlin.math.abs(samples[i].toInt())
            if (a > peak) peak = a
        }
        if (peak in 41..17999) {
            val gain = minOf(40.0, 26000.0 / peak)
            for (i in 0 until nSamples) {
                val v = (samples[i] * gain).toInt().coerceIn(-32767, 32767)
                samples[i] = v.toShort()
            }
        }

        val step = SYMBOL_SAMPLES / 4
        val maxStart = nSamples - SYMBOL_SAMPLES * 10
        var pos = 0
        while (pos <= maxStart) {
            if (isSyncTone(samples, pos, SYNC_FREQ_A) &&
                isSyncTone(samples, pos + SYMBOL_SAMPLES, SYNC_FREQ_B) &&
                isSyncTone(samples, pos + 2 * SYMBOL_SAMPLES, SYNC_FREQ_A) &&
                isSyncTone(samples, pos + 3 * SYMBOL_SAMPLES, SYNC_FREQ_B)
            ) {
                var bestPos = pos
                var bestScore = -1.0
                val loOff = maxOf(0, pos - step)
                val hiOff = minOf(maxStart, pos + step)
                var cand = loOff
                while (cand <= hiOff) {
                    val sc = goertzelMag(samples, cand, SYMBOL_SAMPLES, SYNC_FREQ_A) +
                        goertzelMag(samples, cand + SYMBOL_SAMPLES, SYMBOL_SAMPLES, SYNC_FREQ_B)
                    if (sc > bestScore) {
                        bestScore = sc
                        bestPos = cand
                    }
                    cand += 32
                }
                val decoded = tryDecodeAt(samples, bestPos + 4 * SYMBOL_SAMPLES)
                if (decoded != null) return decoded
            }
            pos += step
        }
        return null
    }

    fun decodeFromWav(wavBytes: ByteArray): String? = decodeFromPcm(AndroidAudio.extractPcmFromWav(wavBytes))

    private fun tryDecodeAt(samples: ShortArray, dataStart: Int): String? {
        if (dataStart + 2 * SYMBOL_SAMPLES > samples.size) return null
        val lenHi = detectNibble(samples, dataStart)
        val lenLo = detectNibble(samples, dataStart + SYMBOL_SAMPLES)
        val payloadLen = (lenHi shl 4) or lenLo
        if (payloadLen < 1 || payloadLen > 120) return null

        val needSymbols = (1 + payloadLen + 2) * 2
        if (dataStart + needSymbols * SYMBOL_SAMPLES > samples.size) return null

        val payload = ByteArray(payloadLen)
        var sym = 2
        for (i in 0 until payloadLen) {
            val h = detectNibble(samples, dataStart + (sym++) * SYMBOL_SAMPLES)
            val l = detectNibble(samples, dataStart + (sym++) * SYMBOL_SAMPLES)
            payload[i] = ((h shl 4) or l).toByte()
        }
        val cHi = (detectNibble(samples, dataStart + (sym++) * SYMBOL_SAMPLES) shl 4) or
            detectNibble(samples, dataStart + (sym++) * SYMBOL_SAMPLES)
        val cLo = (detectNibble(samples, dataStart + (sym++) * SYMBOL_SAMPLES) shl 4) or
            detectNibble(samples, dataStart + (sym++) * SYMBOL_SAMPLES)
        val gotCrc = (cHi shl 8) or cLo
        if (gotCrc != crc16(payload)) return null
        return String(payload, Charsets.UTF_8)
    }
}
