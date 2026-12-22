using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Text;

namespace Sotto.Crypto
{
    /// <summary>
    /// Steganographic Invite Photo («عکسِ دعوتِ نامرئی»):
    /// Hides an Obsidian PC3 invite invisibly inside PNG RGB LSBs (magic "OBS3" + length + CRC32).
    /// Byte-for-byte compatible with Android Kotlin StegoPhoto.kt!
    /// </summary>
    public static class StegoPhoto
    {
        private static readonly byte[] Magic = new byte[] { (byte)'O', (byte)'B', (byte)'S', (byte)'3' };

        private static uint Crc32(byte[] data)
        {
            uint crc = 0xFFFFFFFF;
            for (int i = 0; i < data.Length; i++)
            {
                crc ^= data[i];
                for (int b = 0; b < 8; b++)
                    crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320u : (crc >> 1);
            }
            return ~crc;
        }

        /// <summary>Generates a sleek dark Obsidian Crystal art postcard with an invisible embedded invite.</summary>
        public static byte[] CreateStegoPostcardPng(string payloadText, string subtitle)
        {
            using (var bmp = new Bitmap(540, 340, PixelFormat.Format32bppArgb))
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                using (var bg = new LinearGradientBrush(new Rectangle(0, 0, 540, 340), Color.FromArgb(11, 14, 24), Color.FromArgb(24, 18, 48), 35f))
                    g.FillRectangle(bg, 0, 0, 540, 340);

                // Soft ambient aurora glow
                using (var gp = new GraphicsPath())
                {
                    gp.AddEllipse(130, 30, 280, 220);
                    using (var pgb = new PathGradientBrush(gp))
                    {
                        pgb.CenterColor = Color.FromArgb(90, 124, 92, 255);
                        pgb.SurroundColors = new Color[] { Color.FromArgb(0, 124, 92, 255) };
                        g.FillEllipse(pgb, 130, 30, 280, 220);
                    }
                }

                // Subtle geometric diamond facets
                Action<PointF[], Color> facet = (pts, col) =>
                {
                    using (var br = new SolidBrush(col)) g.FillPolygon(br, pts);
                };
                PointF top = new PointF(270, 52), ul = new PointF(204, 118), ur = new PointF(336, 118);
                PointF ll = new PointF(216, 198), lr = new PointF(324, 198), bot = new PointF(270, 242);
                PointF mt = new PointF(270, 130), mb = new PointF(270, 182), il = new PointF(240, 156), ir = new PointF(300, 156);

                facet(new[] { top, ul, il, mt }, Color.FromArgb(167, 139, 250));
                facet(new[] { top, mt, ir, ur }, Color.FromArgb(99, 102, 241));
                facet(new[] { ul, ll, il }, Color.FromArgb(67, 56, 202));
                facet(new[] { ur, ir, lr }, Color.FromArgb(49, 46, 129));
                facet(new[] { mt, ir, mb, il }, Color.FromArgb(221, 214, 254));
                facet(new[] { il, mb, bot, ll }, Color.FromArgb(79, 70, 229));
                facet(new[] { ir, lr, bot, mb }, Color.FromArgb(30, 27, 75));

                using (var fTitle = new Font("Segoe UI", 16f, FontStyle.Bold))
                using (var fSub = new Font("Segoe UI", 10.5f, FontStyle.Regular))
                using (var brT = new SolidBrush(Color.FromArgb(238, 242, 250)))
                using (var brS = new SolidBrush(Color.FromArgb(156, 168, 194)))
                {
                    var sf = new StringFormat { Alignment = StringAlignment.Center };
                    g.DrawString("OBSIDIAN", fTitle, brT, new RectangleF(0, 256, 540, 30), sf);
                    g.DrawString(string.IsNullOrWhiteSpace(subtitle) ? "کارت هنری آبسیدین" : subtitle, fSub, brS, new RectangleF(0, 288, 540, 26), sf);
                }

                EmbedIntoBitmap(bmp, Encoding.UTF8.GetBytes(payloadText));
                using (var ms = new MemoryStream())
                {
                    bmp.Save(ms, ImageFormat.Png);
                    return ms.ToArray();
                }
            }
        }

        /// <summary>Embeds an invite invisibly into ANY user-chosen image and outputs a lossless PNG.</summary>
        public static byte[] EmbedIntoImageFile(string imagePath, string payloadText)
        {
            using (var src = new Bitmap(imagePath))
            using (var bmp = new Bitmap(src.Width, src.Height, PixelFormat.Format32bppArgb))
            {
                using (var g = Graphics.FromImage(bmp)) g.DrawImage(src, 0, 0, src.Width, src.Height);
                EmbedIntoBitmap(bmp, Encoding.UTF8.GetBytes(payloadText));
                using (var ms = new MemoryStream())
                {
                    bmp.Save(ms, ImageFormat.Png);
                    return ms.ToArray();
                }
            }
        }

        private static void EmbedIntoBitmap(Bitmap bmp, byte[] payload)
        {
            // Packet: [OBS3 (4B)][len (4B BE)][crc32 (4B BE)][payload]
            byte[] pkt = new byte[12 + payload.Length];
            Buffer.BlockCopy(Magic, 0, pkt, 0, 4);
            pkt[4] = (byte)(payload.Length >> 24);
            pkt[5] = (byte)(payload.Length >> 16);
            pkt[6] = (byte)(payload.Length >> 8);
            pkt[7] = (byte)(payload.Length & 255);
            uint crc = Crc32(payload);
            pkt[8] = (byte)(crc >> 24);
            pkt[9] = (byte)(crc >> 16);
            pkt[10] = (byte)(crc >> 8);
            pkt[11] = (byte)(crc & 255);
            Buffer.BlockCopy(payload, 0, pkt, 12, payload.Length);

            int totalBits = pkt.Length * 8;
            if (totalBits > bmp.Width * bmp.Height * 3)
                throw new InvalidOperationException("تصویر برای جاسازی دعوت‌نامه بیش از حد کوچک است");

            int bitIdx = 0;
            for (int y = 0; y < bmp.Height && bitIdx < totalBits; y++)
            {
                for (int x = 0; x < bmp.Width && bitIdx < totalBits; x++)
                {
                    Color c = bmp.GetPixel(x, y);
                    int r = c.R, g = c.G, b = c.B;
                    if (bitIdx < totalBits) { int bit = (pkt[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1; r = (r & 0xFE) | bit; bitIdx++; }
                    if (bitIdx < totalBits) { int bit = (pkt[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1; g = (g & 0xFE) | bit; bitIdx++; }
                    if (bitIdx < totalBits) { int bit = (pkt[bitIdx >> 3] >> (7 - (bitIdx & 7))) & 1; b = (b & 0xFE) | bit; bitIdx++; }
                    bmp.SetPixel(x, y, Color.FromArgb(255, r, g, b));
                }
            }
        }

        public static string ExtractFromPngBytes(byte[] pngBytes)
        {
            if (pngBytes == null || pngBytes.Length < 64) return null;
            using (var ms = new MemoryStream(pngBytes))
            using (var bmp = new Bitmap(ms))
            {
                return ExtractFromBitmap(bmp);
            }
        }

        public static string ExtractFromFile(string path)
        {
            if (string.IsNullOrEmpty(path) || !File.Exists(path)) return null;
            using (var bmp = new Bitmap(path)) return ExtractFromBitmap(bmp);
        }

        private static string ExtractFromBitmap(Bitmap bmp)
        {
            int maxBits = bmp.Width * bmp.Height * 3;
            if (maxBits < 96) return null;

            Func<int, int, byte[]> readBytes = (byteOffset, byteCount) =>
            {
                byte[] outBuf = new byte[byteCount];
                int startBit = byteOffset * 8;
                int endBit = startBit + byteCount * 8;
                if (endBit > maxBits) return null;
                for (int bi = startBit; bi < endBit; bi++)
                {
                    int px = bi / 3;
                    int ch = bi % 3;
                    Color c = bmp.GetPixel(px % bmp.Width, px / bmp.Width);
                    int bit = (ch == 0 ? c.R : (ch == 1 ? c.G : c.B)) & 1;
                    int rel = bi - startBit;
                    outBuf[rel >> 3] |= (byte)(bit << (7 - (rel & 7)));
                }
                return outBuf;
            };

            byte[] hdr = readBytes(0, 12);
            if (hdr == null || hdr[0] != Magic[0] || hdr[1] != Magic[1] || hdr[2] != Magic[2] || hdr[3] != Magic[3])
                return null;
            int len = (hdr[4] << 24) | (hdr[5] << 16) | (hdr[6] << 8) | hdr[7];
            if (len <= 0 || len > 32768) return null;
            uint wantCrc = ((uint)hdr[8] << 24) | ((uint)hdr[9] << 16) | ((uint)hdr[10] << 8) | hdr[11];

            byte[] payload = readBytes(12, len);
            if (payload == null || Crc32(payload) != wantCrc) return null;
            return Encoding.UTF8.GetString(payload);
        }
    }
}
