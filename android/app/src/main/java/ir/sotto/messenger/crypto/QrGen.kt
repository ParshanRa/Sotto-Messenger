package ir.sotto.messenger.crypto

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import kotlin.math.abs

/**
 * Zero-dependency native QR Code generator (Byte mode, ECC Level L, Versions 1..8 — up to 190 bytes).
 * Identical encoder to Windows QrGen.cs.
 */
object QrGen {
    private val VER_INFO = arrayOf(
        intArrayOf(),
        intArrayOf(26, 7, 1, 0),
        intArrayOf(44, 10, 1, 18),
        intArrayOf(70, 15, 1, 22),
        intArrayOf(100, 20, 1, 26),
        intArrayOf(134, 26, 1, 30),
        intArrayOf(172, 18, 2, 34),
        intArrayOf(196, 20, 2, 22),
        intArrayOf(242, 24, 2, 24)
    )

    private fun gfMul(x: Int, y: Int): Int {
        var z = 0
        for (i in 7 downTo 0) {
            z = (z shl 1) xor ((z ushr 7) * 0x11D)
            z = z xor (((y ushr i) and 1) * x)
        }
        return z and 0xFF
    }

    private fun rsDivisor(deg: Int): IntArray {
        val res = IntArray(deg)
        res[deg - 1] = 1
        var root = 1
        for (i in 0 until deg) {
            for (j in 0 until deg) {
                res[j] = gfMul(res[j], root)
                if (j + 1 < deg) res[j] = res[j] xor res[j + 1]
            }
            root = gfMul(root, 0x02)
        }
        return res
    }

    private fun rsRemainder(data: IntArray, div: IntArray): IntArray {
        val res = IntArray(div.size)
        for (b in data) {
            val factor = b xor res[0]
            System.arraycopy(res, 1, res, 0, res.size - 1)
            res[res.size - 1] = 0
            for (j in div.indices) res[j] = res[j] xor gfMul(div[j], factor)
        }
        return res
    }

    fun encode(text: String): Array<BooleanArray> {
        val data = text.toByteArray(Charsets.UTF_8)
        var ver = 1
        var dataCap = 0
        while (ver <= 8) {
            val cap = VER_INFO[ver][0] - VER_INFO[ver][1] * VER_INFO[ver][2]
            if (data.size + 2 <= cap) {
                dataCap = cap
                break
            }
            ver++
        }
        require(ver <= 8) { "متن QR بیش از حد طولانی است" }

        val bits = ArrayList<Int>(dataCap * 8)
        fun putBits(v: Int, n: Int) {
            for (i in n - 1 downTo 0) bits.add((v ushr i) and 1)
        }
        putBits(4, 4)
        putBits(data.size, 8)
        for (b in data) putBits(b.toInt() and 0xFF, 8)
        val maxBits = dataCap * 8
        var t = 0
        while (t < 4 && bits.size < maxBits) { bits.add(0); t++ }
        while (bits.size % 8 != 0) bits.add(0)
        val pad = intArrayOf(0xEC, 0x11)
        var pi = 0
        while (bits.size < maxBits) { putBits(pad[pi and 1], 8); pi++ }

        val codewords = IntArray(dataCap)
        for (i in 0 until dataCap) {
            var b = 0
            for (k in 0 until 8) b = (b shl 1) or bits[i * 8 + k]
            codewords[i] = b
        }

        val eccLen = VER_INFO[ver][1]
        val blocks = VER_INFO[ver][2]
        val blockDataLen = dataCap / blocks
        val rsDiv = rsDivisor(eccLen)
        val dBlocks = Array(blocks) { b -> codewords.copyOfRange(b * blockDataLen, (b + 1) * blockDataLen) }
        val eBlocks = Array(blocks) { b -> rsRemainder(dBlocks[b], rsDiv) }

        val finalBytes = ArrayList<Int>(VER_INFO[ver][0])
        for (i in 0 until blockDataLen) for (b in 0 until blocks) finalBytes.add(dBlocks[b][i])
        for (i in 0 until eccLen) for (b in 0 until blocks) finalBytes.add(eBlocks[b][i])

        val sz = ver * 4 + 17
        val mod = Array(sz) { BooleanArray(sz) }
        val isFn = Array(sz) { BooleanArray(sz) }

        fun setFn(x: Int, y: Int, dark: Boolean) {
            if (x in 0 until sz && y in 0 until sz) {
                mod[y][x] = dark
                isFn[y][x] = true
            }
        }
        fun drawFinder(cx: Int, cy: Int) {
            for (dy in -4..4) for (dx in -4..4) {
                val d = maxOf(abs(dx), abs(dy))
                setFn(cx + dx, cy + dy, d != 2 && d != 4)
            }
        }
        drawFinder(3, 3)
        drawFinder(sz - 4, 3)
        drawFinder(3, sz - 4)

        for (i in 8 until sz - 8) {
            setFn(i, 6, (i and 1) == 0)
            setFn(6, i, (i and 1) == 0)
        }

        if (ver >= 2) {
            val pos = if (ver >= 7) intArrayOf(6, VER_INFO[ver][3], sz - 7) else intArrayOf(6, VER_INFO[ver][3])
            for (cx in pos) for (cy in pos) {
                if ((cx == 6 && cy == 6) || (cx == 6 && cy == sz - 7) || (cx == sz - 7 && cy == 6)) continue
                for (dy in -2..2) for (dx in -2..2) {
                    setFn(cx + dx, cy + dy, maxOf(abs(dx), abs(dy)) != 1)
                }
            }
        }

        for (i in 0..8) { setFn(8, i, false); setFn(i, 8, false) }
        for (i in sz - 8 until sz) { setFn(8, i, false); setFn(i, 8, false) }
        setFn(8, sz - 8, true)
        if (ver >= 7) {
            var rem = ver
            for (i in 0 until 12) rem = (rem shl 1) xor ((rem ushr 11) * 0x1F25)
            val vbits = (ver shl 12) or rem
            for (i in 0 until 18) {
                val d = ((vbits ushr i) and 1) != 0
                val a = sz - 11 + (i % 3)
                val b = i / 3
                setFn(a, b, d)
                setFn(b, a, d)
            }
        }

        var bitPos = 0
        val totalDataBits = finalBytes.size * 8
        var right = sz - 1
        while (right >= 1) {
            if (right == 6) right = 5
            for (vert in 0 until sz) {
                for (j in 0 until 2) {
                    val x = right - j
                    val upward = (((right + 1) and 2) == 0)
                    val y = if (upward) sz - 1 - vert else vert
                    if (isFn[y][x]) continue
                    var dark = false
                    if (bitPos < totalDataBits) {
                        dark = ((finalBytes[bitPos ushr 3] ushr (7 - (bitPos and 7))) and 1) != 0
                    }
                    bitPos++
                    if (((x + y) and 1) == 0) dark = !dark
                    mod[y][x] = dark
                }
            }
            right -= 2
        }

        val fmt = 0x77C4
        for (i in 0..5) mod[i][8] = ((fmt ushr i) and 1) != 0
        mod[7][8] = ((fmt ushr 6) and 1) != 0
        mod[8][8] = ((fmt ushr 7) and 1) != 0
        mod[8][7] = ((fmt ushr 8) and 1) != 0
        for (i in 9 until 15) mod[8][14 - i] = ((fmt ushr i) and 1) != 0
        for (i in 0 until 8) mod[8][sz - 1 - i] = ((fmt ushr i) and 1) != 0
        for (i in 8 until 15) mod[sz - 15 + i][8] = ((fmt ushr i) and 1) != 0
        mod[sz - 8][8] = true

        return mod
    }

    fun renderBitmap(text: String, pixelSize: Int = 360): Bitmap {
        val m = encode(text)
        val n = m.size
        val quiet = 4
        val total = n + quiet * 2
        val scale = maxOf(4, pixelSize / total)
        val imgSz = total * scale

        val bmp = Bitmap.createBitmap(imgSz, imgSz, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bmp)
        canvas.drawColor(Color.WHITE)
        val dark = Paint().apply { color = Color.rgb(15, 20, 34); style = Paint.Style.FILL }
        for (y in 0 until n) {
            for (x in 0 until n) {
                if (m[y][x]) {
                    val l = ((x + quiet) * scale).toFloat()
                    val t = ((y + quiet) * scale).toFloat()
                    canvas.drawRect(l, t, l + scale, t + scale, dark)
                }
            }
        }
        return bmp
    }
}
