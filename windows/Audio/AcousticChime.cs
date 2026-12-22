using System;
using System.Collections.Generic;
using System.Text;

namespace Sotto.Audio
{
    /// <summary>
    /// Acoustic Crystal Chime («نغمهٔ آبسیدین»):
    /// 16-FSK crystal-tone modem at 16 kHz PCM (1400..3050 Hz — phone-call & speaker/mic safe!).
    /// Encodes a compact Obsidian invite into a ~2.5s melodic chime with CRC-16 error checking.
    /// Identical frequency table & framing shared with Android Kotlin AcousticChime.kt.
    /// </summary>
    public static class AcousticChime
    {
        public const int SampleRate = 16000;
        public const int SymbolSamples = 640; // 40 ms per crystal tone
        private const double SyncFreqA = 1100.0;
        private const double SyncFreqB = 1250.0;
        private static readonly double[] DataFreqs = BuildFreqs();

        private static double[] BuildFreqs()
        {
            double[] f = new double[16];
            for (int i = 0; i < 16; i++) f[i] = 1400.0 + i * 110.0; // 1400..3050 Hz
            return f;
        }

        private static ushort Crc16(byte[] data)
        {
            ushort crc = 0xFFFF;
            for (int i = 0; i < data.Length; i++)
            {
                crc ^= (ushort)(data[i] << 8);
                for (int b = 0; b < 8; b++)
                    crc = (crc & 0x8000) != 0 ? (ushort)((crc << 1) ^ 0x1021) : (ushort)(crc << 1);
            }
            return crc;
        }

        private static void AppendTone(short[] dst, int offset, double freq, double amp)
        {
            double twoPiF = 2.0 * Math.PI * freq / SampleRate;
            for (int n = 0; n < SymbolSamples; n++)
            {
                // Raised cosine (Hann-tapered) edges for soft crystalline chime sound
                double env = 1.0;
                int edge = SymbolSamples / 8;
                if (n < edge) env = 0.5 * (1.0 - Math.Cos(Math.PI * n / edge));
                else if (n >= SymbolSamples - edge) env = 0.5 * (1.0 - Math.Cos(Math.PI * (SymbolSamples - 1 - n) / edge));
                double s = Math.Sin(twoPiF * n) * env * amp;
                dst[offset + n] = (short)(s * 28000.0);
            }
        }

        /// <summary>Encodes UTF-8 invite string (max 96 bytes) into 16 kHz 16-bit mono PCM bytes.</summary>
        public static byte[] EncodeToPcm(string text)
        {
            byte[] payload = Encoding.UTF8.GetBytes((text ?? "").Trim());
            if (payload.Length == 0 || payload.Length > 120)
                throw new ArgumentException("Acoustic invite must be 1..120 bytes");

            // Frame bytes: [len (1B)][payload][crc16 (2B)]
            byte[] frame = new byte[1 + payload.Length + 2];
            frame[0] = (byte)payload.Length;
            Buffer.BlockCopy(payload, 0, frame, 1, payload.Length);
            ushort crc = Crc16(payload);
            frame[1 + payload.Length] = (byte)(crc >> 8);
            frame[2 + payload.Length] = (byte)(crc & 255);

            // Preamble (4 sync symbols) + 2 nibbles per byte + 2 tail silence symbols
            int totalSymbols = 4 + frame.Length * 2 + 2;
            short[] samples = new short[totalSymbols * SymbolSamples];
            int sym = 0;
            AppendTone(samples, (sym++) * SymbolSamples, SyncFreqA, 0.95);
            AppendTone(samples, (sym++) * SymbolSamples, SyncFreqB, 0.95);
            AppendTone(samples, (sym++) * SymbolSamples, SyncFreqA, 0.95);
            AppendTone(samples, (sym++) * SymbolSamples, SyncFreqB, 0.95);

            for (int i = 0; i < frame.Length; i++)
            {
                int hi = (frame[i] >> 4) & 0x0F;
                int lo = frame[i] & 0x0F;
                AppendTone(samples, (sym++) * SymbolSamples, DataFreqs[hi], 0.9);
                AppendTone(samples, (sym++) * SymbolSamples, DataFreqs[lo], 0.9);
            }

            byte[] pcm = new byte[samples.Length * 2];
            Buffer.BlockCopy(samples, 0, pcm, 0, pcm.Length);
            return pcm;
        }

        public static byte[] EncodeToWav(string text)
        {
            return WinAudio.WrapWav(EncodeToPcm(text));
        }

        private static double GoertzelMag(short[] samples, int offset, int len, double freq)
        {
            double omega = 2.0 * Math.PI * freq / SampleRate;
            double coeff = 2.0 * Math.Cos(omega);
            double s0 = 0, s1 = 0, s2 = 0;
            int end = offset + len;
            for (int i = offset; i < end; i++)
            {
                s0 = samples[i] + coeff * s1 - s2;
                s2 = s1;
                s1 = s0;
            }
            return s1 * s1 + s2 * s2 - coeff * s1 * s2;
        }

        private static int DetectNibble(short[] samples, int offset)
        {
            int best = 0;
            double bestMag = -1;
            // Use inner 80% of symbol window to tolerate slight timing drift
            int trim = SymbolSamples / 10;
            int start = offset + trim;
            int len = SymbolSamples - 2 * trim;
            for (int i = 0; i < 16; i++)
            {
                double m = GoertzelMag(samples, start, len, DataFreqs[i]);
                if (m > bestMag) { bestMag = m; best = i; }
            }
            return best;
        }

        private static bool IsSyncTone(short[] samples, int offset, double targetFreq)
        {
            int trim = SymbolSamples / 10;
            int start = offset + trim;
            int len = SymbolSamples - 2 * trim;
            double target = GoertzelMag(samples, start, len, targetFreq);
            double other = GoertzelMag(samples, start, len, targetFreq == SyncFreqA ? SyncFreqB : SyncFreqA);
            double data0 = GoertzelMag(samples, start, len, DataFreqs[0]);
            return target > 1e6 && target > other * 2.0 && target > data0 * 1.6;
        }

        /// <summary>Decodes an Obsidian Acoustic Crystal Chime from 16 kHz 16-bit mono PCM (with AGC for real mics).</summary>
        public static string DecodeFromPcm(byte[] pcmBytes)
        {
            if (pcmBytes == null || pcmBytes.Length < SymbolSamples * 12 * 2) return null;
            int nSamples = pcmBytes.Length / 2;
            short[] samples = new short[nSamples];
            Buffer.BlockCopy(pcmBytes, 0, samples, 0, nSamples * 2);

            // Auto Gain Control (AGC): normalize quiet real-world mic recordings up to full scale
            int peak = 0;
            for (int i = 0; i < nSamples; i++)
            {
                int a = samples[i] == short.MinValue ? 32767 : Math.Abs((int)samples[i]);
                if (a > peak) peak = a;
            }
            if (peak > 40 && peak < 18000)
            {
                double gain = Math.Min(40.0, 26000.0 / peak);
                for (int i = 0; i < nSamples; i++)
                {
                    int v = (int)(samples[i] * gain);
                    if (v > 32767) v = 32767;
                    else if (v < -32767) v = -32767;
                    samples[i] = (short)v;
                }
            }

            int step = SymbolSamples / 4; // fine 10 ms slide for preamble lock
            int maxStart = nSamples - SymbolSamples * 10;
            for (int pos = 0; pos <= maxStart; pos += step)
            {
                if (!IsSyncTone(samples, pos, SyncFreqA)) continue;
                if (!IsSyncTone(samples, pos + SymbolSamples, SyncFreqB)) continue;
                if (!IsSyncTone(samples, pos + 2 * SymbolSamples, SyncFreqA)) continue;
                if (!IsSyncTone(samples, pos + 3 * SymbolSamples, SyncFreqB)) continue;

                // Refine phase alignment within +-step/2 around pos
                int bestPos = pos;
                double bestScore = -1;
                int loOff = Math.Max(0, pos - step);
                int hiOff = Math.Min(maxStart, pos + step);
                for (int cand = loOff; cand <= hiOff; cand += 32)
                {
                    double sc = GoertzelMag(samples, cand, SymbolSamples, SyncFreqA)
                        + GoertzelMag(samples, cand + SymbolSamples, SymbolSamples, SyncFreqB);
                    if (sc > bestScore) { bestScore = sc; bestPos = cand; }
                }

                string decoded = TryDecodeAt(samples, bestPos + 4 * SymbolSamples);
                if (decoded != null) return decoded;
            }
            return null;
        }

        public static string DecodeFromWav(byte[] wavBytes)
        {
            return DecodeFromPcm(WinAudio.ExtractPcmFromWav(wavBytes));
        }

        private static string TryDecodeAt(short[] samples, int dataStart)
        {
            if (dataStart + 2 * SymbolSamples > samples.Length) return null;
            int lenHi = DetectNibble(samples, dataStart);
            int lenLo = DetectNibble(samples, dataStart + SymbolSamples);
            int payloadLen = (lenHi << 4) | lenLo;
            if (payloadLen < 1 || payloadLen > 120) return null;

            int needSymbols = (1 + payloadLen + 2) * 2;
            if (dataStart + needSymbols * SymbolSamples > samples.Length) return null;

            byte[] payload = new byte[payloadLen];
            int sym = 2;
            for (int i = 0; i < payloadLen; i++)
            {
                int h = DetectNibble(samples, dataStart + (sym++) * SymbolSamples);
                int l = DetectNibble(samples, dataStart + (sym++) * SymbolSamples);
                payload[i] = (byte)((h << 4) | l);
            }
            int cHi = (DetectNibble(samples, dataStart + (sym++) * SymbolSamples) << 4) | DetectNibble(samples, dataStart + (sym++) * SymbolSamples);
            int cLo = (DetectNibble(samples, dataStart + (sym++) * SymbolSamples) << 4) | DetectNibble(samples, dataStart + (sym++) * SymbolSamples);
            ushort gotCrc = (ushort)((cHi << 8) | cLo);
            if (gotCrc != Crc16(payload)) return null;

            return Encoding.UTF8.GetString(payload);
        }
    }
}
