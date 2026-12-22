using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.IO;
using System.Text;

namespace Sotto.Crypto
{
    /// <summary>
    /// Zero-dependency native QR Code generator (Byte mode, ECC Level L, Versions 1..8 — up to 192 bytes).
    /// Renders crisp scannable Obsidian QR codes with quiet zone on Windows (identical to Android QrGen.kt).
    /// </summary>
    public static class QrGen
    {
        // Version 1..8 Level L: [totalCodewords, eccPerBlock, numBlocks, alignmentCenter]
        private static readonly int[][] VerInfo = new int[][]
        {
            null,
            new[] { 26, 7, 1, 0 },
            new[] { 44, 10, 1, 18 },
            new[] { 70, 15, 1, 22 },
            new[] { 100, 20, 1, 26 },
            new[] { 134, 26, 1, 30 },
            new[] { 172, 18, 2, 34 },
            new[] { 196, 20, 2, 22 },
            new[] { 242, 24, 2, 24 }
        };

        private static byte GfMul(int x, int y)
        {
            int z = 0;
            for (int i = 7; i >= 0; i--)
            {
                z = (z << 1) ^ ((z >> 7) * 0x11D);
                z ^= ((y >> i) & 1) * x;
            }
            return (byte)z;
        }

        private static byte[] RsDivisor(int deg)
        {
            byte[] res = new byte[deg];
            res[deg - 1] = 1;
            int root = 1;
            for (int i = 0; i < deg; i++)
            {
                for (int j = 0; j < deg; j++)
                {
                    res[j] = GfMul(res[j], root);
                    if (j + 1 < deg) res[j] ^= res[j + 1];
                }
                root = GfMul(root, 0x02);
            }
            return res;
        }

        private static byte[] RsRemainder(byte[] data, byte[] div)
        {
            byte[] res = new byte[div.Length];
            for (int i = 0; i < data.Length; i++)
            {
                byte factor = (byte)(data[i] ^ res[0]);
                Array.Copy(res, 1, res, 0, res.Length - 1);
                res[res.Length - 1] = 0;
                for (int j = 0; j < div.Length; j++) res[j] ^= GfMul(div[j], factor);
            }
            return res;
        }

        public static bool[,] Encode(string text)
        {
            byte[] data = Encoding.UTF8.GetBytes(text ?? "");
            int ver = 1;
            int dataCap = 0;
            for (; ver <= 8; ver++)
            {
                int cap = VerInfo[ver][0] - VerInfo[ver][1] * VerInfo[ver][2];
                if (data.Length + 2 <= cap) { dataCap = cap; break; }
            }
            if (ver > 8) throw new ArgumentException("QR text too long (max 190 bytes)");

            // Build bit buffer: Mode 0100 (byte) + 8-bit length + bytes + terminator + pad
            var bits = new List<int>(dataCap * 8);
            Action<int, int> putBits = (val, n) => { for (int i = n - 1; i >= 0; i--) bits.Add((val >> i) & 1); };
            putBits(4, 4);
            putBits(data.Length, 8);
            for (int i = 0; i < data.Length; i++) putBits(data[i], 8);
            int maxBits = dataCap * 8;
            for (int i = 0; i < 4 && bits.Count < maxBits; i++) bits.Add(0);
            while (bits.Count % 8 != 0) bits.Add(0);
            byte[] padBytes = new byte[] { 0xEC, 0x11 };
            int pi = 0;
            while (bits.Count < maxBits) { putBits(padBytes[pi & 1], 8); pi++; }

            byte[] codewords = new byte[dataCap];
            for (int i = 0; i < dataCap; i++)
            {
                int b = 0;
                for (int k = 0; k < 8; k++) b = (b << 1) | bits[i * 8 + k];
                codewords[i] = (byte)b;
            }

            // Interleave blocks + RS ECC
            int eccLen = VerInfo[ver][1], blocks = VerInfo[ver][2];
            int blockDataLen = dataCap / blocks;
            byte[] rsDiv = RsDivisor(eccLen);
            byte[][] dBlocks = new byte[blocks][];
            byte[][] eBlocks = new byte[blocks][];
            for (int b = 0; b < blocks; b++)
            {
                dBlocks[b] = new byte[blockDataLen];
                Buffer.BlockCopy(codewords, b * blockDataLen, dBlocks[b], 0, blockDataLen);
                eBlocks[b] = RsRemainder(dBlocks[b], rsDiv);
            }
            var finalBytes = new List<byte>(VerInfo[ver][0]);
            for (int i = 0; i < blockDataLen; i++) for (int b = 0; b < blocks; b++) finalBytes.Add(dBlocks[b][i]);
            for (int i = 0; i < eccLen; i++) for (int b = 0; b < blocks; b++) finalBytes.Add(eBlocks[b][i]);

            int sz = ver * 4 + 17;
            bool[,] mod = new bool[sz, sz];
            bool[,] isFn = new bool[sz, sz];

            Action<int, int, bool> setFn = (x, y, dark) => { if (x >= 0 && y >= 0 && x < sz && y < sz) { mod[y, x] = dark; isFn[y, x] = true; } };
            Action<int, int> drawFinder = (cx, cy) =>
            {
                for (int dy = -4; dy <= 4; dy++)
                    for (int dx = -4; dx <= 4; dx++)
                    {
                        int d = Math.Max(Math.Abs(dx), Math.Abs(dy));
                        setFn(cx + dx, cy + dy, d != 2 && d != 4);
                    }
            };
            drawFinder(3, 3);
            drawFinder(sz - 4, 3);
            drawFinder(3, sz - 4);

            // Timing patterns
            for (int i = 8; i < sz - 8; i++) { setFn(i, 6, (i & 1) == 0); setFn(6, i, (i & 1) == 0); }

            // Alignment patterns
            if (ver >= 2)
            {
                int[] pos = ver >= 7 ? new int[] { 6, VerInfo[ver][3], sz - 7 } : new int[] { 6, VerInfo[ver][3] };
                for (int a = 0; a < pos.Length; a++)
                    for (int b = 0; b < pos.Length; b++)
                    {
                        int cx = pos[a], cy = pos[b];
                        if ((cx == 6 && cy == 6) || (cx == 6 && cy == sz - 7) || (cx == sz - 7 && cy == 6)) continue;
                        for (int dy = -2; dy <= 2; dy++)
                            for (int dx = -2; dx <= 2; dx++)
                                setFn(cx + dx, cy + dy, Math.Max(Math.Abs(dx), Math.Abs(dy)) != 1);
                    }
            }

            // Reserve format info + dark module + version info (v7..v8)
            for (int i = 0; i <= 8; i++) { setFn(8, i, false); setFn(i, 8, false); }
            for (int i = sz - 8; i < sz; i++) { setFn(8, i, false); setFn(i, 8, false); }
            setFn(8, sz - 8, true);
            if (ver >= 7)
            {
                int rem = ver;
                for (int i = 0; i < 12; i++) rem = (rem << 1) ^ ((rem >> 11) * 0x1F25);
                int vbits = (ver << 12) | rem;
                for (int i = 0; i < 18; i++)
                {
                    bool d = ((vbits >> i) & 1) != 0;
                    int a = sz - 11 + (i % 3), b = i / 3;
                    setFn(a, b, d); setFn(b, a, d);
                }
            }

            // Place data bits (zigzag) + mask 0 ((x+y)%2 == 0)
            int bitPos = 0, totalDataBits = finalBytes.Count * 8;
            for (int right = sz - 1; right >= 1; right -= 2)
            {
                if (right == 6) right = 5;
                for (int vert = 0; vert < sz; vert++)
                {
                    for (int j = 0; j < 2; j++)
                    {
                        int x = right - j;
                        bool upward = (((right + 1) & 2) == 0);
                        int y = upward ? sz - 1 - vert : vert;
                        if (isFn[y, x]) continue;
                        bool dark = false;
                        if (bitPos < totalDataBits)
                            dark = ((finalBytes[bitPos >> 3] >> (7 - (bitPos & 7))) & 1) != 0;
                        bitPos++;
                        if (((x + y) & 1) == 0) dark = !dark;
                        mod[y, x] = dark;
                    }
                }
            }

            // Format bits for ECC Level L (01) + Mask 0 (000) -> 01000 -> BCH + XOR 0x5412 = 0x77C4
            int fmt = 0x77C4;
            for (int i = 0; i <= 5; i++) mod[i, 8] = ((fmt >> i) & 1) != 0;
            mod[7, 8] = ((fmt >> 6) & 1) != 0;
            mod[8, 8] = ((fmt >> 7) & 1) != 0;
            mod[8, 7] = ((fmt >> 8) & 1) != 0;
            for (int i = 9; i < 15; i++) mod[8, 14 - i] = ((fmt >> i) & 1) != 0;
            for (int i = 0; i < 8; i++) mod[8, sz - 1 - i] = ((fmt >> i) & 1) != 0;
            for (int i = 8; i < 15; i++) mod[sz - 15 + i, 8] = ((fmt >> i) & 1) != 0;
            mod[sz - 8, 8] = true;

            return mod;
        }

        public static byte[] RenderPng(string text, int pixelSize)
        {
            bool[,] m = Encode(text);
            int n = m.GetLength(0);
            int quiet = 4;
            int total = n + quiet * 2;
            int scale = Math.Max(3, pixelSize / total);
            int imgSz = total * scale;

            using (var bmp = new Bitmap(imgSz, imgSz, PixelFormat.Format32bppArgb))
            using (var g = Graphics.FromImage(bmp))
            {
                g.Clear(Color.White);
                using (var dark = new SolidBrush(Color.FromArgb(15, 20, 34)))
                {
                    for (int y = 0; y < n; y++)
                        for (int x = 0; x < n; x++)
                            if (m[y, x]) g.FillRectangle(dark, (x + quiet) * scale, (y + quiet) * scale, scale, scale);
                }
                using (var ms = new MemoryStream())
                {
                    bmp.Save(ms, ImageFormat.Png);
                    return ms.ToArray();
                }
            }
        }
    }
}
