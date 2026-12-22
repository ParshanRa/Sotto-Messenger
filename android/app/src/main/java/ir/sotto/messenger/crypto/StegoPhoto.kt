package ir.sotto.messenger.crypto

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RadialGradient
import android.graphics.Shader
import android.graphics.Typeface
import java.io.ByteArrayOutputStream
import java.util.zip.CRC32

/**
 * Steganographic Invite Photo («عکسِ دعوتِ نامرئی»):
 * Hides an Obsidian PC3 invite invisibly inside PNG RGB LSBs (magic "OBS3" + 4B BE len + 4B BE CRC32).
 * 100% byte-for-byte compatible with Obsidian Windows StegoPhoto.cs!
 */
object StegoPhoto {
    private val MAGIC = byteArrayOf('O'.code.toByte(), 'B'.code.toByte(), 'S'.code.toByte(), '3'.code.toByte())

    private fun crc32(data: ByteArray): Long {
        val c = CRC32()
        c.update(data)
        return c.value and 0xFFFFFFFFL
    }

    /** Generates a dark Obsidian Crystal art postcard PNG with an invisible embedded invite. */
    fun createStegoPostcardPng(payloadText: String, subtitle: String = "کارت هنری آبسیدین"): ByteArray {
        val w = 540
        val h = 340
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)

        val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = LinearGradient(0f, 0f, w.toFloat(), h.toFloat(), Color.rgb(11, 14, 24), Color.rgb(24, 18, 48), Shader.TileMode.CLAMP)
        }
        c.drawRect(0f, 0f, w.toFloat(), h.toFloat(), bgPaint)

        val glowPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            shader = RadialGradient(270f, 140f, 160f, Color.argb(105, 124, 92, 255), Color.argb(0, 124, 92, 255), Shader.TileMode.CLAMP)
        }
        c.drawCircle(270f, 140f, 160f, glowPaint)

        fun facet(pts: List<Pair<Float, Float>>, col: Int) {
            val p = Path()
            pts.forEachIndexed { idx, (x, y) -> if (idx == 0) p.moveTo(x, y) else p.lineTo(x, y) }
            p.close()
            c.drawPath(p, Paint(Paint.ANTI_ALIAS_FLAG).apply { color = col; style = Paint.Style.FILL })
        }
        val top = 270f to 52f
        val ul = 204f to 118f
        val ur = 336f to 118f
        val ll = 216f to 198f
        val lr = 324f to 198f
        val bot = 270f to 242f
        val mt = 270f to 130f
        val mb = 270f to 182f
        val il = 240f to 156f
        val ir = 300f to 156f

        facet(listOf(top, ul, il, mt), Color.rgb(167, 139, 250))
        facet(listOf(top, mt, ir, ur), Color.rgb(99, 102, 241))
        facet(listOf(ul, ll, il), Color.rgb(67, 56, 202))
        facet(listOf(ur, ir, lr), Color.rgb(49, 46, 129))
        facet(listOf(mt, ir, mb, il), Color.rgb(221, 214, 254))
        facet(listOf(il, mb, bot, ll), Color.rgb(79, 70, 229))
        facet(listOf(ir, lr, bot, mb), Color.rgb(30, 27, 75))

        val titlePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(238, 242, 250)
            textSize = 26f
            typeface = Typeface.DEFAULT_BOLD
            textAlign = Paint.Align.CENTER
        }
        val subPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.rgb(156, 168, 194)
            textSize = 16f
            textAlign = Paint.Align.CENTER
        }
        c.drawText("OBSIDIAN", 270f, 278f, titlePaint)
        c.drawText(subtitle.ifBlank { "کارت هنری آبسیدین" }, 270f, 306f, subPaint)

        embedIntoBitmap(bmp, payloadText.toByteArray(Charsets.UTF_8))
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
        bmp.recycle()
        return out.toByteArray()
    }

    /** Embeds an invite invisibly into ANY user-chosen image bytes and outputs a lossless PNG. */
    fun embedIntoImageBytes(srcBytes: ByteArray, payloadText: String): ByteArray {
        val opts = BitmapFactory.Options().apply { inMutable = true; inPreferredConfig = Bitmap.Config.ARGB_8888; inPremultiplied = false }
        val decoded = BitmapFactory.decodeByteArray(srcBytes, 0, srcBytes.size, opts)
            ?: throw IllegalArgumentException("تصویر قابل خواندن نیست")
        val bmp = if (decoded.isMutable && decoded.config == Bitmap.Config.ARGB_8888) decoded
        else decoded.copy(Bitmap.Config.ARGB_8888, true).also { decoded.recycle() }

        embedIntoBitmap(bmp, payloadText.toByteArray(Charsets.UTF_8))
        val out = ByteArrayOutputStream()
        bmp.compress(Bitmap.CompressFormat.PNG, 100, out)
        bmp.recycle()
        return out.toByteArray()
    }

    private fun embedIntoBitmap(bmp: Bitmap, payload: ByteArray) {
        val pkt = ByteArray(12 + payload.size)
        System.arraycopy(MAGIC, 0, pkt, 0, 4)
        pkt[4] = ((payload.size ushr 24) and 0xFF).toByte()
        pkt[5] = ((payload.size ushr 16) and 0xFF).toByte()
        pkt[6] = ((payload.size ushr 8) and 0xFF).toByte()
        pkt[7] = (payload.size and 0xFF).toByte()
        val crc = crc32(payload)
        pkt[8] = ((crc ushr 24) and 0xFF).toByte()
        pkt[9] = ((crc ushr 16) and 0xFF).toByte()
        pkt[10] = ((crc ushr 8) and 0xFF).toByte()
        pkt[11] = (crc and 0xFF).toByte()
        System.arraycopy(payload, 0, pkt, 12, payload.size)

        val totalBits = pkt.size * 8
        val w = bmp.width
        val h = bmp.height
        require(totalBits <= w * h * 3) { "تصویر برای جاسازی دعوت‌نامه بیش از حد کوچک است" }

        val pxCount = (totalBits + 2) / 3
        val rows = (pxCount + w - 1) / w
        val pixels = IntArray(rows * w)
        bmp.getPixels(pixels, 0, w, 0, 0, w, rows)

        var bitIdx = 0
        for (i in 0 until pxCount) {
            val px = pixels[i]
            var r = (px ushr 16) and 0xFF
            var g = (px ushr 8) and 0xFF
            var b = px and 0xFF
            if (bitIdx < totalBits) {
                val bit = (pkt[bitIdx ushr 3].toInt() ushr (7 - (bitIdx and 7))) and 1
                r = (r and 0xFE) or bit
                bitIdx++
            }
            if (bitIdx < totalBits) {
                val bit = (pkt[bitIdx ushr 3].toInt() ushr (7 - (bitIdx and 7))) and 1
                g = (g and 0xFE) or bit
                bitIdx++
            }
            if (bitIdx < totalBits) {
                val bit = (pkt[bitIdx ushr 3].toInt() ushr (7 - (bitIdx and 7))) and 1
                b = (b and 0xFE) or bit
                bitIdx++
            }
            pixels[i] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
        }
        bmp.setPixels(pixels, 0, w, 0, 0, w, rows)
    }

    fun extractFromPngBytes(pngBytes: ByteArray): String? {
        if (pngBytes.size < 64) return null
        val opts = BitmapFactory.Options().apply { inPreferredConfig = Bitmap.Config.ARGB_8888; inPremultiplied = false }
        val bmp = BitmapFactory.decodeByteArray(pngBytes, 0, pngBytes.size, opts) ?: return null
        return try {
            extractFromBitmap(bmp)
        } finally {
            bmp.recycle()
        }
    }

    private fun extractFromBitmap(bmp: Bitmap): String? {
        val w = bmp.width
        val h = bmp.height
        val maxBits = w * h * 3
        if (maxBits < 96) return null

        fun readBytes(byteOffset: Int, byteCount: Int): ByteArray? {
            val startBit = byteOffset * 8
            val endBit = startBit + byteCount * 8
            if (endBit > maxBits) return null
            val out = ByteArray(byteCount)
            for (bi in startBit until endBit) {
                val px = bi / 3
                val ch = bi % 3
                val col = bmp.getPixel(px % w, px / w)
                val bit = when (ch) {
                    0 -> (col ushr 16) and 1
                    1 -> (col ushr 8) and 1
                    else -> col and 1
                }
                val rel = bi - startBit
                out[rel ushr 3] = (out[rel ushr 3].toInt() or (bit shl (7 - (rel and 7)))).toByte()
            }
            return out
        }

        val hdr = readBytes(0, 12) ?: return null
        if (hdr[0] != MAGIC[0] || hdr[1] != MAGIC[1] || hdr[2] != MAGIC[2] || hdr[3] != MAGIC[3]) return null
        val len = ((hdr[4].toInt() and 0xFF) shl 24) or
            ((hdr[5].toInt() and 0xFF) shl 16) or
            ((hdr[6].toInt() and 0xFF) shl 8) or
            (hdr[7].toInt() and 0xFF)
        if (len <= 0 || len > 32768) return null
        val wantCrc = ((hdr[8].toLong() and 0xFF) shl 24) or
            ((hdr[9].toLong() and 0xFF) shl 16) or
            ((hdr[10].toLong() and 0xFF) shl 8) or
            (hdr[11].toLong() and 0xFF)

        val payload = readBytes(12, len) ?: return null
        if (crc32(payload) != wantCrc) return null
        return String(payload, Charsets.UTF_8)
    }
}
